using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using Bubilator88.Windows.Ocr;
using Xunit;

namespace Bubilator88.Windows.Tests;

public sealed class TranslationOverlayTests
{
    private sealed class FakeEngine : ITranslationEngine
    {
        public readonly ConcurrentQueue<string> Calls = new();
        public readonly ManualResetEventSlim TranslateGate = new(true);
        public readonly ManualResetEventSlim Translating = new();
        public volatile bool IsDisposed;

        // The text is the width of the line, so each screen below has its own.
        public string? Read(TextLine line)
        {
            Calls.Enqueue($"read {line.Width}");
            return $"幅{line.Width}";
        }

        public string Translate(string text)
        {
            Calls.Enqueue($"translate {text}");
            Translating.Set();
            TranslateGate.Wait(TimeSpan.FromSeconds(10));
            return $"width {text[1..]}";
        }

        public void Dispose() => IsDisposed = true;
    }

    private static byte[] Screen(int characters)
    {
        var pixels = new byte[640 * 400 * 4];
        for (int i = 0; i < characters; i++)
            for (int y = 0; y < 14; y++)
                for (int x = 0; x < 14; x++)
                    if (x is < 2 or > 11 || y is < 2 or > 11)
                        pixels.AsSpan(((100 + y) * 640 + 32 + i * 16 + x) * 4, 4).Fill(255);
        return pixels;
    }

    /// <summary>Polls like the render loop does.</summary>
    private static async Task<IReadOnlyList<OcrDetection>> WaitFor(TranslationOverlay overlay,
        Func<IReadOnlyList<OcrDetection>, bool> condition, byte[]? frame = null)
    {
        var watch = Stopwatch.StartNew();
        while (watch.Elapsed < TimeSpan.FromSeconds(10))
        {
            if (frame is not null) overlay.Offer(frame);
            if (overlay.TryTakeResult(out var lines) && condition(lines)) return lines;
            await Task.Delay(5);
        }
        throw new TimeoutException();
    }

    private static bool IsTranslated(IReadOnlyList<OcrDetection> lines) => lines is [{ Translation: not null }];

    [Fact]
    public async Task ShowsTheTextFirstAndThenItsTranslation()
    {
        var engine = new FakeEngine();
        engine.TranslateGate.Reset();
        var overlay = new TranslationOverlay(() => engine);
        overlay.Show();
        overlay.Offer(Screen(5), urgent: true);

        var line = Assert.Single(await WaitFor(overlay, l => l.Count > 0));
        Assert.Equal(("幅78", null), (line.Text, line.Translation));
        Assert.Equal(32 / 640.0, line.NormalizedRect.X, 6);
        Assert.Equal(100 / 400.0, line.NormalizedRect.Y, 6);

        engine.TranslateGate.Set();
        Assert.Equal("width 78", (await WaitFor(overlay, IsTranslated))[0].Translation);
        await overlay.HideAsync();
        Assert.True(engine.IsDisposed);
    }

    [Fact]
    public async Task KnownLinesAreNotReadOrTranslatedAgain()
    {
        var engine = new FakeEngine();
        var overlay = new TranslationOverlay(() => engine);
        overlay.Show();
        await WaitFor(overlay, l => IsTranslated(l) && l[0].Text == "幅78", Screen(5));
        await WaitFor(overlay, l => IsTranslated(l) && l[0].Text == "幅94", Screen(6));
        await WaitFor(overlay, l => IsTranslated(l) && l[0].Text == "幅78", Screen(5));
        await overlay.HideAsync();

        Assert.Equal(["read 78", "translate 幅78", "read 94", "translate 幅94"], engine.Calls);
    }

    [Fact]
    public async Task UrgentScreenIsReadAfterTheOneInWork()
    {
        var engine = new FakeEngine();
        engine.TranslateGate.Reset();
        var overlay = new TranslationOverlay(() => engine);
        overlay.Show();
        overlay.Offer(Screen(5), urgent: true);
        Assert.True(engine.Translating.Wait(TimeSpan.FromSeconds(10)));

        overlay.Offer(Screen(6), urgent: true); // paused: no other frame follows
        engine.TranslateGate.Set();

        await WaitFor(overlay, l => IsTranslated(l) && l[0].Text == "幅94");
        await overlay.HideAsync();
    }

    [Fact]
    public async Task ResetDropsTheScreenInWork()
    {
        var engine = new FakeEngine();
        engine.TranslateGate.Reset();
        var overlay = new TranslationOverlay(() => engine);
        overlay.Show();
        overlay.Offer(Screen(5), urgent: true);
        Assert.True(engine.Translating.Wait(TimeSpan.FromSeconds(10)));

        overlay.Reset();
        Assert.True(overlay.TryTakeResult(out var lines));
        Assert.Empty(lines);
        engine.TranslateGate.Set();
        await overlay.HideAsync();

        overlay.TryTakeResult(out lines);
        Assert.Empty(lines);
    }

    [Fact]
    public async Task CanBeShownAgain()
    {
        int engines = 0;
        var overlay = new TranslationOverlay(() => { Interlocked.Increment(ref engines); return new FakeEngine(); });
        for (int i = 0; i < 3; i++)
        {
            overlay.Show();
            Assert.True(overlay.IsVisible);
            await WaitFor(overlay, IsTranslated, Screen(5));
            _ = overlay.HideAsync();
            Assert.False(overlay.IsVisible);
        }
        await overlay.HideAsync();
        Assert.Equal(3, engines);
    }

    [Fact]
    public async Task FailureTurnsTheOverlayOff()
    {
        var overlay = new TranslationOverlay(() => throw new InvalidOperationException("broken model"));
        overlay.Show();
        var watch = Stopwatch.StartNew();
        string? failure = null;
        while (failure is null && watch.Elapsed < TimeSpan.FromSeconds(10))
        {
            await Task.Delay(5);
            failure = overlay.TakeFailure();
        }

        Assert.Equal("broken model", failure);
        Assert.Null(overlay.TakeFailure());
        Assert.False(overlay.IsVisible);
        await overlay.HideAsync();
    }
}
