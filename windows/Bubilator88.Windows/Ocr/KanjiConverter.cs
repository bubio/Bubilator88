using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.Marshalling;

namespace Bubilator88.Windows.Ocr;

/// <summary>
/// Turns kana into ordinary Japanese with the conversion engine of Microsoft IME.
/// Many PC-8801 games print only kana, and the translation model spells such text
/// out in Latin letters instead of translating it.
///
/// Create and use it on one STA thread.
/// </summary>
internal sealed partial class KanjiConverter : IDisposable
{
    private const uint InProcessServer = 1;

    private readonly IFELanguage _ime;

    private KanjiConverter(IFELanguage ime) => _ime = ime;

    /// <summary>Null when Windows has no Japanese input method.</summary>
    public static KanjiConverter? Create()
    {
        if (CLSIDFromProgID("MSIME.Japan", out Guid classId) < 0
            || CoCreateInstance(in classId, 0, InProcessServer, typeof(IFELanguage).GUID, out var ime) < 0
            || ime is null) return null;
        if (ime.Open() == 0) return new KanjiConverter(ime);
        Release(ime);
        return null;
    }

    /// <summary>Null when the input method has no conversion.</summary>
    public string? Convert(string hiragana)
        => _ime.GetConversion(hiragana, 1, -1, out string? text) == 0 && !string.IsNullOrEmpty(text) ? text : null;

    public void Dispose()
    {
        _ime.Close();
        Release(_ime);
    }

    /// <summary>The garbage collector would release the object on its own
    /// thread, after the STA thread of the object has ended.</summary>
    private static void Release(IFELanguage ime) => ((ComObject)(object)ime).FinalRelease();

    [LibraryImport("ole32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int CLSIDFromProgID(string progId, out Guid classId);

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(in Guid classId, nint outer, uint context, in Guid interfaceId,
        [MarshalUsing(typeof(UniqueComInterfaceMarshaller<IFELanguage>))] out IFELanguage? instance);

    /// <summary>From msime.h. The order of the methods is the vtable.</summary>
    [GeneratedComInterface]
    [Guid("019F7152-E6DB-11d0-83C3-00C04FDDB82E")]
    internal partial interface IFELanguage
    {
        [PreserveSig] int Open();
        [PreserveSig] int Close();
        [PreserveSig] int GetJMorphResult(uint request, uint mode, int length, nint input, nint info, out nint result);
        [PreserveSig] int GetConversionModeCaps(out uint caps);
        [PreserveSig] int GetPhonetic([MarshalAs(UnmanagedType.BStr)] string text, int start, int length,
            [MarshalAs(UnmanagedType.BStr)] out string? phonetic);
        [PreserveSig] int GetConversion([MarshalAs(UnmanagedType.BStr)] string text, int start, int length,
            [MarshalAs(UnmanagedType.BStr)] out string? result);
    }
}
