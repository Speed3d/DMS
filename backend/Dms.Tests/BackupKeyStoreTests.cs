using Dms.Domain;
using Dms.Infrastructure.Backup;

namespace Dms.Tests;

/// <summary>حرّاس إعداد تشفير النسخ (ADR-072).</summary>
public sealed class BackupKeyStoreTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "dms-keys-" + Guid.NewGuid().ToString("N"));
    private string FilePath => Path.Combine(_dir, "backup-encryption.json");
    public void Dispose() { try { Directory.Delete(_dir, true); } catch { /* مؤقتة */ } }

    [Fact]
    public void NothingIsEncrypted_UntilTheCodeIsConfirmed()
    {
        var s = new BackupKeyStore(FilePath);
        Assert.Null(s.ActiveKeys);
        var code = s.Prepare("كلمة طويلة كافية");
        Assert.Null(s.ActiveKeys);
        foreach (var bad in new[] { "", "ABCD", "ABCD-EFGH", code[..9] })
            Assert.Throws<ValidationException>(() => s.Confirm(bad));
        s.Confirm(" " + code[^9..].ToLowerInvariant());
        Assert.NotNull(new BackupKeyStore(FilePath).ActiveKeys); // بعد إعادة التشغيل
        Assert.Throws<ConflictException>(() => s.Confirm(code[^9..]));
    }

    /// <summary>إعدادٌ جديد لم يُؤكَّد لا يمسّ العامل — وإلا شُفِّرت النسخ برمزٍ لم يحفظه أحد.</summary>
    [Fact]
    public void PreparingAgain_KeepsTheActiveKeys_UntilConfirmed()
    {
        var s = new BackupKeyStore(FilePath);
        var first = s.Prepare("كلمة طويلة كافية");
        s.Confirm(first[^9..]);
        var id = s.ActiveKeys!.KeyId;
        var second = s.Prepare("كلمة أخرى طويلة");
        Assert.Equal(id, s.ActiveKeys!.KeyId);
        s.Confirm(second[^9..]);
        Assert.NotEqual(id, s.ActiveKeys!.KeyId);
        s.Disable();
        Assert.Null(s.ActiveKeys);
    }

    /// <summary>🔴 ملفٌّ تالف: خطأٌ صريح لا «متوقّف» — وإلا كُتبت النسخ مكشوفةً بصمت. والإعداد من جديد يُصلحه.</summary>
    [Fact]
    public void BrokenFile_FailsClosed_AndSetupRepairsIt()
    {
        Directory.CreateDirectory(_dir);
        File.WriteAllText(FilePath, "{");
        var s = new BackupKeyStore(FilePath);
        Assert.Throws<ConflictException>(() => s.ActiveKeys);
        s.Confirm(s.Prepare("كلمة طويلة كافية")[^9..]);
        Assert.NotNull(s.ActiveKeys);
    }

    [Theory]
    [InlineData("FAT32", 5L << 30, 100L << 30)]
    [InlineData("NTFS", 5L << 30, 4L << 30)]
    public void Drive_IsRefused_BeforeStarting(string format, long need, long free)
        => Assert.Throws<ValidationException>(() => BackupDrives.EnsureRoom(new("E:\\", "", format, true, free, free, 0, null, null), need));

    [Fact]
    public void Drive_WithRoom_IsAccepted()
        => BackupDrives.EnsureRoom(new("E:\\", "", "FAT32", true, 10L << 30, 10L << 30, 0, null, null), 1L << 30);

    /// <summary>🔴 نسختان في الثانية نفسها: كانت الثانية تُكتب فوق الأولى — وهي النسخة التي تُستعاد.</summary>
    [Fact]
    public void Stamp_NeverReusesAnExistingName()
    {
        Directory.CreateDirectory(_dir);
        var now = new DateTime(2026, 12, 22, 12, 0, 59);
        Assert.Equal("20261222-120059", BackupService.FreeStamp(_dir, now));
        File.WriteAllText(Path.Combine(_dir, "backup-20261222-120059.dmsb"), "");
        File.WriteAllText(Path.Combine(_dir, "uploaded-20261222-120100.zip"), "");
        Assert.Equal("20261222-120101", BackupService.FreeStamp(_dir, now));
        Assert.Equal("20261222-120059", BackupService.FreeStamp(Path.Combine(_dir, "none"), now));
    }

    [Theory]
    [InlineData("backup-20261222-120000.dmsb", true)]
    [InlineData("uploaded-20261222-120000.zip", true)]
    [InlineData("unsealed-1.tmp", false)]
    [InlineData("backup-20261222-120000.dmsb.partial", false)]
    public void FileNames(string name, bool ok) => Assert.Equal(ok, BackupFiles.IsBackupFileName(name));
}
