using System.Net;
using Dms.Domain;
using Dms.Infrastructure.Services;

namespace Dms.Tests;

/// <summary>حرّاس القائمة البيضاء (ADR-071).</summary>
public sealed class NetworkAccessTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "dms-net-" + Guid.NewGuid().ToString("N"));
    public void Dispose() { try { Directory.Delete(_dir, true); } catch { /* مؤقتة */ } }

    private static NetworkRules Rules(NetworkMode mode, string[] entries, params string[] users)
        => new(mode, entries.Select(e => new NetworkEntry(e, null)).ToList(), users.ToList());

    [Theory]
    [InlineData("5.6.7.8", "5.6.7.8", true)]
    [InlineData("5.6.7.8", "5.6.7.9", false)]
    [InlineData("5.6.7.8", "::ffff:5.6.7.8", true)]
    [InlineData("5.6.7.10 - 5.6.7.20", "5.6.7.10", true)]
    [InlineData("5.6.7.10-5.6.7.20", "5.6.7.20", true)]
    [InlineData("5.6.7.10 - 5.6.7.20", "5.6.7.21", false)]
    [InlineData("5.6.0.250 - 5.6.1.5", "5.6.1.0", true)]
    [InlineData("5.6.7.0/24", "5.6.7.255", true)]
    [InlineData("5.6.7.0/24", "5.6.8.0", false)]
    [InlineData("5.6.7.77/30", "5.6.7.79", true)]
    [InlineData("5.6.7.77/30", "5.6.7.80", false)]
    [InlineData("5.6.7.8/32", "5.6.7.8", true)]
    [InlineData("2a02:abc:1:2::/64", "2a02:abc:1:2:9:9:9:9", true)]
    [InlineData("2a02:abc:1:2::/64", "2a02:abc:1:3::1", false)]
    [InlineData("5.6.7.0/24", "2a02::1", false)]
    public void Matches(string entry, string ip, bool expected)
        => Assert.Equal(expected, NetworkAccess.IsListed(Rules(NetworkMode.Enforce, [entry]), IPAddress.Parse(ip)));

    [Theory]
    [InlineData(" 5.6.7.8 ", "5.6.7.8")]
    [InlineData("5.6.7.77/24", "5.6.7.0/24")]
    [InlineData("5.6.7.1-5.6.7.9", "5.6.7.1 - 5.6.7.9")]
    [InlineData("::ffff:5.6.7.8", "5.6.7.8")]
    public void Normalizes(string raw, string clean) => Assert.Equal(clean, NetworkAccess.NormalizeEntry(raw));

    [Theory]
    [InlineData("")]
    [InlineData("5")]              // `IPAddress.TryParse` تقبلها 0.0.0.5
    [InlineData("5.6.7")]
    [InlineData("5.6.7.256")]
    [InlineData("office.example.com")]
    [InlineData("5.6.7.0/33")]
    [InlineData("5.6.7.0/-1")]
    [InlineData("5.6.7.0/x")]
    [InlineData("0.0.0.0/0")]
    [InlineData("0.0.0.0 - 255.255.255.255")]
    [InlineData("::/0")]
    [InlineData("5.6.7.9 - 5.6.7.1")]
    [InlineData("5.6.7.1 - 2a02::1")]
    [InlineData("1.1.1.1 - 2.2.2.2 - 3.3.3.3")]
    public void RejectsNonsense(string raw) => Assert.Throws<ValidationException>(() => NetworkAccess.NormalizeEntry(raw));

    [Fact]
    public void Decide_ByModeAddressAndUser()
    {
        var outside = IPAddress.Parse("9.9.9.9");
        string[] office = ["5.6.7.8"];
        Assert.Equal(NetworkVerdict.Allowed, NetworkAccess.Decide(Rules(NetworkMode.Off, []), outside, "ali"));
        Assert.Equal(NetworkVerdict.WouldBlock, NetworkAccess.Decide(Rules(NetworkMode.Watch, office), outside, "ali"));
        Assert.Equal(NetworkVerdict.Blocked, NetworkAccess.Decide(Rules(NetworkMode.Enforce, office), outside, "ali"));
        Assert.Equal(NetworkVerdict.Allowed, NetworkAccess.Decide(Rules(NetworkMode.Enforce, office, "Ali"), outside, "ali "));
        Assert.Equal(NetworkVerdict.Allowed, NetworkAccess.Decide(Rules(NetworkMode.Enforce, office), IPAddress.Loopback, "ali"));
        Assert.Equal(NetworkVerdict.Blocked, NetworkAccess.Decide(Rules(NetworkMode.Enforce, office), null, "ali"));
        Assert.Equal(NetworkVerdict.Blocked, NetworkAccess.Decide(Rules(NetworkMode.Enforce, office, ""), outside, ""));
    }

    /// <summary>🔴 حارس قفل النفس.</summary>
    [Fact]
    public void Validate_RefusesToLockOutTheSaver()
    {
        var me = IPAddress.Parse("5.6.7.8");
        Assert.Throws<ValidationException>(() => NetworkAccess.Validate(Rules(NetworkMode.Enforce, ["1.2.3.4"]), me, "admin"));
        Assert.Throws<ValidationException>(() => NetworkAccess.Validate(Rules(NetworkMode.Enforce, []), null, "admin"));
        NetworkAccess.Validate(Rules(NetworkMode.Enforce, ["5.6.7.0/24"]), me, "admin");
        NetworkAccess.Validate(Rules(NetworkMode.Enforce, ["1.2.3.4"], "admin"), me, "admin");
        NetworkAccess.Validate(Rules(NetworkMode.Watch, ["1.2.3.4"]), me, "admin"); // المراقبة لا تُقفل أحداً
        Assert.Single(NetworkAccess.Validate(Rules(NetworkMode.Off, ["5.6.7.8", " 5.6.7.8"]), me, "x").Entries);
    }

    /// <summary>سطرٌ كُتب باليد خطأً في الملفّ: يُتجاهل، ولا يفتح شيئاً ولا يُسقط الطلب.</summary>
    [Fact]
    public void BrokenStoredEntry_IsIgnored()
    {
        var rules = Rules(NetworkMode.Enforce, ["هراء", "0.0.0.0/0", "5.6.7.8"]);
        Assert.False(NetworkAccess.IsListed(rules, IPAddress.Parse("9.9.9.9")));
        Assert.True(NetworkAccess.IsListed(rules, IPAddress.Parse("5.6.7.8")));
    }

    [Fact]
    public void Suggest_UsesTheWholeV6Subnet()
    {
        Assert.Equal("5.6.7.8", NetworkAccess.Suggest(IPAddress.Parse("5.6.7.8")));
        Assert.Equal("2a02:abc:1:2::/64", NetworkAccess.Suggest(IPAddress.Parse("2a02:abc:1:2:9:9:9:9")));
        Assert.Null(NetworkAccess.Suggest(IPAddress.IPv6Loopback));
    }

    /// <summary>🔴 طلبٌ عبر النفق بلا <c>X-Forwarded-For</c> يبدو «السيرفر» — ولا يجوز أن يُعامَل كذلك.</summary>
    [Fact]
    public void TunnelTraffic_IsNeverTheServerItself()
    {
        static string? Of(string remote, bool cf = false, string? header = null)
            => NetworkAccess.ResolveClient(IPAddress.Parse(remote), cf, header)?.ToString();
        Assert.Equal("127.0.0.1", Of("127.0.0.1"));
        Assert.Equal("9.9.9.9", Of("127.0.0.1", true, "9.9.9.9"));
        Assert.Null(Of("127.0.0.1", true));
        Assert.Null(Of("::1", true, "127.0.0.1"));
        // والعنوان الواصل فعلاً يغلب ترويسةً يكتبها الطالب بيده.
        Assert.Equal("9.9.9.9", Of("::ffff:9.9.9.9", true, "5.6.7.8"));
        Assert.Null(NetworkAccess.ResolveClient(null, false, null));
    }

    [Fact]
    public void Rules_SurviveRestart_AndAnExternalChange()
    {
        var file = Path.Combine(_dir, "system-control.json");
        new SystemControl(file).SetNetwork(new(NetworkMode.Enforce, [new("5.6.7.8", "المكتب")], ["ali"]));
        var reborn = new SystemControl(file);
        Assert.Equal((NetworkMode.Enforce, "المكتب", "ali"),
            (reborn.Network.Mode, reborn.Network.Entries[0].Note, reborn.Network.RemoteUsers[0]));

        var console = new SystemControl(file); // أمر الطوارئ: عمليةٌ أخرى تكتب الملفّ
        console.SetNetwork(console.Network with { Mode = NetworkMode.Off });
        reborn.ReloadIfChangedExternally();
        Assert.Equal(NetworkMode.Off, reborn.Network.Mode);
        Assert.Single(reborn.Network.Entries); // السطور باقية ليُعاد التفعيل

        File.WriteAllText(file, """{"lockdown":{"active":false},"network":{"mode":"Enforce"}}"""); // كُتب باليد ناقصاً
        Assert.Empty(new SystemControl(file).Network.Entries);
    }
}
