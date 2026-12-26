using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Bubilator88.Windows.Ocr;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;

namespace Bubilator88.Windows;

/// <summary>The translation overlay (macOS TranslationOverlayView).</summary>
public sealed partial class MainWindow
{
    private readonly TranslationOverlay _translation = new(CreateTranslationEngine);
    private IReadOnlyList<OcrDetection> _translatedLines = [];

    private static OnnxTranslationEngine CreateTranslationEngine()
    {
        string Path(DownloadableAIModel model) => AIModelStore.Shared.InstalledPath(model)
            ?? throw new InvalidOperationException($"{model.Name} is not installed.");
        return new(Path(AIModelStore.ScreenReader), Path(AIModelStore.TranslationEncoder),
            Path(AIModelStore.TranslationDecoder));
    }

    private void OnToggleTranslation(object sender, RoutedEventArgs e) => ToggleTranslation();

    private void ToggleTranslation()
    {
        if (_translation.IsVisible) _ = HideTranslationAsync();
        else if (AIModelStore.Shared.AreInstalled(AIModelStore.Translation)) ShowTranslation();
        else ShowModelPanel("Translation Overlay", "Download the English translation models ({0} MB)?",
            AIModelStore.Translation, ShowTranslation);
        SyncTranslationState();
    }

    private void ShowTranslation()
    {
        _translation.Show();
        if (_lastFrame is not null) _translation.Offer(_lastFrame.Pixels, urgent: true);
        SyncTranslationState();
    }

    private Task HideTranslationAsync()
    {
        Task closed = _translation.HideAsync();
        SyncTranslationState();
        return closed;
    }

    /// <summary>Shows in the menu and the status bar whether the overlay is on.</summary>
    private void SyncTranslationState()
    {
        bool isOn = _translation.IsVisible;
        TranslationItem.IsChecked = isOn;
        TranslationOnIcon.Visibility = isOn ? Visibility.Visible : Visibility.Collapsed;
        TranslationOffIcon.Visibility = isOn ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>Shows what the overlay found since the last rendered frame.</summary>
    private void PollTranslation()
    {
        if (_translation.TryTakeResult(out var lines))
        {
            _translatedLines = lines;
            LayOutTranslation();
        }
        if (_translation.TakeFailure() is { } failure)
        {
            SyncTranslationState();
            ShowToast($"Translation stopped: {failure}");
        }
    }

    /// <summary>Places the lines over the picture. Also called when the size or
    /// the scaling of the picture changes.</summary>
    private void LayOutTranslation()
    {
        TranslationCanvas.Children.Clear();
        if (_translatedLines.Count == 0) return;

        // Must match D3DScreen.SetScaling's condition exactly (non-fit layouts
        // only apply in fullscreen).
        var (x, y, w, h) = PixelMath.ContentRect(
            (float)ScreenPanel.ActualWidth, (float)ScreenPanel.ActualHeight,
            EmulatorHost.ScreenWidth, EmulatorHost.ScreenHeight,
            _fullscreen ? _fullscreenScaling : FullscreenScaling.Fit);
        if (w <= 0 || h <= 0) return;

        foreach (OcrDetection line in _translatedLines)
        {
            Rect r = line.NormalizedRect;
            double left = x + r.X * w, top = y + r.Y * h, height = r.Height * h;
            var frame = new Border
            {
                CornerRadius = new CornerRadius(4),
                BorderBrush = new SolidColorBrush(Colors.Gray) { Opacity = 0.5 },
                BorderThickness = new Thickness(1),
                Width = r.Width * w,
                Height = height,
            };
            Canvas.SetLeft(frame, left);
            Canvas.SetTop(frame, top);
            TranslationCanvas.Children.Add(frame);

            if (string.IsNullOrEmpty(line.Translation)) continue;
            var label = TranslationLabel(line.Translation, Math.Max(9, 11 * w / EmulatorHost.ScreenWidth),
                Math.Max(0, x + w - left - 4));
            label.MinWidth = frame.Width; // hide the original
            Canvas.SetLeft(label, left);
            Canvas.SetTop(label, top + (height - label.DesiredSize.Height) / 2);
            TranslationCanvas.Children.Add(label);
        }
    }

    /// <summary>A one-line label that shrinks to half its size before it gets
    /// cut off at <paramref name="maxWidth"/>.</summary>
    private static Border TranslationLabel(string text, double fontSize, double maxWidth)
    {
        var block = new TextBlock
        {
            Text = text,
            FontSize = fontSize,
            Foreground = new SolidColorBrush(Colors.Black),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var label = new Border
        {
            Child = block,
            Padding = new Thickness(3, 1, 3, 1),
            Background = new SolidColorBrush(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF)),
        };
        var unlimited = new Size(double.PositiveInfinity, double.PositiveInfinity);
        label.Measure(unlimited);
        if (label.DesiredSize.Width > maxWidth)
        {
            block.FontSize = fontSize * Math.Max(0.5, maxWidth / label.DesiredSize.Width);
            label.MaxWidth = maxWidth;
            label.Measure(unlimited);
        }
        return label;
    }
}
