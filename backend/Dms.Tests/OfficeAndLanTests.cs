using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Dms.Domain;
using Dms.Infrastructure.Lan;
using Dms.Infrastructure.Services;
using Microsoft.Extensions.Logging.Abstractions;

namespace Dms.Tests;

/// <summary>عنوان المكتب المتغيّر والدخول المباشر من شبكته (ADR-073).</summary>
public class OfficeAndLanTests : IDisposable
{
    private readonly string _dir = Directory.CreateTempSubdirectory("dms-lan-").FullName;
    public void Dispose() => Directory.Delete(_dir, true);

    private static IPAddress Ip(string s) => IPAddress.Parse(s);

    [Fact]
    public void Office_ReplacesTheOldAddress_AndSurvivesAFailedCheck()
    {
        Assert.Equal(["5.6.7.8"], NetworkAccess.NextOffice([], Ip("5.6.7.8"), null));
        Assert.Null(NetworkAccess.NextOffice(["5.6.7.8"], Ip("5.6.7.8"), null));
        // 🔴 القديم صار لزبونٍ آخر — يُستبدل ولا يُضاف إليه.
        Assert.Equal(["9.9.9.9"], NetworkAccess.NextOffice(["5.6.7.8"], Ip("9.9.9.9"), null));
        // 🔴 انقطاعٌ لا يمحو ما نعرفه.
        Assert.Null(NetworkAccess.NextOffice(["5.6.7.8"], null, null));
        // عنوانٌ داخليّ ليس جواباً.
        Assert.Null(NetworkAccess.NextOffice(["5.6.7.8"], Ip("192.168.1.5"), null));

        Assert.Equal(["5.6.7.8", "2a02:abc:1:2::/64"], NetworkAccess.NextOffice(["5.6.7.8"], Ip("5.6.7.8"), Ip("2a02:abc:1:2::9")));
        Assert.Null(NetworkAccess.NextOffice(["5.6.7.8", "2a02:abc:1:2::/64"], Ip("5.6.7.8"), null)); // غاب v6 لحظةً
        Assert.Equal(["9.9.9.9"], NetworkAccess.NextOffice(["5.6.7.8", "2a02:abc:1:2::/64"], Ip("9.9.9.9"), null)); // انتقل الخطّ
    }

    [Fact]
    public void Office_IsAllowed_WithItsInternalNetwork_OnlyWhenOn()
    {
        var on = new NetworkRules(NetworkMode.Enforce, [], [], new OfficeAddress(["5.6.7.8", "2a02:abc:1:2::/64"], null));
        foreach (var ok in new[] { "5.6.7.8", "2a02:abc:1:2::77", "192.168.1.20", "10.0.0.4", "172.20.1.1", "::ffff:192.168.1.20", "fd00::5" })
            Assert.True(NetworkAccess.IsListed(on, Ip(ok)), ok);
        foreach (var no in new[] { "5.6.7.9", "2a02:abc:1:3::1", "172.32.0.1", "11.0.0.1", "192.169.1.1" })
            Assert.False(NetworkAccess.IsListed(on, Ip(no)), no);
        Assert.False(NetworkAccess.IsListed(on, null));
        // والمطفأة لا تفتح الشبكة الداخلية: مَن أراد حاسباتٍ بعينها كتبها.
        Assert.False(NetworkAccess.IsListed(on with { Office = null }, Ip("192.168.1.20")));
        // وحارس قفل النفس يعرف المكتب.
        Assert.NotNull(NetworkAccess.Validate(on, Ip("5.6.7.8"), "x").Office);
        Assert.Throws<ValidationException>(() => NetworkAccess.Validate(on, Ip("7.7.7.7"), "x"));
    }

    [Fact]
    public void Office_SurvivesRestart_AndIsNotWrittenAfterItWasTurnedOff()
    {
        var file = Path.Combine(_dir, "state.json");
        var a = new SystemControl(file);
        Assert.False(a.SetOfficeAddress(["1.1.1.1"]));
        a.SetNetwork(new(NetworkMode.Watch, [], [], new OfficeAddress(["5.6.7.8"], null)));
        Assert.True(a.SetOfficeAddress(["9.9.9.9"]));
        Assert.Equal(["9.9.9.9"], new SystemControl(file).Network.Office!.Current);
        a.SetNetwork(a.Network with { Office = null });
        Assert.False(a.SetOfficeAddress(["1.1.1.1"])); // فحصٌ بدأ قبل الإيقاف
        Assert.Null(a.Network.Office);
    }

    [Theory]
    [InlineData("fl=1\nh=x\nip=5.6.7.8\nts=1\n", "5.6.7.8")]
    [InlineData("ip=2a02:abc::9\r\nts=1", "2a02:abc::9")]
    [InlineData("<html>login</html>", null)]
    [InlineData("ip=", null)]
    public void Trace_IsParsed_AndAnyOtherPageIsNotAnAddress(string body, string? expected)
        => Assert.Equal(expected, OfficeAddressProbe.ParseTrace(body)?.ToString());

    // ───────────────────────── الشهادة ─────────────────────────

    private LanCertificate Cert(FakeAcme acme) => new(
        new LanOptions { Enabled = true, WebRoot = Path.Combine(_dir, "web"), CertDir = Path.Combine(_dir, "cert"), AcmeDirectory = acme.Url + "dir" },
        "dms.example.test", NullLogger<LanCertificate>.Instance) { PollEvery = TimeSpan.FromMilliseconds(5) };

    [Fact]
    public async Task Certificate_IsIssued_Stored_AndReusedAfterRestart()
    {
        using var acme = new FakeAcme(Path.Combine(_dir, "web"));
        var c = Cert(acme);
        Assert.False(c.Load());
        Assert.True(c.NeedsRenewal(DateTime.UtcNow));
        await c.IssueAsync(default);
        Assert.Null(c.LastError);
        Assert.Empty(acme.Problems);
        Assert.Equal("CN=dms.example.test", c.Context!.TargetCertificate.Subject);
        Assert.True(c.Context.TargetCertificate.HasPrivateKey);
        Assert.Contains("dms.example.test", c.Context.TargetCertificate.Extensions.OfType<X509SubjectAlternativeNameExtension>().Single().EnumerateDnsNames());
        Assert.Single(c.Context.IntermediateCertificates); // بلا الوسيطة يرفضها الهاتف
        Assert.False(c.NeedsRenewal(DateTime.UtcNow));
        Assert.True(c.NeedsRenewal(DateTime.UtcNow.AddDays(61))); // 90 يوماً، والتجديد قبلها بشهر
        Assert.Empty(Directory.GetFiles(Path.Combine(_dir, "web", ".well-known", "acme-challenge"))); // الإثبات يُمحى

        var reborn = Cert(acme);
        Assert.True(reborn.Load());
        Assert.Equal(c.ExpiresAt, reborn.ExpiresAt);

        await reborn.IssueAsync(default); // التجديد بالحساب نفسه
        Assert.Null(reborn.LastError);
        Assert.Equal(1, acme.Accounts);
    }

    [Fact]
    public async Task FailedProof_KeepsTheOldCertificate_AndSaysWhy()
    {
        using var acme = new FakeAcme(Path.Combine(_dir, "web"));
        var c = Cert(acme);
        await c.IssueAsync(default);
        var before = c.ExpiresAt;
        acme.Reject = true;
        await c.IssueAsync(default);
        Assert.Contains("unauthorized page", c.LastError);
        Assert.Equal(before, c.ExpiresAt);
        Assert.NotNull(c.Context);
        Assert.True(Cert(acme).Load());
    }

    [Fact]
    public async Task UnreachableAuthority_IsAnErrorNotACrash()
    {
        var acme = new FakeAcme(_dir);
        var c = Cert(acme);
        acme.Dispose();
        await c.IssueAsync(default);
        Assert.NotNull(c.LastError);
        Assert.Null(c.Context);
    }

    /// <summary>خادم ACME صارم: يتحقّق من التوقيع والرقم الواحد والعنوان والإثبات كما تفرض RFC 8555 — ولا يتساهل كمحاكٍ يقبل كلَّ شيء.</summary>
    private sealed class FakeAcme : IDisposable
    {
        private readonly HttpListener _l = new();
        private readonly string _web;
        private readonly HashSet<string> _nonces = [];
        private readonly Dictionary<string, (ECDsa Key, string Thumb)> _accounts = [];
        private readonly ECDsa _caKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        private readonly X509Certificate2 _root, _mid;
        private readonly ECDsa _midKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        private string _authz = "pending", _order = "pending", _pem = "", _token = "";
        private bool _staleOnce = true;
        public string Url { get; }
        public bool Reject;
        public int Accounts => _accounts.Count;
        public ConcurrentBag<string> Problems { get; } = [];

        public FakeAcme(string web)
        {
            _web = web;
            var t = new TcpListener(IPAddress.Loopback, 0); t.Start(); var port = ((IPEndPoint)t.LocalEndpoint).Port; t.Stop();
            Url = $"http://localhost:{port}/";
            CertificateRequest Ca(string n, ECDsa k) { var r = new CertificateRequest(n, k, HashAlgorithmName.SHA256); r.CertificateExtensions.Add(new X509BasicConstraintsExtension(true, false, 0, true)); return r; }
            _root = Ca("CN=Test Root", _caKey).CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-2), DateTimeOffset.UtcNow.AddYears(5));
            _mid = Ca("CN=Test Mid", _midKey).Create(_root.SubjectName, X509SignatureGenerator.CreateForECDsa(_caKey), DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(4), [1, 2]);
            _l.Prefixes.Add(Url); _l.Start();
            _ = Task.Run(async () => { while (_l.IsListening) { try { Handle(await _l.GetContextAsync()); } catch (Exception e) when (e is HttpListenerException or ObjectDisposedException) { return; } } });
        }

        private static byte[] D(string s) => Convert.FromBase64String(s.Replace('-', '+').Replace('_', '/').PadRight((s.Length + 3) / 4 * 4, '='));

        private void Handle(HttpListenerContext c)
        {
            var path = c.Request.Url!.AbsolutePath;
            void Send(int code, string body, string type = "application/json", string? location = null)
            {
                var n = Guid.NewGuid().ToString("N"); _nonces.Add(n);
                c.Response.StatusCode = code; c.Response.Headers["Replay-Nonce"] = n; c.Response.ContentType = type;
                if (location is not null) c.Response.Headers["Location"] = location;
                if (c.Request.HttpMethod != "HEAD") c.Response.OutputStream.Write(Encoding.UTF8.GetBytes(body));
                c.Response.Close();
            }
            void Bad(string why, string type = "malformed") { if (type != "badNonce") Problems.Add(why); Send(400, JsonSerializer.Serialize(new { type = "urn:ietf:params:acme:error:" + type, detail = why }), "application/problem+json"); }

            if (path == "/dir") { Send(200, JsonSerializer.Serialize(new { newNonce = Url + "nonce", newAccount = Url + "acct", newOrder = Url + "order" })); return; }
            if (path == "/nonce") { Send(200, ""); return; }
            if (c.Request.HttpMethod != "POST" || c.Request.ContentType != "application/jose+json") { Bad("content-type"); return; }

            var jws = JsonDocument.Parse(new StreamReader(c.Request.InputStream).ReadToEnd()).RootElement;
            string p = jws.GetProperty("protected").GetString()!, pay = jws.GetProperty("payload").GetString()!;
            var h = JsonDocument.Parse(D(p)).RootElement;
            if (!_nonces.Remove(h.GetProperty("nonce").GetString()!)) { Bad("nonce"); return; }
            if (path == "/order" && _staleOnce) { _staleOnce = false; Bad("old nonce", "badNonce"); return; }
            if (h.GetProperty("url").GetString() != c.Request.Url.ToString() || h.GetProperty("alg").GetString() != "ES256") { Bad("url/alg"); return; }

            ECDsa key; string thumb, kid;
            if (path == "/acct")
            {
                var j = h.GetProperty("jwk"); string x = j.GetProperty("x").GetString()!, y = j.GetProperty("y").GetString()!;
                key = ECDsa.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = D(x), Y = D(y) } });
                thumb = AcmeClient.B64(SHA256.HashData(Encoding.UTF8.GetBytes($"{{\"crv\":\"P-256\",\"kty\":\"EC\",\"x\":\"{x}\",\"y\":\"{y}\"}}")));
                kid = Url + "acct/" + thumb;
            }
            else
            {
                if (h.TryGetProperty("jwk", out _) || !_accounts.TryGetValue(kid = h.GetProperty("kid").GetString()!, out var a)) { Bad("kid"); return; }
                (key, thumb) = a;
            }
            if (!key.VerifyData(Encoding.ASCII.GetBytes($"{p}.{pay}"), D(jws.GetProperty("signature").GetString()!), HashAlgorithmName.SHA256)) { Bad("signature"); return; }
            var body = pay.Length == 0 ? default : JsonDocument.Parse(D(pay)).RootElement;

            string Order() => JsonSerializer.Serialize(new { status = _order, authorizations = new[] { Url + "authz" }, finalize = Url + "fin", certificate = _order == "valid" ? Url + "cert" : null });
            switch (path)
            {
                case "/acct":
                    if (!body.GetProperty("termsOfServiceAgreed").GetBoolean()) { Bad("tos"); return; }
                    _accounts[kid] = (key, thumb); Send(201, """{"status":"valid"}""", location: kid); break;
                case "/order":
                    if (body.GetProperty("identifiers")[0].GetProperty("value").GetString() != "dms.example.test") { Bad("id"); return; }
                    _order = _authz = "pending"; _token = "Tok-en_" + Guid.NewGuid().ToString("N"); Send(201, Order(), location: Url + "order/1"); break;
                case "/order/1":
                    if (pay.Length != 0) { Bad("post-as-get"); return; }
                    var now = Order(); if (_order == "processing") _order = "valid"; Send(200, now); break;
                case "/authz":
                    if (pay.Length != 0) { Bad("post-as-get"); return; }
                    object ch = _authz == "invalid" ? new { type = "http-01", url = Url + "chal", token = _token, error = new { detail = "unauthorized page" } } : new { type = "http-01", url = Url + "chal", token = _token };
                    Send(200, JsonSerializer.Serialize(new { status = _authz, challenges = new[] { new { type = "dns-01", url = Url + "no", token = "x" }, ch } })); break;
                case "/chal":
                    if (Encoding.UTF8.GetString(D(pay)) != "{}") { Bad("challenge body"); return; }
                    var file = Path.Combine(_web, ".well-known", "acme-challenge", _token);
                    var good = !Reject && File.Exists(file) && File.ReadAllText(file) == $"{_token}.{thumb}";
                    if (!good && !Reject) Problems.Add("proof");
                    _authz = good ? "valid" : "invalid"; _order = good ? "ready" : "invalid"; Send(200, """{"status":"processing"}"""); break;
                case "/fin":
                    if (_order != "ready") { Bad("not ready"); return; }
                    var csr = CertificateRequest.LoadSigningRequest(D(body.GetProperty("csr").GetString()!), HashAlgorithmName.SHA256, CertificateRequestLoadOptions.UnsafeLoadCertificateExtensions);
                    var leaf = csr.Create(_mid.SubjectName, X509SignatureGenerator.CreateForECDsa(_midKey), DateTimeOffset.UtcNow.AddHours(-1), DateTimeOffset.UtcNow.AddDays(90), [9, 9]);
                    _pem = leaf.ExportCertificatePem() + "\n" + _mid.ExportCertificatePem() + "\n"; _order = "processing"; Send(200, Order()); break;
                case "/cert": Send(200, _pem, "application/pem-certificate-chain"); break;
                default: Bad("path " + path); break;
            }
        }
        public void Dispose() => _l.Close();
    }
}
