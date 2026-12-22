using System.Text.RegularExpressions;
using Dms.Domain;
using Dms.Infrastructure.Services;

namespace Dms.Tests;

/// <summary>حرّاس مدّة قفل الشاشة عند الخمول (ADR-069).</summary>
public sealed class IdleLockTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "dms-idle-" + Guid.NewGuid().ToString("N"));
    private string FilePath => Path.Combine(_dir, "system-control.json");

    public void Dispose()
    {
        try { Directory.Delete(_dir, recursive: true); } catch { /* ملفّات مؤقتة */ }
    }

    [Theory]
    [InlineData(null, 15)] // ملفٌّ من إصدارٍ أقدم
    [InlineData(7, 15)]    // مكتوبٌ باليد
    [InlineData(-1, 15)]
    [InlineData(0, 0)]     // إيقافٌ صريح يبقى إيقافاً
    [InlineData(60, 60)]
    public void Resolve_UnknownFallsBackToDefault_NotToOff(int? stored, int expected)
        => Assert.Equal(expected, IdleLock.Resolve(stored));

    [Fact]
    public void Set_SurvivesRestart_AndKeepsTheRest()
    {
        var s = new SystemControl(FilePath);
        Assert.Equal(15, s.IdleLockMinutes);
        s.SetLockdown(true, "تحديث", 1, "المالك");
        s.SetIdleLock(5);

        var reborn = new SystemControl(FilePath);
        Assert.Equal(5, reborn.IdleLockMinutes);
        Assert.True(reborn.Lockdown.Active);

        reborn.SetLockdown(false, null, 1, null); // وحفظُ غيرها لا يمحوها
        Assert.Equal(5, new SystemControl(FilePath).IdleLockMinutes);
    }

    [Fact]
    public void OldFileWithoutTheField_StillLoads()
    {
        Directory.CreateDirectory(_dir);
        File.WriteAllText(FilePath, """{"lockdown":{"active":false},"announcement":{"visible":true,"text":"مرحباً","kind":"Info"}}""");
        var s = new SystemControl(FilePath);
        Assert.False(s.Lockdown.Active);
        Assert.Equal("مرحباً", s.Announcement.Text);
        Assert.Equal(15, s.IdleLockMinutes);
    }

    [Fact]
    public void Set_RejectsAnythingOutsideOptions()
    {
        var s = new SystemControl(FilePath);
        Assert.Throws<ValidationException>(() => s.SetIdleLock(7));
        Assert.Throws<ValidationException>(() => s.SetIdleLock(-5));
        Assert.Equal(15, s.IdleLockMinutes);
    }

    [Fact]
    public void Options_MatchTheClient()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "VERSION"))) dir = dir.Parent;
        var dart = File.ReadAllText(Path.Combine(dir!.FullName, "app", "lib", "core", "idle_lock.dart"));
        var list = Regex.Match(dart, @"kIdleLockOptions = \[([\d, ]+)\]").Groups[1].Value;
        Assert.Equal(IdleLock.Options, list.Split(',').Select(x => int.Parse(x.Trim())));
        Assert.Contains($"kIdleLockDefault = {IdleLock.DefaultMinutes};", dart);
    }
}
