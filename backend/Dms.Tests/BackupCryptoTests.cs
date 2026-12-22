using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using Dms.Domain;

namespace Dms.Tests;

/// <summary>حرّاس صيغة النسخة المشفّرة (ADR-072).</summary>
public sealed class BackupCryptoTests
{
    private const string Password = "كلمة مرور النسخ 2026";
    private const int Fast = 1000; // التكرار الحقيقيّ يُختبر مرّةً واحدة
    private static readonly SealedBackupInfo Info = new("0.25.0", "M37", 16, new DateTime(2026, 12, 22, 0, 0, 0, DateTimeKind.Utc), true);
    private static readonly (BackupKeySet Keys, string Code) Shared = BackupCrypto.CreateKeys(Password, Fast);

    private static byte[] Seal(byte[] plain, int chunk = 64, BackupKeySet? keys = null)
    {
        var ms = new MemoryStream();
        using (var s = BackupCrypto.OpenWrite(ms, keys ?? Shared.Keys, Info, out _, chunk)) s.Write(plain);
        return ms.ToArray();
    }

    private static byte[] Open(byte[] file, string secret)
    {
        var (h, _) = BackupCrypto.ReadHeader(new MemoryStream(file));
        var key = BackupCrypto.Unlock(h, secret) ?? throw new InvalidOperationException("السرّ لم يفتح");
        var o = new MemoryStream();
        BackupCrypto.Decrypt(new MemoryStream(file), o, key);
        return o.ToArray();
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(63)]
    [InlineData(64)]   // حدّ القطعة تماماً
    [InlineData(65)]
    [InlineData(128)]
    [InlineData(1000)]
    public void RoundTrip_WithEitherSecret(int size)
    {
        var plain = RandomNumberGenerator.GetBytes(size);
        var file = Seal(plain);
        Assert.Equal(plain, Open(file, Password));
        Assert.Equal(plain, Open(file, Shared.Code));
    }

    [Fact]
    public void RecoveryCode_SurvivesHandwriting()
    {
        var messy = Shared.Code.ToLowerInvariant().Replace("-", " ").Replace('0', 'o').Replace('1', 'l');
        Assert.Equal(BackupCrypto.RecoveryKind, BackupCrypto.Identify(Shared.Keys.KeyId, Shared.Keys.Wraps, messy));
        Assert.Matches("^([0-9A-HJKMNP-TV-Z]{4}-){7}[0-9A-HJKMNP-TV-Z]{4}$", Shared.Code);
        Assert.Null(BackupCrypto.NormalizeRecovery(Shared.Code[..^1]));
        Assert.Null(BackupCrypto.NormalizeRecovery(Password));
    }

    [Theory]
    [InlineData("كلمة مرور النسخ 2027")]
    [InlineData("")]
    [InlineData(null)]
    public void WrongSecret_DoesNotOpen(string? secret)
        => Assert.Null(BackupCrypto.Unlock(BackupCrypto.ReadHeader(new MemoryStream(Seal([1]))).Header, secret));

    /// <summary>🔴 كلُّ بايتٍ في الملفّ محروس: قلبُ أيٍّ منها يُكشف — لا بياناتٌ مغلوطة بصمت.</summary>
    [Fact]
    public void AnyFlippedByte_IsDetected()
    {
        var plain = Encoding.UTF8.GetBytes(new string('x', 150));
        var file = Seal(plain);
        var (h, _) = BackupCrypto.ReadHeader(new MemoryStream(file));
        var key = BackupCrypto.Unlock(h, Password)!;
        for (var i = 0; i < file.Length; i++)
        {
            var bad = (byte[])file.Clone();
            bad[i] ^= 1;
            Assert.Throws<SealedBackupException>(() => BackupCrypto.Decrypt(new MemoryStream(bad), Stream.Null, key));
        }
    }

    [Fact]
    public void Truncation_Reorder_AndSplice_AreDetected()
    {
        var file = Seal(RandomNumberGenerator.GetBytes(64 * 4));
        var (h, _) = BackupCrypto.ReadHeader(new MemoryStream(file));
        var key = BackupCrypto.Unlock(h, Password)!;
        const int block = 64 + 16;
        var body = file.Length - block * 4;

        void Fails(byte[] f) => Assert.Throws<SealedBackupException>(() => BackupCrypto.Decrypt(new MemoryStream(f), Stream.Null, key));
        for (var cut = 1; cut <= 4; cut++) Fails(file[..^(block * cut)]); // قصٌّ عند حدّ قطعةٍ تماماً
        Fails(file[..^1]);
        Fails([.. file, 0]);
        Fails([.. file[..body], .. file[(body + block)..(body + 2 * block)], .. file[body..(body + block)], .. file[(body + 2 * block)..]]);
        // قطعٌ من نسخةٍ أخرى بالمفاتيح نفسها
        var other = Seal(RandomNumberGenerator.GetBytes(64 * 4));
        Fails([.. file[..body], .. other[body..]]);
    }

    [Fact]
    public void ChangePassword_KeepsTheRecoveryCode_AndOldFilesKeepTheirPassword()
    {
        var old = Seal([7]);
        var next = BackupCrypto.ChangePassword(Shared.Keys, Shared.Code, "كلمة جديدة تماماً", Fast);
        var fresh = Seal([8], keys: next);
        Assert.Equal([8], Open(fresh, "كلمة جديدة تماماً"));
        Assert.Equal([8], Open(fresh, Shared.Code));
        Assert.Null(BackupCrypto.Unlock(BackupCrypto.ReadHeader(new MemoryStream(fresh)).Header, Password));
        Assert.Equal([7], Open(old, Password));
        Assert.Throws<ValidationException>(() => BackupCrypto.ChangePassword(Shared.Keys, "خطأ خطأ خطأ", "كلمة جديدة تماماً", Fast));
    }

    [Theory]
    [InlineData("قصيرة")]
    [InlineData("            ")]
    [InlineData("0123-4567-89AB-CDEF-0123-4567-89AB-CDEF")] // بشكل رمز الاسترداد
    public void WeakPassword_IsRejected(string p) => Assert.Throws<ValidationException>(() => BackupCrypto.EnsurePassword(p));

    /// <summary>🔐 الملفّ لا يحوي ما يصنع به غيرُنا نسخةً تُفتح بكلمتنا، ولا الخادم يحوي ما يفتحها.</summary>
    [Fact]
    public void PublicKey_IsNotInTheFile_AndThePrivateKeyIsNotInTheKeySet()
    {
        Assert.DoesNotContain(Shared.Keys.PublicKey, Encoding.UTF8.GetString(Seal([1])));
        foreach (var w in Shared.Keys.Wraps)
            Assert.ThrowsAny<CryptographicException>(() => { using var r = RSA.Create(); r.ImportPkcs8PrivateKey(Convert.FromBase64String(w.Data), out _); });
    }

    /// <summary>الأرشيف يُكتب داخل المجرى مباشرةً — بلا نسخةٍ مكشوفة على القرص.</summary>
    [Fact]
    public void ZipInside_ReadsBack()
    {
        var ms = new MemoryStream();
        using (var zip = new ZipArchive(BackupCrypto.OpenWrite(ms, Shared.Keys, Info, out _, 1024), ZipArchiveMode.Create))
            for (var i = 0; i < 20; i++)
            {
                using var w = new StreamWriter(zip.CreateEntry($"files/{i}.txt").Open());
                w.Write($"ملف {i}");
            }
        using var back = new ZipArchive(new MemoryStream(Open(ms.ToArray(), Password)));
        Assert.Equal(20, back.Entries.Count);
        using var r = new StreamReader(back.GetEntry("files/7.txt")!.Open());
        Assert.Equal("ملف 7", r.ReadToEnd());
    }

    [Fact]
    public void Garbage_IsAnError_NotACrash()
    {
        foreach (var bytes in new[] { Array.Empty<byte>(), "DMSBACK1"u8.ToArray(), [.. "DMSBACK1"u8, 255, 255, 255, 127], [.. "PK"u8, .. new byte[50]] })
            Assert.Throws<SealedBackupException>(() => BackupCrypto.ReadHeader(new MemoryStream(bytes)));
        // تكرارٌ هائل في ملفٍّ من الخارج لا يشغّل المعالج دقائق
        var h = BackupCrypto.ReadHeader(new MemoryStream(Seal([1]))).Header;
        Assert.Null(BackupCrypto.Unlock(h with { Wraps = [.. h.Wraps.Select(w => w with { Iterations = int.MaxValue })] }, Password));
    }

    [Fact]
    public void RealIterationCount_Works()
    {
        var (keys, code) = BackupCrypto.CreateKeys(Password);
        Assert.All(keys.Wraps, w => Assert.Equal(600_000, w.Iterations));
        Assert.Equal([5], Open(Seal([5], keys: keys), code));
    }

    /// <summary>أكبر من 4 غيغابايت — يُشغَّل يدوياً (<c>DMS_BIG=1</c>): حدودُ Zip64 مع مجرىً لا يعود إلى الوراء.</summary>
    [Fact]
    public void OverFourGigabytes_WhenAsked()
    {
        if (Environment.GetEnvironmentVariable("DMS_BIG") != "1") return;
        var path = Path.Combine(Path.GetTempPath(), $"dms-big-{Guid.NewGuid():N}");
        try
        {
            var block = RandomNumberGenerator.GetBytes(1 << 20);
            const int blocks = 4300;
            using (var zip = new ZipArchive(BackupCrypto.OpenWrite(File.Create(path), Shared.Keys, Info, out _), ZipArchiveMode.Create))
            {
                using (var s = zip.CreateEntry("big.bin", CompressionLevel.NoCompression).Open())
                    for (var i = 0; i < blocks; i++) { block[0] = (byte)i; s.Write(block); }
                using var w = new StreamWriter(zip.CreateEntry("after.txt").Open());
                w.Write("بعده");
            }
            var key = BackupCrypto.Unlock(BackupCrypto.ReadHeader(path), Password)!;
            using (var i = File.OpenRead(path)) using (var o = File.Create(path + ".zip")) BackupCrypto.Decrypt(i, o, key);
            using var back = ZipFile.OpenRead(path + ".zip");
            Assert.Equal((long)blocks << 20, back.GetEntry("big.bin")!.Length);
            using (var s = back.GetEntry("big.bin")!.Open()) { var n = 0L; int r; while ((r = s.Read(block)) > 0) n += r; Assert.Equal((long)blocks << 20, n); }
            using var t = new StreamReader(back.GetEntry("after.txt")!.Open());
            Assert.Equal("بعده", t.ReadToEnd());
        }
        finally { File.Delete(path); File.Delete(path + ".zip"); }
    }
}
