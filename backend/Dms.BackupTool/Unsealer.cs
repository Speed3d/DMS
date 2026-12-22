using System.IO.Compression;
using Dms.Domain;

namespace Dms.BackupTool;

/// <summary>يفكّ نسخةً إلى مجلد: <c>database.bak</c> · <c>files</c> · <c>server-keys.json</c>.</summary>
public static class Unsealer
{
    /// <returns>المجلد الذي وُضعت فيه المحتويات.</returns>
    public static string Run(string file, string secret, string outputRoot, Action<string, int> report)
    {
        var header = BackupCrypto.ReadHeader(file);
        report("التحقّق من كلمة المرور", 0);
        var key = BackupCrypto.Unlock(header, secret) ?? throw new ValidationException(BackupCrypto.WrongSecret);

        var target = Path.Combine(outputRoot, Path.GetFileNameWithoutExtension(file));
        // لا تُكتب فوق مجلدٍ قائم — قد يكون فكّاً سابقاً عدّل صاحبه فيه.
        for (var i = 2; Directory.Exists(target); i++) target = Path.Combine(outputRoot, $"{Path.GetFileNameWithoutExtension(file)} ({i})");
        Directory.CreateDirectory(target);
        var zipPath = Path.Combine(target, "~archive.tmp");
        var ok = false;
        try
        {
            var total = Math.Max(1, new FileInfo(file).Length);
            using (var i = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20))
            using (var o = new FileStream(zipPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20))
                BackupCrypto.Decrypt(i, o, key, done => report("فكّ التشفير", (int)(done * 100 / total)));
            report("استخراج الملفات", 100);
            ZipFile.ExtractToDirectory(zipPath, target);
            ok = true;
            return target;
        }
        finally
        {
            File.Delete(zipPath);
            if (!ok) try { Directory.Delete(target, true); } catch (IOException) { /* أفضل جهد */ }
        }
    }
}
