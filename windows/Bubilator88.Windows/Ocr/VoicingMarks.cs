using System;
using System.Collections.Generic;

namespace Bubilator88.Windows.Ocr;

/// <summary>A dakuten (U+3099) or handakuten (U+309A) that belongs to the
/// character left of column <see cref="X"/>.</summary>
internal readonly record struct VoicingMark(int X, char Character);

/// <summary>
/// Takes out voicing marks that have a character cell of their own ("カ゛").
/// Recognizers expect the mark to touch its character and read such a cell as a
/// quotation mark or a small character.
/// </summary>
internal static class VoicingMarks
{
    private const char Dakuten = '\u3099';
    private const char Handakuten = '\u309A';
    private const int MinWidth = 4;
    private const int MaxWidth = 12;
    private const int CellWidth = 16;

    /// <summary>Returns the line without the marks and their cells, and where
    /// the marks were in it.</summary>
    public static (byte[] Ink, int Width, List<VoicingMark> Marks) Extract(byte[] ink, int width, int height)
    {
        var marks = new List<VoicingMark>();
        var kept = new List<int>(width);
        int x = 0;
        while (x < width)
        {
            if (IsBlank(x)) { kept.Add(x++); continue; }
            if (x > 0 && FindMark(x) is var (character, next))
            {
                marks.Add(new(kept.Count, character));
                x = next;
                continue;
            }
            while (x < width && !IsBlank(x)) kept.Add(x++);
        }
        if (marks.Count == 0) return (ink, width, marks);

        var result = new byte[kept.Count * height];
        for (int y = 0; y < height; y++)
            for (int i = 0; i < kept.Count; i++)
                result[y * kept.Count + i] = ink[y * width + kept[i]];
        return (result, kept.Count, marks);

        bool IsBlank(int column)
        {
            for (int y = 0; y < height; y++)
                if (ink[y * width + column] != 0) return false;
            return true;
        }

        (char Character, int Next)? FindMark(int start)
        {
            for (int end = start + MinWidth; end <= Math.Min(width, start + MaxWidth); end++)
            {
                if (end < width && !IsBlank(end) || IsBlank(end - 1)) continue;
                int gap = 0;
                while (end + gap < width && IsBlank(end + gap)) gap++;
                bool isLast = end + gap == width;
                if (!isLast && gap < 4) continue;
                if (Classify(ink, width, height, start, end) is not { } character) continue;
                int cellRest = Math.Max(0, CellWidth - (end - start));
                return (character, end + (isLast ? 0 : Math.Min(gap, cellRest)));
            }
            return null;
        }
    }

    /// <summary>Two strokes are a dakuten, one ring is a handakuten.</summary>
    private static char? Classify(byte[] ink, int width, int height, int left, int right)
    {
        bool At(int x, int y) => ink[y * width + x] != 0;

        int top = height, bottom = 0;
        for (int y = 0; y < height; y++)
            for (int x = left; x < right; x++)
                if (At(x, y)) { top = Math.Min(top, y); bottom = y + 1; }
        if (bottom > height / 2 + 1) return null;

        int strokes = CountComponents(ink, width, height, left, right);
        if (strokes == 2) return Dakuten;
        if (strokes != 1) return null;

        int cx = (left + right) / 2, cy = (top + bottom) / 2;
        if (At(cx, cy)) return null;
        bool west = false, east = false, north = false, south = false;
        for (int x = left; x < cx; x++) west |= At(x, cy);
        for (int x = cx + 1; x < right; x++) east |= At(x, cy);
        for (int y = top; y < cy; y++) north |= At(cx, y);
        for (int y = cy + 1; y < bottom; y++) south |= At(cx, y);
        return west && east && north && south ? Handakuten : null;
    }

    private static int CountComponents(byte[] ink, int width, int height, int left, int right)
    {
        int count = 0;
        var seen = new HashSet<(int X, int Y)>();
        var open = new Stack<(int X, int Y)>();
        for (int y = 0; y < height; y++)
        {
            for (int x = left; x < right; x++)
            {
                if (!Visit(x, y)) continue;
                count++;
                while (open.TryPop(out var p))
                    for (int dy = -1; dy <= 1; dy++)
                        for (int dx = -1; dx <= 1; dx++)
                            Visit(p.X + dx, p.Y + dy);
            }
        }
        return count;

        bool Visit(int x, int y)
        {
            if (x < left || x >= right || y < 0 || y >= height) return false;
            if (ink[y * width + x] == 0 || !seen.Add((x, y))) return false;
            open.Push((x, y));
            return true;
        }
    }
}
