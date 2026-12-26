using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Windows.Foundation;

namespace Bubilator88.Windows.Ocr;

/// <summary>Reads and translates single lines. Used on one thread only.</summary>
internal interface ITranslationEngine : IDisposable
{
    /// <summary>The text of a line, null when it is not legible Japanese.</summary>
    string? Read(TextLine line);

    string Translate(string text);
}

/// <summary>
/// Reads the emulator screen and publishes its Japanese lines with their
/// translations.
///
/// While shown, a background thread owns the engine and rests after each screen
/// for as long as it worked, like macOS ScreenReader. All members are for the UI
/// thread, which offers frames and polls <see cref="TryTakeResult"/> once per
/// rendered frame.
/// </summary>
internal sealed class TranslationOverlay(Func<ITranslationEngine> createEngine)
{
    /// <summary>Shortest rest, so that a still screen is not compared 60 times
    /// a second.</summary>
    private static readonly TimeSpan MinRest = TimeSpan.FromMilliseconds(100);
    private const int CacheLimit = 500;

    private readonly object _lock = new();

    // Everything below is guarded by _lock.
    private Worker? _worker;
    private int _generation;
    private IReadOnlyList<OcrDetection>? _result;
    private string? _failure;

    // Used by the worker thread; there is never more than one, because a new one
    // first waits for the old one to end.
    private readonly Dictionary<string, string?> _texts = new();
    private readonly Dictionary<string, string> _translations = new();
    private Task _lastWorker = Task.CompletedTask;

    private sealed class Worker
    {
        public byte[]? Pending;
        public bool IsUrgent;
        public bool IsResting = true;
        public bool IsStopped;
    }

    public bool IsVisible { get { lock (_lock) return _worker is not null; } }

    public void Show()
    {
        lock (_lock)
        {
            if (_worker is not null) return;
            var worker = _worker = new Worker();
            Task previous = _lastWorker;
            var ended = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            _lastWorker = ended.Task;
            var thread = new Thread(() =>
            {
                previous.Wait();
                try { Run(worker); }
                finally { ended.SetResult(); }
            })
            {
                Name = "Translation overlay",
                IsBackground = true,
                Priority = ThreadPriority.BelowNormal,
            };
            thread.SetApartmentState(ApartmentState.STA); // for the input method
            thread.Start();
        }
    }

    /// <summary>Hides the overlay. The task ends once the models are closed.</summary>
    public Task HideAsync()
    {
        lock (_lock)
        {
            if (_worker is { } worker)
            {
                worker.IsStopped = true;
                worker.Pending = null;
                _worker = null;
                _generation++;
                _result = [];
                Monitor.PulseAll(_lock);
            }
            return _lastWorker;
        }
    }

    /// <summary>Forgets the screen, for a machine reset. The overlay stays on.</summary>
    public void Reset()
    {
        lock (_lock)
        {
            _generation++;
            _result = [];
            if (_worker is { } worker) worker.Pending = null;
        }
    }

    /// <summary>Hands over the current screen. An urgent one is read even if it
    /// comes during a rest or while another is being read: pausing stops the
    /// frames, so there may be no later one.</summary>
    public void Offer(ReadOnlySpan<byte> pixels, bool urgent = false)
    {
        lock (_lock)
        {
            if (_worker is not { } worker) return;
            if (!urgent && (worker.IsResting || worker.Pending is not null)) return;
            worker.Pending = pixels.ToArray();
            worker.IsUrgent = urgent;
            Monitor.PulseAll(_lock);
        }
    }

    /// <summary>The lines to show, if they changed since the last call.</summary>
    public bool TryTakeResult(out IReadOnlyList<OcrDetection> detections)
    {
        lock (_lock)
        {
            detections = _result ?? [];
            bool changed = _result is not null;
            _result = null;
            return changed;
        }
    }

    /// <summary>Why the overlay turned itself off, once.</summary>
    public string? TakeFailure()
    {
        lock (_lock)
        {
            string? failure = _failure;
            _failure = null;
            return failure;
        }
    }

    private void Run(Worker worker)
    {
        try
        {
            lock (_lock) { if (worker.IsStopped) return; }
            using var engine = createEngine();
            byte[]? completed = null;
            int completedGeneration = -1;
            TimeSpan rest = TimeSpan.Zero;
            while (Take(worker, rest) is var (pixels, generation))
            {
                var watch = Stopwatch.StartNew();
                if (completedGeneration != generation || !pixels.AsSpan().SequenceEqual(completed))
                {
                    if (Process(engine, pixels, generation))
                    {
                        completed = pixels;
                        completedGeneration = generation;
                    }
                }
                rest = watch.Elapsed > MinRest ? watch.Elapsed : MinRest;
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"[Translation] {ex}");
            lock (_lock)
            {
                if (_worker != worker) return;
                _worker = null;
                _generation++;
                _result = [];
                _failure = ex.Message;
            }
        }
    }

    /// <summary>Waits for the next screen; null when the overlay was hidden.</summary>
    private (byte[] Pixels, int Generation)? Take(Worker worker, TimeSpan rest)
    {
        lock (_lock)
        {
            var watch = Stopwatch.StartNew();
            while (!worker.IsStopped)
            {
                TimeSpan left = rest - watch.Elapsed;
                worker.IsResting = left > TimeSpan.Zero;
                if (worker.Pending is { } pixels && (worker.IsUrgent || !worker.IsResting))
                {
                    worker.Pending = null;
                    worker.IsUrgent = false;
                    worker.IsResting = true; // no more frames until this one is done
                    return (pixels, _generation);
                }
                if (worker.IsResting) Monitor.Wait(_lock, left);
                else Monitor.Wait(_lock);
            }
            return null;
        }
    }

    /// <summary>False when the screen was forgotten meanwhile.</summary>
    private bool Process(ITranslationEngine engine, byte[] pixels, int generation)
    {
        if (_texts.Count > CacheLimit) _texts.Clear();
        if (_translations.Count > CacheLimit) _translations.Clear();

        var lines = new List<OcrDetection>();
        foreach (TextLine line in TextLineFinder.Find(pixels))
        {
            if (!IsCurrent(generation)) return false;
            string key = $"{line.Width}:{Convert.ToHexString(SHA256.HashData(line.Ink))}";
            if (!_texts.TryGetValue(key, out string? text)) _texts[key] = text = engine.Read(line);
            if (text is null) continue;
            var rect = new Rect(
                (double)line.X / TextLineFinder.ScreenWidth, (double)line.Y / TextLineFinder.ScreenHeight,
                (double)line.Width / TextLineFinder.ScreenWidth, (double)line.Height / TextLineFinder.ScreenHeight);
            lines.Add(new OcrDetection(rect, text, _translations.GetValueOrDefault(text)));
        }
        if (!Publish(lines, generation)) return false;

        // Lines appear one by one: a full screen of new text takes seconds.
        foreach (string text in lines.Where(l => l.Translation is null && l.Text.Length >= 2)
            .Select(l => l.Text).Distinct().ToList())
        {
            if (!IsCurrent(generation)) return false;
            string translation = _translations[text] = engine.Translate(text);
            for (int i = 0; i < lines.Count; i++)
                if (lines[i].Text == text) lines[i] = lines[i] with { Translation = translation };
            if (!Publish(lines, generation)) return false;
        }
        return true;
    }

    private bool IsCurrent(int generation)
    {
        lock (_lock) return generation == _generation;
    }

    private bool Publish(List<OcrDetection> lines, int generation)
    {
        lock (_lock)
        {
            if (generation != _generation) return false;
            _result = lines.ToArray();
            return true;
        }
    }
}
