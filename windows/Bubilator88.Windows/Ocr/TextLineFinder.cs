using System;
using System.Collections.Generic;
using System.Linq;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// One line of text on the 640x400 screen. <see cref="Ink"/> holds
/// Width x Height bytes, 255 where a character is drawn and 0 elsewhere.
/// </summary>
internal sealed record TextLine(int X, int Y, int Width, int Height, byte[] Ink);

/// <summary>
/// Finds the lines of text on a PC-8801 screen.
///
/// General OCR layout analysis fails here: characters sit on a fixed grid, so
/// the columns line up as well as the rows do and horizontal text gets read as
/// vertical. The screen makes it easy to find the rows directly instead. Text is
/// drawn on a flat colour, so a row of characters is a band between two pixel
/// rows that are one colour over its whole width.
/// </summary>
internal static class TextLineFinder
{
    public const int ScreenWidth = 640;
    public const int ScreenHeight = 400;

    private const int MinSeparator = 32;
    private const int MinHeight = 7;
    private const int MaxHeight = 36;
    private const int MaxBlockHeight = 200;
    /// <summary>Wider gaps than this separate two texts on one row.</summary>
    private const int MaxGap = 25;
    /// <summary>Widest key of a menu entry, such as "1" or "A:".</summary>
    private const int MaxKeyWidth = 14;
    /// <summary>Space in front of a key that follows another entry.</summary>
    private const int MinKeyGap = 7;

    private readonly record struct Band(int X, int Y, int Width, int Height, int Background)
    {
        public int Right => X + Width;
        public int Bottom => Y + Height;

        /// <summary>Rows without a blank row in between may share a pixel or
        /// two, depending on where the split was made.</summary>
        public bool Overlaps(Band other) => X < other.Right && other.X < Right
            && Y + 2 < other.Bottom && other.Y + 2 < Bottom;
    }

    /// <summary>Lower ranks win where candidates overlap.</summary>
    private readonly record struct Candidate(Band Band, Layer Layer, int Rank);

    /// <summary>The versions of the screen that are searched, best first.</summary>
    private enum Layer { Colors, Binary, White }

    public static List<TextLine> Find(ReadOnlySpan<byte> rgba)
    {
        var colors = new int[ScreenWidth * ScreenHeight];
        var binary = new int[colors.Length];
        var white = new int[colors.Length];
        for (int i = 0; i < colors.Length; i++)
        {
            int r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2];
            colors[i] = r | g << 8 | b << 16;
            // Over a dithered background only the brightness separates the text.
            binary[i] = 77 * r + 150 * g + 29 * b >= 128 * 256 ? 0xFFFFFF : 0;
            // Text on top of a picture is mostly white.
            white[i] = Math.Min(r, Math.Min(g, b)) >= 0xE0 ? 0xFFFFFF : 0;
        }

        var candidates = new List<Candidate>();
        AddCandidates(candidates, colors, colors, Layer.Colors);
        AddCandidates(candidates, binary, colors, Layer.Binary);
        AddCandidates(candidates, white, colors, Layer.White);

        // A gap inside of a large character leaves a low piece of it.
        var whole = candidates.Where(c => c.Rank < 2).Select(c => c.Band).Distinct().ToList();
        candidates.RemoveAll(c => c.Band.Height < 16 && whole.Any(w => w.Overlaps(c.Band)
            && w.Height >= c.Band.Height * 3 / 2 && w.Width >= c.Band.Width * 4));

        var accepted = new List<Candidate>();
        foreach (var candidate in candidates.Distinct()
            .OrderBy(c => c.Rank)
            .ThenByDescending(c => c.Band.Width)
            .ThenBy(c => c.Layer)
            .ThenBy(c => c.Band.Y))
        {
            if (!accepted.Any(a => a.Band.Overlaps(candidate.Band))) accepted.Add(candidate);
        }

        return accepted
            .OrderBy(c => c.Band.Y).ThenBy(c => c.Band.X)
            .Select(c => new TextLine(c.Band.X, c.Band.Y, c.Band.Width, c.Band.Height,
                Ink(c.Layer switch { Layer.Colors => colors, Layer.Binary => binary, _ => white }, c.Band)))
            .ToList();
    }

    private static byte[] Ink(int[] image, Band band)
    {
        var ink = new byte[band.Width * band.Height];
        for (int y = 0; y < band.Height; y++)
            for (int x = 0; x < band.Width; x++)
                if (image[(band.Y + y) * ScreenWidth + band.X + x] != band.Background)
                    ink[y * band.Width + x] = 255;
        return ink;
    }

    private static void AddCandidates(List<Candidate> candidates, int[] image, int[] colors, Layer layer)
    {
        var single = new HashSet<Band>();
        var stacked = new HashSet<Band>();
        for (int y = 0; y < ScreenHeight; y++)
        {
            int row = y * ScreenWidth;
            for (int left = 0, right = 1; right <= ScreenWidth; right++)
            {
                if (right < ScreenWidth && image[row + right] == image[row + left]) continue;
                int l = left, r = right;
                left = right;
                if (r - l < MinSeparator) continue;
                foreach (int step in new[] { 1, -1 })
                    ScanFrom(image, y, l, r, step, single, stacked);
            }
        }

        foreach (var band in single)
            foreach (var line in Split(image, colors, band))
                candidates.Add(new(line, layer, IsCut(image, band, line) ? 2 : 0));
        foreach (var band in stacked)
            foreach (var line in Split(image, colors, band))
                candidates.Add(new(line, layer, IsCut(image, band, line) ? 3 : 1));
    }

    /// <summary>Follows the pixels next to the separator run at
    /// <paramref name="y"/> until the next row that is one colour.</summary>
    private static void ScanFrom(int[] image, int y, int left, int right, int step,
        HashSet<Band> single, HashSet<Band> stacked)
    {
        int end = y + step;
        if (end is < 0 or >= ScreenHeight || IsUniform(image, end, left, right)) return;
        while (end is >= 0 and < ScreenHeight && Math.Abs(end - y) <= MaxBlockHeight
            && !IsUniform(image, end, left, right)) end += step;
        if (Math.Abs(end - y) > MaxBlockHeight && end is >= 0 and < ScreenHeight) return;

        int top = Math.Min(end, y) + 1, height = Math.Abs(end - y) - 1;
        if (height < MinHeight) return;
        var band = new Band(left, top, right - left, height, image[y * ScreenWidth + left]);
        if (height <= MaxHeight) single.Add(band);
        else stacked.UnionWith(SplitRows(image, band));
    }

    private static bool IsUniform(int[] image, int y, int left, int right)
        => !image.AsSpan(y * ScreenWidth + left, right - left)
            .ContainsAnyExcept(image[y * ScreenWidth + left]);

    /// <summary>Splits lines that have no blank row in between, by looking for
    /// evenly spaced rows with little ink.</summary>
    private static List<Band> SplitRows(int[] image, Band band)
    {
        var rows = new List<Band>();
        var ink = new int[band.Height];
        long total = 0;
        for (int y = 0; y < band.Height; y++)
        {
            for (int x = band.X; x < band.Right; x++)
                if (image[(band.Y + y) * ScreenWidth + x] != band.Background) ink[y]++;
            total += ink[y];
        }
        double mean = (double)total / band.Height;
        if (mean < 6 || mean > band.Width * 0.5) return rows;

        double best = 0.34;
        int bestPitch = 0, bestOffset = 0;
        for (int pitch = 14; pitch <= MaxHeight; pitch++)
        {
            // Two small lines also look like one that is twice as high.
            if (pitch == 2 * 14 && bestPitch != 0) break;
            for (int offset = -2; offset <= 2; offset++)
            {
                int remainder = (band.Height - offset) % pitch;
                if (remainder > 4 && remainder < pitch - 4) continue;
                int count = 0;
                double sum = 0;
                for (int y = offset + pitch; y < band.Height - 6; y += pitch) { sum += ink[y]; count++; }
                if (count == 0) continue;
                double score = sum / (count * mean);
                if (score < best) { best = score; bestPitch = pitch; bestOffset = offset; }
            }
        }
        if (bestPitch == 0) return rows;

        for (int y = bestOffset; y < band.Height - 6; y += bestPitch)
        {
            int top = Math.Max(0, y), bottom = Math.Min(band.Height, y + bestPitch);
            if (bottom - top >= 8) rows.Add(band with { Y = band.Y + top, Height = bottom - top });
        }
        return rows;
    }

    /// <summary>Whether the separator ended in the middle of the text: characters
    /// go on right outside of the band.</summary>
    private static bool IsCut(int[] image, Band band, Band line)
    {
        bool HasInk(int x)
        {
            if (x is < 0 or >= ScreenWidth) return false;
            int count = 0;
            for (int y = line.Y; y < line.Bottom; y++)
                if (image[y * ScreenWidth + x] != band.Background) count++;
            return count > 0 && count < line.Height; // a full column is a window frame
        }
        // The widest gap inside a text is behind a comma.
        int gap = line.Height * 3 / 4;
        for (int x = line.X - gap; x < band.X; x++)
            if (HasInk(x)) return true;
        for (int x = band.Right; x < line.Right + gap; x++)
            if (HasInk(x)) return true;
        return false;
    }

    /// <summary>Splits a band into the separate texts on it.</summary>
    private static List<Band> Split(int[] image, int[] colors, Band band)
    {
        var lines = new List<Band>();
        if (!TryEnterHighlight(image, ref band)) return lines;

        int start = -1, end = -1, ink = 0, startColor = 0, lastColor = 0;
        // Where the last change of colour behind a gap was, and the ink before it.
        int change = -1, changeColor = 0, beforeEnd = 0, beforeInk = 0;
        for (int x = band.X; x < band.Right; x++)
        {
            int count = 0, color = 0;
            for (int y = band.Y; y < band.Bottom; y++)
            {
                if (image[y * ScreenWidth + x] == band.Background) continue;
                count++;
                color = colors[y * ScreenWidth + x];
            }
            if (count == 0) continue;
            if (count == band.Height && (x == band.X || x == band.Right - 1)) continue;

            if (start >= 0)
            {
                // "1 Look": the key of a menu entry has its own colour.
                bool isMenuKey = end - start <= MaxKeyWidth && x > end && x - start >= 10 && color != startColor;
                // "A:First  B:Second": the key of the next entry ends this one.
                bool isNextKey = change >= 0 && x > end && end - change <= MaxKeyWidth
                    && (color != changeColor || x - end > MaxGap);
                bool isApart = x - end > MaxGap || HasKey(colors, band, end, x);
                if (isNextKey) AddLine(lines, image, band, start, beforeEnd, beforeInk);
                else if (!isMenuKey && isApart) AddLine(lines, image, band, start, end, ink);
                if (isMenuKey || isNextKey || isApart)
                {
                    start = change = -1;
                    ink = 0;
                }
                else if (x - end >= MinKeyGap && color != lastColor)
                {
                    (change, changeColor, beforeEnd, beforeInk) = (x, color, end, ink);
                }
            }
            if (start < 0) { start = x; startColor = color; }
            end = x + 1;
            lastColor = color;
            ink += count;
        }
        if (start >= 0) AddLine(lines, image, band, start, end, ink);
        return lines;
    }

    /// <summary>Whether a gap holds a key whose colour is missing from the
    /// searched layer.</summary>
    private static bool HasKey(int[] colors, Band band, int left, int right)
    {
        if (right - left < MinKeyGap) return false;
        int background = colors[band.Y * ScreenWidth + left];
        int minX = right, maxX = -1, minY = band.Bottom, maxY = -1;
        for (int y = band.Y; y < band.Bottom; y++)
            for (int x = left; x < right; x++)
            {
                if (colors[y * ScreenWidth + x] == background) continue;
                (minX, maxX) = (Math.Min(minX, x), Math.Max(maxX, x));
                (minY, maxY) = (Math.Min(minY, y), Math.Max(maxY, y));
            }
        return minX - left >= MinKeyGap && maxX >= minX && maxX < right - 1
            && maxX - minX < MaxKeyWidth && (maxY - minY + 1) * 2 >= band.Height;
    }

    /// <summary>A highlight bar fills most of the band with its own background.
    /// Narrows the band to the bar; false when too little of it is left.</summary>
    private static bool TryEnterHighlight(int[] image, ref Band band)
    {
        var counts = new Dictionary<int, int>();
        for (int y = band.Y; y < band.Bottom; y++)
            foreach (int color in image.AsSpan(y * ScreenWidth + band.X, band.Width))
                counts[color] = counts.GetValueOrDefault(color) + 1;
        int common = counts.OrderByDescending(c => c.Value).ThenBy(c => c.Key).First().Key;
        if (common == band.Background) return true;

        int left = band.X, right = band.Right;
        while (left < right && !IsBar(band, left)) left++;
        while (right > left && !IsBar(band, right - 1)) right--;
        band = new Band(left, band.Y, right - left, band.Height, common);
        return band.Width >= MinSeparator;

        bool IsBar(Band b, int x)
        {
            int count = 0;
            for (int y = b.Y; y < b.Bottom; y++)
                if (image[y * ScreenWidth + x] == common) count++;
            return count * 5 >= b.Height * 4;
        }
    }

    private static void AddLine(List<Band> lines, int[] image, Band band, int left, int right, int ink)
    {
        // Characters leave more than half of their cells empty; pictures do not.
        if (right - left < 12 || ink * 100 > (right - left) * band.Height * 55) return;
        int top = band.Y, bottom = band.Bottom;
        while (top < bottom && !HasInk(top)) top++;
        while (bottom > top && !HasInk(bottom - 1)) bottom--;
        if (bottom - top >= MinHeight)
            lines.Add(new Band(left, top, right - left, bottom - top, band.Background));

        bool HasInk(int y) => image.AsSpan(y * ScreenWidth + left, right - left)
            .ContainsAnyExcept(band.Background);
    }
}
