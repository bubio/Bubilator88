using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// The characters behind the recognizer's output classes, and the decoding of
/// that output. See scripts/make_ppocr_dict.py for the file.
/// </summary>
internal sealed class CharacterTable
{
    private const string ResourceName = "Bubilator88.Ocr.PP-OCRv6-small.txt";

    /// <summary>JIS level 2 kanji are mostly old forms of level 1 kanji.</summary>
    private const float RareKanjiWeight = 0.3f;

    private readonly string[] _characters;
    private readonly float[] _weights;

    public int Count => _characters.Length;
    internal IReadOnlyList<string> Characters => _characters;

    public CharacterTable(string text)
    {
        // Not ReadLines: the table itself contains other line separators.
        _characters = text.Split('\n');
        _weights = new float[_characters.Length];
        for (int i = 0; i < _characters.Length; i++)
        {
            string row = _characters[i];
            bool isRare = row.StartsWith('\t');
            if (isRare) _characters[i] = row[1..];
            _weights[i] = isRare ? RareKanjiWeight : row.Length > 0 || i == 0 ? 1 : 0;
        }
    }

    public static CharacterTable Load()
    {
        using var stream = typeof(CharacterTable).Assembly.GetManifestResourceStream(ResourceName)
            ?? throw new InvalidDataException($"Missing resource {ResourceName}");
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return new CharacterTable(reader.ReadToEnd());
    }

    /// <summary>
    /// Greedy CTC decoding. <paramref name="scores"/> has one row of
    /// <see cref="Count"/> probabilities per time step; the steps span
    /// <paramref name="width"/> pixels and pixel <paramref name="origin"/> is
    /// where the line starts. Null when the result is not reliable Japanese.
    /// </summary>
    public string? Decode(ReadOnlySpan<float> scores, List<VoicingMark> marks, int width, int origin)
    {
        int steps = scores.Length / Count;
        var text = new StringBuilder();
        int previous = 0, nextMark = 0, characters = 0;
        double confidence = 0;
        for (int step = 0; step < steps; step++)
        {
            var row = scores.Slice(step * Count, Count);
            int best = 0;
            float bestScore = 0, likeliest = 0;
            for (int i = 1; i < row.Length; i++)
            {
                if (_weights[i] == 0) continue;
                likeliest = Math.Max(likeliest, row[i]);
                float score = row[i] * _weights[i];
                if (score > bestScore) { bestScore = score; best = i; }
            }
            // The weights choose between characters, not whether there is one.
            if (row[0] >= likeliest) best = 0;
            if (best != 0 && best != previous)
            {
                double x = (step + 0.5) / steps * width - origin;
                while (nextMark < marks.Count && marks[nextMark].X <= x) text.Append(marks[nextMark++].Character);
                text.Append(_characters[best]);
                confidence += row[best];
                characters++;
            }
            previous = best;
        }
        while (nextMark < marks.Count) text.Append(marks[nextMark++].Character);

        // A mark that did not join its character was a stray dot.
        string result = text.ToString().Normalize(NormalizationForm.FormC)
            .Replace("\u3099", "").Replace("\u309A", "").Trim();
        result = JoinSpacedWord(result);
        double required = result.Length <= 2 ? 0.9 : 0.7;
        return characters > 0 && confidence / characters >= required && OcrTypes.HasKanaOrKanji(result)
            ? result : null;
    }

    /// <summary>Menus stretch short words to one width: "待 合 室" is one word.
    /// A leading number stays apart.</summary>
    internal static string JoinSpacedWord(string text)
    {
        string[] parts = text.Split([' ', '\u3000'], StringSplitOptions.RemoveEmptyEntries);
        int first = parts.Length > 0 && int.TryParse(parts[0], out _) ? 1 : 0;
        if (parts.Length - first < 2) return text;
        for (int i = first; i < parts.Length; i++)
            if (parts[i].Length != 1 || !OcrTypes.HasKanaOrKanji(parts[i])) return text;
        string word = string.Concat(parts[first..]);
        return first == 0 ? word : parts[0] + " " + word;
    }
}
