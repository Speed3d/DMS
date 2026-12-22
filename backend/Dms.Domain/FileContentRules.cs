using System.IO.Compression;

namespace Dms.Domain;

/// <summary>هل محتوى الملف هو ما يقوله اسمه؟ (ADR-065)</summary>
/// <remarks>
/// 🔴 <b>كان الفحص على الامتداد وحده</b> (وعلى ما يدّعيه المتصفّح في الشعار والقوالب): أيُّ ملفٍّ أُعيدت
/// تسميته إلى <c>.pdf</c> يُحفظ ويُعرض لزملاء يثقون بمرفقات النظام.
/// <para>⚠️ <b>والقاعدة متسامحة حيث لا خطر</b>: صورةٌ حقيقية بامتداد صورةٍ آخر تُقبل في المرفقات (واتساب
/// والهواتف تخلط بينها). والمرفقات المحفوظة سابقاً لا تُفحص.</para>
/// </remarks>
public static class FileContentRules
{
    /// <summary>يفحص مرفقاً — ويرمي <see cref="ValidationException"/> برسالةٍ عربية.</summary>
    public static void EnsureAttachment(string fileName, byte[] content)
    {
        var ext = Path.GetExtension(fileName).ToLowerInvariant();
        var ok = ext switch
        {
            ".pdf" => IsPdf(content),
            ".jpg" or ".jpeg" or ".png" => IsAnyImage(content),
            ".docx" => IsOffice(content, "word/"),
            ".xlsx" => IsOffice(content, "xl/"),
            ".zip" => IsZip(content),
            ".dwg" => Starts(content, "AC10"u8) || Starts(content, "AC1."u8) || Starts(content, "AC2."u8),
            _ => true,   // الامتداد نفسه يفحصه المستدعي
        };
        if (!ok)
            throw new ValidationException(
                $"محتوى الملف «{Path.GetFileName(fileName)}» لا يطابق امتداده ({ext}). تأكّد أنه يُفتح على جهازك ثم أعد رفعه.");
    }

    /// <summary>صورةٌ يرسمها الـPDF والبطاقات: PNG أو JPEG <b>فعلاً</b>.</summary>
    public static void EnsurePngOrJpeg(byte[] content)
    {
        if (!IsPng(content) && !IsJpeg(content))
            throw new ValidationException("الملف ليس صورة PNG أو JPG فعلاً. افتح الصورة واحفظها بإحدى الصيغتين ثم أعد رفعها.");
    }

    private static bool Starts(byte[] c, ReadOnlySpan<byte> magic, int at = 0)
        => c.Length >= at + magic.Length && c.AsSpan(at, magic.Length).SequenceEqual(magic);

    // المواصفة تسمح ببايتاتٍ قبل الترويسة ضمن أوّل 1024 — وبعض الماسحات تكتبها.
    private static bool IsPdf(byte[] c)
        => c.AsSpan(0, Math.Min(c.Length, 1024)).IndexOf("%PDF-"u8) >= 0;

    private static bool IsJpeg(byte[] c) => Starts(c, [0xFF, 0xD8, 0xFF]);
    private static bool IsPng(byte[] c) => Starts(c, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

    private static bool IsAnyImage(byte[] c)
        => IsJpeg(c) || IsPng(c) || Starts(c, "GIF8"u8) || Starts(c, "BM"u8)
           || (Starts(c, "RIFF"u8) && Starts(c, "WEBP"u8, 8));

    private static bool IsZip(byte[] c)
        => Starts(c, [0x50, 0x4B, 0x03, 0x04]) || Starts(c, [0x50, 0x4B, 0x05, 0x06]);

    private static bool IsOffice(byte[] c, string folder)
    {
        // ملفّ Office محميٌّ بكلمة مرور حاويةٌ مشفّرة لا zip — مشروعٌ ولا يُرى ما بداخله.
        if (Starts(c, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]))
            return c.AsSpan().IndexOf(System.Text.Encoding.Unicode.GetBytes("EncryptedPackage")) >= 0;

        if (!IsZip(c)) return false;
        try
        {
            // ⚠️ **أسماء المدخلات وحدها — لا يُفكّ شيء**: فلا تنفع قنبلةٌ مضغوطة.
            using var zip = new ZipArchive(new MemoryStream(c, writable: false), ZipArchiveMode.Read);
            bool types = false, body = false;
            foreach (var e in zip.Entries)
            {
                var name = e.FullName.Replace('\\', '/');
                if (name.EndsWith("vbaProject.bin", StringComparison.OrdinalIgnoreCase))
                    throw new ValidationException("الملف يحوي ماكرو (كوداً تنفيذياً)، ولا يُقبل. احفظه بلا ماكرو ثم أعد رفعه.");
                types |= name.Equals("[Content_Types].xml", StringComparison.OrdinalIgnoreCase);
                body |= name.StartsWith(folder, StringComparison.OrdinalIgnoreCase);
            }
            return types && body;
        }
        catch (InvalidDataException) { return false; }
    }
}
