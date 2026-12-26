using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics.Tensors;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// Searches the most likely output of a translation model. Always taking the
/// single best next token goes wrong on short commands: "ドアを調べる" (examine the
/// door) became "Example".
/// </summary>
internal static class BeamSearch
{
    private sealed record Candidate(long[] Tokens, double Score)
    {
        /// <summary>Per token, or short texts would always win.</summary>
        public double Average => Score / Tokens.Length;
    }

    /// <summary>
    /// Returns the tokens between <paramref name="start"/> and
    /// <paramref name="end"/>. <paramref name="next"/> gets rows x length tokens
    /// and returns one row of logits per row of tokens. Tokens from
    /// <paramref name="firstText"/> up to <paramref name="start"/> are text.
    /// </summary>
    public static List<long> Run(int beams, int limit, long start, int end, int firstText,
        Func<long[], int, float[]> next)
    {
        var open = new List<Candidate> { new([start], 0) };
        Candidate? best = null;
        for (int length = 1; length <= limit; length++)
        {
            float[] logits = next(open.SelectMany(c => c.Tokens).ToArray(), open.Count);
            int classes = logits.Length / open.Count;
            var extended = new List<Candidate>();
            for (int row = 0; row < open.Count; row++)
            {
                var scores = logits.AsSpan(row * classes, classes);
                double total = LogSumExp(scores);
                var candidate = open[row];

                var ended = new Candidate([.. candidate.Tokens, end], candidate.Score + scores[end] - total);
                if (best is null || ended.Average > best.Average) best = ended;

                var text = scores[firstText..(int)start];
                for (int i = 0; i < beams; i++)
                {
                    int token = TensorPrimitives.IndexOfMax(text);
                    extended.Add(new([.. candidate.Tokens, firstText + token], candidate.Score + text[token] - total));
                    text[token] = float.NegativeInfinity;
                }
            }
            open = extended.OrderByDescending(c => c.Score).Take(beams).ToList();
            // Drops what would lose if it ended now. A long certain rest could still
            // raise the average, but waiting for the limit takes 2.4 times as long
            // and the translations are not clearly better.
            open.RemoveAll(c => c.Score / (length + 2) <= best!.Average);
            if (open.Count == 0) break;
        }
        return best!.Tokens[1..^1].ToList();
    }

    private static double LogSumExp(ReadOnlySpan<float> values)
    {
        float max = TensorPrimitives.Max(values);
        double sum = 0;
        foreach (float value in values) sum += Math.Exp(value - max);
        return max + Math.Log(sum);
    }
}
