using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// The unigram SentencePiece vocabulary of the translation model.
/// scripts/convert_elanmt_onnx.py stores it as one "piece, tab, score" row per
/// token.
/// </summary>
internal sealed class SentencePieces
{
    public const int EndOfText = 0;
    public const int Unknown = 1;

    /// <summary>The last token.</summary>
    public int Padding => _pieces.Length - 1;

    private const char Space = '\u2581';
    private const float UnknownPenalty = 10;

    private readonly string[] _pieces;
    private readonly float[] _scores;
    private readonly Dictionary<string, int> _ids = new(StringComparer.Ordinal);
    private readonly int _longest;
    private readonly float _unknownScore;

    public SentencePieces(string table)
    {
        string[] rows = table.Split('\n');
        _pieces = new string[rows.Length];
        _scores = new float[rows.Length];
        for (int i = 0; i < rows.Length; i++)
        {
            int tab = rows[i].IndexOf('\t');
            _pieces[i] = rows[i][..tab];
            _scores[i] = float.Parse(rows[i].AsSpan(tab + 1), CultureInfo.InvariantCulture);
            _unknownScore = Math.Min(_unknownScore, _scores[i] - UnknownPenalty);
            // The control tokens never match text.
            if (i > Unknown && i < Padding) _ids[_pieces[i]] = i;
            _longest = Math.Max(_longest, _pieces[i].Length);
        }
    }

    /// <summary>The most likely tokens for a text, with the end mark.</summary>
    public long[] Encode(string text)
    {
        // The model was trained with NFKC, except for the wave dash.
        string[] words = string.Join('～', text.Split('～').Select(t => t.Normalize(NormalizationForm.FormKC)))
            .Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        string input = Space + string.Join(Space, words);

        var lookup = _ids.GetAlternateLookup<ReadOnlySpan<char>>();
        var best = new (double Score, int Start, int Id)[input.Length + 1];
        Array.Fill(best, (double.NegativeInfinity, 0, Unknown), 1, input.Length);
        for (int start = 0; start < input.Length; start++)
        {
            for (int end = start + 1; end <= Math.Min(input.Length, start + _longest); end++)
            {
                double score;
                if (lookup.TryGetValue(input.AsSpan(start, end - start), out int id)) score = _scores[id];
                else if (end == start + 1) (id, score) = (Unknown, _unknownScore);
                else continue;
                score += best[start].Score;
                if (score > best[end].Score) best[end] = (score, start, id);
            }
        }

        var tokens = new List<long> { EndOfText };
        for (int end = input.Length; end > 0; end = best[end].Start)
        {
            // A run of unknown characters is one token.
            if (best[end].Id != Unknown || tokens[^1] != Unknown) tokens.Add(best[end].Id);
        }
        tokens.Reverse();
        return tokens.ToArray();
    }

    public string Decode(IEnumerable<long> tokens)
    {
        var text = new StringBuilder();
        foreach (long token in tokens) text.Append(_pieces[token]);
        return text.Replace(Space, ' ').ToString().Trim();
    }

    /// <summary>When the tokens end with the same phrase at least three times
    /// in a row, keeps one of them.</summary>
    public static void TrimRepetition(List<long> tokens)
    {
        for (int length = 1; length <= 4; length++)
        {
            int start = tokens.Count - length;
            while (start > 0 && tokens[start - 1] == tokens[start - 1 + length]) start--;
            if (tokens.Count - start < length * 3) continue;
            tokens.RemoveRange(start + length, tokens.Count - start - length);
            return;
        }
    }
}
