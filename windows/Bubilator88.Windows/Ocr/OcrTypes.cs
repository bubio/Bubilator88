using System.Text;
using System.Text.RegularExpressions;
using Windows.Foundation;

namespace Bubilator88.Windows.Ocr;

/// <summary>One line of Japanese on the screen. <see cref="NormalizedRect"/> is
/// 0..1 with a top-left origin; <see cref="Translation"/> is null until there
/// is one.</summary>
internal sealed record OcrDetection(Rect NormalizedRect, string Text, string? Translation);

/// <summary>Dependency-free text helpers for the translation overlay.</summary>
internal static partial class OcrTypes
{
    public static bool HasKanaOrKanji(string text)
    {
        foreach (char c in text)
            if (c is >= '\u3041' and <= '\u30FA' || IsKanji(c)) return true;
        return false;
    }

    public static bool HasKanji(string text)
    {
        foreach (char c in text)
            if (IsKanji(c)) return true;
        return false;
    }

    private static bool IsKanji(char c) => c is >= '\u4E00' and <= '\u9FFF';

    /// <summary>
    /// Convert katakana to hiragana. PC-8801 programs print whole sentences in
    /// katakana, which would otherwise pass for loanwords. Mirrors macOS
    /// TranslationManager.katakanaToHiragana(_:).
    /// </summary>
    public static string KatakanaToHiragana(string text)
    {
        var sb = new StringBuilder(text.Length);
        // The katakana block has its hiragana counterparts 0x60 below.
        foreach (char c in text) sb.Append(c is >= 'ァ' and <= 'ヶ' ? (char)(c - 0x60) : c);
        return sb.ToString();
    }

    /// <summary>Closes the spaces between kana words, for the kanji conversion.
    /// Numbers and Latin words stay apart.</summary>
    public static string CloseKanaSpaces(string text) => KanaSpaces().Replace(text, "");

    [GeneratedRegex("(?<![A-Za-z0-9Ａ-Ｚａ-ｚ０-９])[ \\u3000]+(?![A-Za-z0-9Ａ-Ｚａ-ｚ０-９])")]
    private static partial Regex KanaSpaces();
}
