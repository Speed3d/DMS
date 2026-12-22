using System.IO.Compression;
using System.Text;
using Dms.Domain;
using Dms.Infrastructure.Auth;

namespace Dms.Tests;

/// <summary>حرّاس دفعة الأمان (ADR-065). وسلوكُ الخادم الحيّ في <c>security-e2e</c>.</summary>
public class SecurityHardeningTests
{
    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset T = new(2026, 12, 22, 9, 0, 0, TimeSpan.Zero);
        public override DateTimeOffset GetUtcNow() => T;
    }

    // ───────────── القفل ─────────────
    [Fact]
    public void LockMessage_ShowsBaghdadTime()
        => Assert.Contains("12:15", LoginLockout.Message(new DateTime(2026, 12, 22, 9, 15, 0, DateTimeKind.Utc)));

    [Fact]
    public void Address_BlocksAfterLimit_AndOpensAfterWindow()
    {
        var c = new Clock(); var g = new LoginGuard(3, c);
        for (var i = 0; i < 3; i++) { Assert.True(g.TryReserve("1.1.1.1")); g.Release("1.1.1.1", failed: true); }
        Assert.False(g.TryReserve("1.1.1.1"));
        Assert.True(g.TryReserve("2.2.2.2"));                    // عنوانٌ آخر لا يتأثّر
        c.T += LoginGuard.Window;
        Assert.True(g.TryReserve("1.1.1.1"));
    }

    [Fact]
    public void SuccessfulLogins_NeverBlockTheOffice()
    {
        var g = new LoginGuard(3, new Clock());
        for (var i = 0; i < 100; i++) { Assert.True(g.TryReserve("office")); g.Release("office", failed: false); }
    }

    // 🔴 الحجز قبل الفحص: ما هو **قيد الفحص** يُحسب، وإلا مرّت مئةُ محاولةٍ متزامنة.
    [Fact]
    public void InFlightAttempts_CountTowardsTheLimit()
    {
        var g = new LoginGuard(3, new Clock());
        Assert.True(g.TryReserve("a")); Assert.True(g.TryReserve("a")); Assert.True(g.TryReserve("a"));
        Assert.False(g.TryReserve("a"));
    }

    [Fact]
    public void UnknownName_LocksExactlyLikeARealAccount()
    {
        var c = new Clock(); var g = new LoginGuard(time: c);
        for (var i = 0; i < LoginLockout.MaxFailed - 1; i++) g.UnknownFailed("ghost");
        Assert.Null(g.UnknownLockedUntil("ghost"));
        g.UnknownFailed(" GHOST ");                              // الحالة والمسافات كمقارنة القاعدة
        Assert.Equal(c.T.UtcDateTime + LoginLockout.Duration, g.UnknownLockedUntil("ghost"));
        c.T += LoginLockout.Duration;
        Assert.Null(g.UnknownLockedUntil("ghost"));
    }

    // ───────────── طول الكلمة ─────────────
    [Fact]
    public void PasswordLength_72BytesIsTheEdge()
    {
        PasswordChangeGate.EnsureLength(new string('a', 72));
        PasswordChangeGate.EnsureLength(new string('ع', 36));
        Assert.Throws<ValidationException>(() => PasswordChangeGate.EnsureLength(new string('a', 73)));
        Assert.Throws<ValidationException>(() => PasswordChangeGate.EnsureLength(new string('ع', 37)));
    }

    // ───────────── إعادة التعيين ─────────────
    private static UserCompany Link(int c, AppModule m = AppModule.All, bool payroll = false, bool tasks = false)
        => new() { CompanyId = c, Modules = m, CanManagePayroll = payroll, CanManageTasks = tasks };

    [Fact]
    public void Manager_ResetsWhoHasNoMoreThanHim()
        => Assert.Null(PasswordResetRules.Blocker(UserRole.Manager, [Link(1)], [Link(1, AppModule.Outgoing)]));

    [Fact]
    public void Manager_CannotResetPayrollUser()
    {
        Assert.Equal(PasswordResetRules.MoreAccess, PasswordResetRules.Blocker(
            UserRole.Manager, [Link(1)], [Link(1, AppModule.All | AppModule.Payroll)]));
        Assert.Equal(PasswordResetRules.MoreAccess, PasswordResetRules.Blocker(
            UserRole.Manager, [Link(1, AppModule.All | AppModule.Payroll)],
            [Link(1, AppModule.All | AppModule.Payroll, payroll: true)]));
    }

    [Theory]
    [InlineData(UserRole.Manager)]
    [InlineData(UserRole.President)]
    public void NoOne_ResetsUserOfACompanyHeDoesNotHave(UserRole role)
        => Assert.Equal(PasswordResetRules.OtherCompany,
            PasswordResetRules.Blocker(role, [Link(1)], [Link(1), Link(2)]));

    [Fact]
    public void President_ResetsAnyoneInHisCompanies()
        => Assert.Null(PasswordResetRules.Blocker(UserRole.President, [Link(1), Link(2)],
            [Link(1, AppModule.AllWithHr, true, true), Link(2)]));

    [Fact]
    public void SuperAdmin_ResetsEveryone()
        => Assert.Null(PasswordResetRules.Blocker(UserRole.SuperAdmin, [], [Link(9, AppModule.AllWithHr, true, true)]));

    // ───────────── محتوى الملفات ─────────────
    private static byte[] Zip(params string[] names)
    {
        using var ms = new MemoryStream();
        using (var z = new ZipArchive(ms, ZipArchiveMode.Create, true)) foreach (var n in names) z.CreateEntry(n);
        return ms.ToArray();
    }
    private static readonly byte[] Png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0];
    private static readonly byte[] Jpg = [0xFF, 0xD8, 0xFF, 0xE0, 0, 0];
    private static readonly byte[] Exe = Encoding.ASCII.GetBytes("MZ this program cannot be run");

    [Fact]
    public void RealFiles_Pass()
    {
        FileContentRules.EnsureAttachment("a.pdf", Encoding.ASCII.GetBytes("%PDF-1.7 ..."));
        FileContentRules.EnsureAttachment("scan.PDF", [.. new byte[200], .. Encoding.ASCII.GetBytes("%PDF-1.4")]);
        FileContentRules.EnsureAttachment("a.png", Png);
        FileContentRules.EnsureAttachment("whatsapp.jpg", Png);
        FileContentRules.EnsureAttachment("a.docx", Zip("[Content_Types].xml", "word/document.xml"));
        FileContentRules.EnsureAttachment("a.xlsx", Zip("[Content_Types].xml", "xl/workbook.xml"));
        FileContentRules.EnsureAttachment("a.zip", Zip("x.txt"));
        FileContentRules.EnsureAttachment("plan.dwg", Encoding.ASCII.GetBytes("AC1032....."));
        FileContentRules.EnsureAttachment("protected.xlsx",
            [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, .. Encoding.Unicode.GetBytes("EncryptedPackage")]);
    }

    [Theory]
    [InlineData("a.pdf")] [InlineData("a.jpg")] [InlineData("a.png")] [InlineData("a.docx")]
    [InlineData("a.xlsx")] [InlineData("a.zip")] [InlineData("a.dwg")]
    public void RenamedExecutable_IsRejected(string name)
        => Assert.Throws<ValidationException>(() => FileContentRules.EnsureAttachment(name, Exe));

    [Fact]
    public void WrongOfficeKind_Macro_AndBrokenZip_AreRejected()
    {
        Assert.Throws<ValidationException>(() => FileContentRules.EnsureAttachment("a.docx", Zip("[Content_Types].xml", "xl/workbook.xml")));
        var macro = Assert.Throws<ValidationException>(() => FileContentRules.EnsureAttachment("a.xlsx",
            Zip("[Content_Types].xml", "xl/workbook.xml", "xl/vbaProject.bin")));
        Assert.Contains("ماكرو", macro.Message);
        Assert.Throws<ValidationException>(() => FileContentRules.EnsureAttachment("a.docx", [0x50, 0x4B, 0x03, 0x04, 1, 2, 3]));
        Assert.Throws<ValidationException>(() => FileContentRules.EnsureAttachment("old.docx", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0]));
    }

    [Fact]
    public void Photo_MustBePngOrJpegReally()
    {
        Assert.Equal(".png", EmployeePhotoRules.Validate("me.png", Png));
        Assert.Equal(".jpg", EmployeePhotoRules.Validate("me.jpg", Jpg));
        Assert.Throws<ValidationException>(() => EmployeePhotoRules.Validate("me.png", Exe));
    }
}
