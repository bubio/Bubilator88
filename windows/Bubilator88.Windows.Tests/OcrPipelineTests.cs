using System;
using System.Collections.Generic;
using System.Linq;
using Bubilator88.Windows;
using Bubilator88.Windows.Ocr;
using Xunit;

namespace Bubilator88.Windows.Tests;

/// <summary>
/// Unit tests for the parts of the translation overlay that need no model: the
/// text helpers, the search for lines on the screen, the voicing marks, the
/// model input and output, the tokenizer and the letterbox math shared with
/// D3DScreen. OnnxTranslationEngine is not linked here.
/// </summary>
public sealed class OcrPipelineTests
{
    [Theory]
    [InlineData("こんにちは", true, false)]
    [InlineData("カタカナ", true, false)]
    [InlineData("漢字", true, true)]
    [InlineData("、。ー", false, false)] // punctuation alone is not worth a frame
    [InlineData("Hello123", false, false)]
    [InlineData("", false, false)]
    public void JapaneseText_IsDetected(string text, bool hasJapanese, bool hasKanji)
    {
        Assert.Equal(hasJapanese, OcrTypes.HasKanaOrKanji(text));
        Assert.Equal(hasKanji, OcrTypes.HasKanji(text));
    }

    [Fact]
    public void KatakanaToHiragana_ConvertsFullwidthKatakana()
        => Assert.Equal("かたかな", OcrTypes.KatakanaToHiragana("カタカナ"));

    [Theory]
    [InlineData("なにか みせる", "なにかみせる")]
    [InlineData("レベル 5 10 20", "レベル 5 10 20")]
    [InlineData("LOAD DISK を　いれて", "LOAD DISK をいれて")]
    public void CloseKanaSpaces_KeepsNumbersApart(string text, string expected)
        => Assert.Equal(expected, OcrTypes.CloseKanaSpaces(text));

    // MARK: - Lines

    private const int Black = 0, White = 0xFFFFFF, Blue = 0xFF0000, Green = 0x00FF00;

    private static byte[] Screen(int color = Black)
    {
        var pixels = new byte[640 * 400 * 4];
        Fill(pixels, 0, 0, 640, 400, color);
        return pixels;
    }

    private static void Fill(byte[] pixels, int x, int y, int width, int height, int color)
    {
        for (int py = y; py < y + height; py++)
            for (int px = x; px < x + width; px++)
            {
                int i = (py * 640 + px) * 4;
                (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]) =
                    ((byte)color, (byte)(color >> 8), (byte)(color >> 16), 255);
            }
    }

    /// <summary>Boxes of 14x14 on a 16 pixel grid, like full-width characters.</summary>
    private static void Text(byte[] pixels, int x, int y, int count, int color)
    {
        for (int i = 0; i < count; i++)
        {
            Fill(pixels, x + i * 16, y, 14, 2, color);
            Fill(pixels, x + i * 16, y + 12, 14, 2, color);
            Fill(pixels, x + i * 16, y, 2, 14, color);
            Fill(pixels, x + i * 16 + 12, y, 2, 14, color);
        }
    }

    private static (int, int, int, int)[] Rects(byte[] pixels)
        => TextLineFinder.Find(pixels).Select(l => (l.X, l.Y, l.Width, l.Height)).ToArray();

    [Fact]
    public void Lines_BlankScreenHasNone() => Assert.Empty(Rects(Screen(Blue)));

    [Fact]
    public void Lines_AreReadAsRows_EvenThoughTheColumnsLineUp()
    {
        byte[] pixels = Screen();
        Text(pixels, 32, 100, 10, White);
        Text(pixels, 32, 120, 10, White);

        Assert.Equal([(32, 100, 158, 14), (32, 120, 158, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_WideGapSeparatesTexts()
    {
        byte[] pixels = Screen();
        Text(pixels, 32, 100, 5, White);
        Text(pixels, 320, 100, 5, White);

        Assert.Equal([(32, 100, 78, 14), (320, 100, 78, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_TextOnAHighlightBarIsFound()
    {
        byte[] pixels = Screen();
        Fill(pixels, 100, 100, 200, 18, Blue);
        Text(pixels, 120, 102, 6, White);

        var line = Assert.Single(TextLineFinder.Find(pixels));
        Assert.Equal((120, 102, 94, 14), (line.X, line.Y, line.Width, line.Height));
        Assert.Equal(255, line.Ink[0]);
        Assert.Equal(0, line.Ink[5 * line.Width + 5]); // inside of the first box
    }

    [Fact]
    public void Lines_MenuKeyInAnotherColorIsLeftOut()
    {
        byte[] pixels = Screen();
        Text(pixels, 32, 100, 1, Green);
        Text(pixels, 56, 100, 5, White);

        Assert.Equal([(56, 100, 78, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_KeyOfTheNextEntryEndsTheFirst()
    {
        byte[] pixels = Screen();
        Text(pixels, 32, 100, 5, White);
        Fill(pixels, 120, 100, 6, 14, Green);
        Text(pixels, 130, 100, 5, White);

        Assert.Equal([(32, 100, 78, 14), (130, 100, 78, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_ColoredWordStaysInItsSentence()
    {
        byte[] pixels = Screen();
        Text(pixels, 32, 100, 3, White);
        Text(pixels, 88, 100, 3, Green);
        Text(pixels, 136, 100, 3, White);

        Assert.Equal([(32, 100, 150, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_WhiteTextOverAPictureIsFound()
    {
        byte[] pixels = Screen();
        for (int y = 60; y < 200; y += 2) // speckles leave no blank row
            for (int x = y % 14; x < 640; x += 14) Fill(pixels, x, y, 1, 2, Green);
        Text(pixels, 32, 100, 10, White);

        Assert.Equal([(32, 100, 158, 14)], Rects(pixels));
    }

    [Fact]
    public void Lines_LargeCharactersWithoutABlankRowAreSplit()
    {
        byte[] pixels = Screen();
        for (int row = 0; row < 3; row++)
        {
            int y = 100 + row * 32;
            for (int i = 0; i < 10; i++)
            {
                Fill(pixels, 32 + i * 32, y + 1, 28, 2, White);
                Fill(pixels, 32 + i * 32, y + 28, 28, 2, White);
                Fill(pixels, 32 + i * 32, y + 1, 2, 29, White);
                Fill(pixels, 32 + i * 32 + 26, y + 1, 2, 29, White);
            }
            Fill(pixels, 40 + row * 32, y, 2, 32, White); // touches the next row
        }

        var lines = TextLineFinder.Find(pixels);
        Assert.Equal(3, lines.Count);
        Assert.All(lines, l => Assert.True(l.Width == 316 && l.Height is >= 28 and <= 34));
    }

    [Fact]
    public void Lines_SolidPictureIsNotText()
    {
        byte[] pixels = Screen();
        Fill(pixels, 200, 100, 120, 20, White);

        Assert.Empty(Rects(pixels));
    }

    // MARK: - Voicing marks

    private static byte[] Ink(params string[] rows)
        => rows.SelectMany(r => r.Select(c => (byte)(c == '#' ? 255 : 0))).ToArray();

    [Fact]
    public void VoicingMarks_DakutenCellIsTakenOut()
    {
        byte[] ink = Ink(
            "######..#..#..........######",
            "#....#...#..#.........#....#",
            "#....#................#....#",
            "#....#................#....#",
            "#....#................#....#",
            "######................######");

        var (result, width, marks) = VoicingMarks.Extract(ink, 28, 6);

        Assert.Equal([new VoicingMark(8, '\u3099')], marks);
        Assert.Equal(28 - 14, width); // the mark and what follows it, up to one cell
        Assert.Equal(width * 6, result.Length);
    }

    [Fact]
    public void VoicingMarks_RingIsAHandakuten()
    {
        byte[] ink = Ink(
            "######..####",
            "#....#..#..#",
            "#....#..#..#",
            "#....#..####",
            "#....#......",
            "######......",
            "#....#......");

        var (_, width, marks) = VoicingMarks.Extract(ink, 12, 7);

        Assert.Equal('\u309A', Assert.Single(marks).Character);
        Assert.Equal(8, width);
    }

    [Fact]
    public void VoicingMarks_FullHeightCharactersStay()
    {
        byte[] ink = Ink(
            "######..######",
            "#....#..#....#",
            "#....#..#....#",
            "######..######");

        var (result, width, marks) = VoicingMarks.Extract(ink, 14, 4);

        Assert.Empty(marks);
        Assert.Equal(14, width);
        Assert.Same(ink, result);
    }

    // MARK: - Model input and output

    [Fact]
    public void Scale2x_PreservesFlatColor()
        => Assert.All(ImagePreprocessor.Scale2x([7, 7, 7, 7], 2, 2), v => Assert.Equal(7, v));

    [Fact]
    public void Scale2x_SmoothsADiagonal()
    {
        byte[] result = ImagePreprocessor.Scale2x([0, 0, 0, 0, 0, 255, 0, 255, 0], 3, 3);

        // The centre pixel gets the corner that points at the two set ones.
        Assert.Equal([0, 0, 0, 255], [result[14], result[15], result[20], result[21]]);
    }

    [Fact]
    public void ModelInput_IsDarkOnLightWithAMargin()
    {
        byte[] ink = new byte[40 * 14];
        Array.Fill(ink, (byte)255);

        var (values, width) = ImagePreprocessor.ModelInput(ink, 40, 14);

        Assert.Equal((int)Math.Round((40 + 12) * 48.0 / (14 + 6)), width);
        Assert.Equal(3 * 48 * width, values.Length);
        Assert.Equal(1f, values[0]);
        Assert.Equal(-1f, values[24 * width + width / 2]);
        Assert.Equal(values[24 * width + 60], values[(48 * 2 + 24) * width + 60]);
    }

    /// <summary>One row of scores per step, with one certain class each.</summary>
    private static float[] Scores(CharacterTable table, float score, params int[] classes)
    {
        var scores = new float[classes.Length * table.Count];
        for (int i = 0; i < classes.Length; i++) scores[i * table.Count + classes[i]] = score;
        return scores;
    }

    // 0 blank, 1 か, 2 ん, 3 a character Shift_JIS does not have, 4 a level 2 kanji, 5 字
    private static readonly CharacterTable SmallTable = new("\nか\nん\n\n\t彁\n字\n ");

    [Fact]
    public void Decode_MergesRepeatsAndDropsBlanks()
        => Assert.Equal("かんん", SmallTable.Decode(Scores(SmallTable, 0.95f, 0, 1, 1, 0, 2, 0, 2), [], 70, 0));

    [Fact]
    public void Decode_PutsMarksBehindTheirCharacter()
        => Assert.Equal("がん", SmallTable.Decode(Scores(SmallTable, 0.95f, 0, 1, 0, 0, 0, 0, 2, 0), [new(38, '\u3099')], 92, 6));

    [Fact]
    public void Decode_DropsAMarkThatDoesNotFit()
        => Assert.Equal("かん", SmallTable.Decode(Scores(SmallTable, 0.95f, 0, 1, 0, 2, 0), [new(60, '\u3099')], 50, 0));

    [Fact]
    public void Decode_RejectsAnUnsureLine()
        => Assert.Null(SmallTable.Decode(Scores(SmallTable, 0.6f, 1, 2, 1, 2), [], 40, 0));

    [Fact]
    public void Decode_PrefersACommonKanji()
    {
        float[] scores = new float[SmallTable.Count];
        (scores[3], scores[4], scores[5]) = (0.99f, 0.95f, 0.5f);

        // The common kanji wins, but at a score that is too low to show it.
        Assert.Null(SmallTable.Decode(scores, [], 10, 0));
        scores[5] = 0.92f;
        Assert.Equal("字", SmallTable.Decode(scores, [], 10, 0));
    }

    [Fact]
    public void Decode_KeepsARareKanjiThatIsLikelierThanABlank()
    {
        float[] scores = new float[SmallTable.Count];
        (scores[0], scores[4]) = (0.05f, 0.95f);
        Assert.Equal("彁", SmallTable.Decode(scores, [], 10, 0));
        (scores[0], scores[4]) = (0.3f, 0.92f); // 0.92 * 0.3 is less than the blank
        Assert.Equal("彁", SmallTable.Decode(scores, [], 10, 0));
    }

    [Fact]
    public void CharacterTable_HasNoHalfWidthKatakana()
        => Assert.DoesNotContain(CharacterTable.Load().Characters, c => c.Length == 1 && c[0] is >= '\uFF61' and <= '\uFF9F');

    [Theory]
    [InlineData("待 合 室", "待合室")]
    [InlineData("1 待 合 室", "1 待合室")]
    [InlineData("なにか みせる", "なにか みせる")]
    [InlineData("1 北", "1 北")]
    public void JoinSpacedWord_ClosesAStretchedWord(string text, string expected)
        => Assert.Equal(expected, CharacterTable.JoinSpacedWord(text));

    [Fact]
    public void CharacterTable_ShippedFileMatchesTheModel()
        => Assert.Equal(18710, CharacterTable.Load().Count);

    // MARK: - Tokenizer

    private static readonly SentencePieces Pieces = new(string.Join('\n',
        "</s>\t0", "<unk>\t0", "\u2581\t-3", "見\t-5", "る\t-5", "見る\t-6", "\u2581look\t-4", "A\t-7", "<pad>\t0"));

    [Theory]
    [InlineData("見る", new long[] { 2, 5, 0 })]
    [InlineData("る見", new long[] { 2, 4, 3, 0 })]
    [InlineData("  見る　Ａ ", new long[] { 2, 5, 2, 7, 0 })] // NFKC and single spaces
    [InlineData("見☃☃る", new long[] { 2, 3, 1, 4, 0 })]
    public void Encode_FindsTheBestPieces(string text, long[] expected)
        => Assert.Equal(expected, Pieces.Encode(text));

    [Fact]
    public void Decode_JoinsPieces() => Assert.Equal("look A", Pieces.Decode([6, 2, 7]));

    [Fact]
    public void TrimRepetition_KeepsOnePhrase()
    {
        var tokens = new List<long> { 9, 5, 6, 5, 6, 5, 6 };
        SentencePieces.TrimRepetition(tokens);
        Assert.Equal([9, 5, 6], tokens);
        SentencePieces.TrimRepetition(tokens);
        Assert.Equal([9, 5, 6], tokens);
    }

    [Fact]
    public void TrimRepetition_EndlessPhraseIsCutToOne()
    {
        // The length limit may stop in the middle of the phrase.
        var tokens = new List<long> { 9 };
        for (int i = 0; i < 61; i++) tokens.Add(5 + i % 2);
        SentencePieces.TrimRepetition(tokens);
        Assert.Equal([9, 5, 6], tokens);
    }

    /// <summary>Tokens: 0 end, 1 unknown, 2 to 4 text, 5 start. The likely first
    /// token 2 leads nowhere good; 3 is followed by a certain 4 and the end.</summary>
    private static float[] Model(long[] tokens, int rows)
    {
        int length = tokens.Length / rows;
        return Enumerable.Range(0, rows).SelectMany(row => (int)tokens[(row + 1) * length - 1] switch
        {
            5 => new[] { 0.01f, 0.9f, 0.5f, 0.4f, 0.01f, 0.01f },
            2 => [0.2f, 0.01f, 0.2f, 0.2f, 0.2f, 0.01f],
            3 => [0.01f, 0.01f, 0.01f, 0.01f, 0.9f, 0.01f],
            _ => [0.9f, 0.01f, 0.01f, 0.01f, 0.01f, 0.01f],
        }).Select(p => MathF.Log(p)).ToArray();
    }

    [Theory]
    [InlineData(1, new long[] { 2 })]
    [InlineData(4, new long[] { 3, 4 })]
    public void BeamSearch_FindsTheBetterWhole(int beams, long[] expected)
        => Assert.Equal(expected, BeamSearch.Run(beams, 20, start: 5, end: 0, firstText: 2, Model));

    [Fact]
    public void BeamSearch_StopsAtTheLimit()
    {
        int calls = 0;
        BeamSearch.Run(1, 7, start: 5, end: 0, firstText: 2, (_, _) => { calls++; return [-50, 0, 9, 0, 0, 0]; });
        Assert.Equal(7, calls);
    }

    [Theory]
    [InlineData(2000f, 1000f, 200f, 0f, 1600f, 1000f)]  // wider than 640:400 -> pillarbox
    [InlineData(800f, 1000f, 0f, 250f, 800f, 500f)]     // narrower than 640:400 -> letterbox
    public void ContentRect_NormalAspectFit_CentersLetterbox(
        float panelW, float panelH, float expectedX, float expectedY, float expectedW, float expectedH)
    {
        var (x, y, w, h) = PixelMath.ContentRect(panelW, panelH, 640f, 400f, integerScaling: false);

        AssertClose(expectedX, x);
        AssertClose(expectedY, y);
        AssertClose(expectedW, w);
        AssertClose(expectedH, h);
    }

    [Fact]
    public void ContentRect_IntegerScaling_SnapsToWholeMultiple()
    {
        var (x, y, w, h) = PixelMath.ContentRect(1930f, 1210f, 640f, 400f, integerScaling: true);

        AssertClose(5f, x);
        AssertClose(5f, y);
        AssertClose(1920f, w);
        AssertClose(1200f, h);
    }

    [Fact]
    public void ContentRect_IntegerScaling_FallsBackToAspectFit_WhenPanelSmallerThanNative()
    {
        // Panel smaller than the 640x400 source: scale would be 0, so this
        // must fall through to the normal aspect-fit rather than collapsing
        // the content rect to nothing.
        var (x, y, w, h) = PixelMath.ContentRect(300f, 200f, 640f, 400f, integerScaling: true);

        AssertClose(0f, x);
        AssertClose(6.25f, y);
        AssertClose(300f, w);
        AssertClose(187.5f, h);
    }

    private static void AssertClose(float expected, float actual)
        => Assert.True(System.Math.Abs(expected - actual) < 0.01f, $"expected {expected}, got {actual}");
}
