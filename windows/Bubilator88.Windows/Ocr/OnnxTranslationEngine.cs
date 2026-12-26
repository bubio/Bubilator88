using System;
using System.IO;
using Microsoft.ML.OnnxRuntime;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// Reads lines with PP-OCRv6 small and translates them to English with ElanMT,
/// both on the CPU: the inputs are tiny, and the GPU belongs to the screen filter.
/// Create and use it on one STA thread.
/// </summary>
internal sealed class OnnxTranslationEngine : ITranslationEngine
{
    private const int Beams = 4;

    private readonly CharacterTable _characters = CharacterTable.Load();
    private readonly SessionOptions _sessionOptions;
    private readonly RunOptions _runOptions = new();
    private readonly InferenceSession _reader;
    private readonly InferenceSession _encoder;
    private readonly InferenceSession _decoder;
    private readonly SentencePieces _pieces;
    private readonly KanjiConverter? _kanji;

    public OnnxTranslationEngine(string readerPath, string encoderPath, string decoderPath)
    {
        // Leave cores for the emulation and render threads. Spinning would keep
        // them busy between two lines.
        _sessionOptions = new SessionOptions { IntraOpNumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4) };
        _sessionOptions.AddSessionConfigEntry("session.intra_op.allow_spinning", "0");
        try
        {
            _reader = new InferenceSession(readerPath, _sessionOptions);
            _encoder = new InferenceSession(encoderPath, _sessionOptions);
            _decoder = new InferenceSession(decoderPath, _sessionOptions);
            _pieces = new SentencePieces(_encoder.ModelMetadata.CustomMetadataMap["pieces"]);
            _kanji = KanjiConverter.Create();
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    public string? Read(TextLine line)
    {
        var (ink, width, marks) = VoicingMarks.Extract(line.Ink, line.Width, line.Height);
        var (values, modelWidth) = ImagePreprocessor.ModelInput(ink, width, line.Height);
        using var input = OrtValue.CreateTensorValueFromMemory(values,
            [1, 3, ImagePreprocessor.ModelHeight, modelWidth]);
        using var outputs = _reader.Run(_runOptions, _reader.InputNames, [input], _reader.OutputNames);
        if (outputs[0].GetTensorTypeAndShape().Shape[2] != _characters.Count)
            throw new InvalidDataException("The recognition model does not match its character table.");
        return _characters.Decode(outputs[0].GetTensorDataAsSpan<float>(), marks,
            width + 2 * ImagePreprocessor.MarginX, ImagePreprocessor.MarginX);
    }

    public string Translate(string text)
    {
        if (!OcrTypes.HasKanji(text))
        {
            string kana = OcrTypes.KatakanaToHiragana(OcrTypes.CloseKanaSpaces(text));
            text = _kanji?.Convert(kana) ?? text;
        }

        long[] source = _pieces.Encode(text);
        using var sourceValue = OrtValue.CreateTensorValueFromMemory(source, [1, source.Length]);
        using var memory = _encoder.Run(_runOptions, ["ids"], [sourceValue], ["memory"]);

        // The padding token doubles as the start mark. The limit stops the rare
        // translation that repeats itself for ever.
        var tokens = BeamSearch.Run(Beams, Math.Min(120, source.Length * 3 + 10), start: _pieces.Padding,
            end: SentencePieces.EndOfText, firstText: SentencePieces.Unknown + 1, (target, rows) =>
            {
                using var targetValue = OrtValue.CreateTensorValueFromMemory(target, [rows, target.Length / rows]);
                using var outputs = _decoder.Run(_runOptions, ["ids", "memory"], [targetValue, memory[0]], ["logits"]);
                return outputs[0].GetTensorDataAsSpan<float>().ToArray();
            });
        SentencePieces.TrimRepetition(tokens);
        return _pieces.Decode(tokens);
    }

    public void Dispose()
    {
        _kanji?.Dispose();
        _decoder?.Dispose();
        _encoder?.Dispose();
        _reader?.Dispose();
        _runOptions.Dispose();
        _sessionOptions.Dispose();
    }
}
