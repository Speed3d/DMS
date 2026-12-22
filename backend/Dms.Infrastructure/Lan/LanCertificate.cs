using System.Net;
using System.Net.NetworkInformation;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace Dms.Infrastructure.Lan;

/// <summary>الدخول المباشر من شبكة المكتب (ADR-073) — قسم <c>Lan</c> في الإعداد. <b>متوقّفٌ حتى تشغّله المرحلة 15.</b></summary>
public sealed class LanOptions
{
    public const string Section = "Lan";
    public bool Enabled { get; set; }
    public int Port { get; set; } = 443;

    /// <summary>ملفات الواجهة — يخدمها الخادم نفسه على هذا المنفذ، ويُوضع فيها ملفّ إثبات الشهادة.</summary>
    public string WebRoot { get; set; } = "";
    public string CertDir { get; set; } = "";
    public string AcmeDirectory { get; set; } = "https://acme-v02.api.letsencrypt.org/directory";
}

/// <summary>شهادة الدومين للدخول المباشر: تُقرأ من القرص، وتصدر وتُجدَّد وحدها.</summary>
/// <remarks>
/// 🔴 <b>لا يُسقط شيءٌ هنا النظامَ</b>: بلا شهادةٍ يُرفض اتصالُ المنفذ المباشر وحده، والدومين عبر الإنترنت يعمل كما هو.
/// 🔐 والمفتاح الخاصّ في مجلدٍ تحت <c>C:\DMS\data</c> — للنظام والمديرين وحدهم (المرحلة 11).
/// </remarks>
public sealed class LanCertificate(LanOptions options, string host, ILogger<LanCertificate> logger)
{
    public static readonly TimeSpan RenewBefore = TimeSpan.FromDays(30);
    private const string CertFile = "lan-cert.pem", KeyFile = "lan-key.pem", AccountFile = "acme-account.pem";

    public LanOptions Options => options;
    public string Host => host;
    public SslStreamCertificateContext? Context { get; private set; }
    public DateTime? ExpiresAt { get; private set; }
    public string? LastError { get; private set; }

    /// <summary>يُقصَّر الانتظار في الاختبار.</summary>
    public TimeSpan PollEvery { get; init; } = TimeSpan.FromSeconds(3);

    private string At(string file) => Path.Combine(options.CertDir, file);

    public bool NeedsRenewal(DateTime nowUtc) => ExpiresAt is not { } at || at - nowUtc < RenewBefore;

    public bool Load()
    {
        try
        {
            if (!File.Exists(At(CertFile)) || !File.Exists(At(KeyFile))) return false;
            Use(File.ReadAllText(At(CertFile)), File.ReadAllText(At(KeyFile)));
            return true;
        }
        catch (Exception ex) when (ex is CryptographicException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            LastError = "تعذّرت قراءة الشهادة المحفوظة — ستصدر واحدةٌ جديدة.";
            logger.LogError(ex, "تعذّرت قراءة شهادة الدخول المباشر.");
            return false;
        }
    }

    private void Use(string chainPem, string keyPem)
    {
        var chain = new X509Certificate2Collection();
        chain.ImportFromPem(chainPem);
        if (chain.Count == 0) throw new CryptographicException("لا شهادة في الملفّ.");
        using var pem = X509Certificate2.CreateFromPem(chain[0].ExportCertificatePem(), keyPem);
        // ⚠️ ويندوز لا يقبل للاتصال المشفّر مفتاحاً في الذاكرة وحدها ⟵ دورةٌ عبر PKCS#12.
        var leaf = X509CertificateLoader.LoadPkcs12(pem.Export(X509ContentType.Pkcs12), null);
        chain.RemoveAt(0);
        // والوسيطة تُرسَل معها — بدونها يرفضها الهاتف ويقبلها الحاسوب.
        Context = SslStreamCertificateContext.Create(leaf, chain, offline: true);
        ExpiresAt = leaf.NotAfter.ToUniversalTime();
    }

    /// <summary>يصدر شهادةً جديدة ويستعملها فوراً — بلا إعادة تشغيل.</summary>
    public async Task IssueAsync(CancellationToken ct)
    {
        Directory.CreateDirectory(options.CertDir);
        using var account = LoadOrCreateAccount();
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("DMS/1.0");
        var dir = Path.Combine(options.WebRoot, ".well-known", "acme-challenge");
        var written = new List<string>();
        try
        {
            var chain = await new AcmeClient(http, options.AcmeDirectory, account) { PollEvery = PollEvery }.IssueAsync(host, key, async (token, value) =>
            {
                Directory.CreateDirectory(dir);
                var file = Path.Combine(dir, token);
                await File.WriteAllTextAsync(file, value, ct);
                written.Add(file);
            }, ct);
            var keyPem = key.ExportPkcs8PrivateKeyPem();
            Use(chain, keyPem); // تُجرَّب قبل أن تحلّ محلّ القديمة
            Write(KeyFile, keyPem);
            Write(CertFile, chain);
            LastError = null;
            logger.LogInformation("صدرت شهادة {Host} وتنتهي {Expires:yyyy-MM-dd}.", host, ExpiresAt);
        }
        catch (Exception ex) when (ex is AcmeException or HttpRequestException or CryptographicException or IOException
                                       or UnauthorizedAccessException or System.Text.Json.JsonException or KeyNotFoundException
                                       || ex is OperationCanceledException && !ct.IsCancellationRequested)
        {
            LastError = ex.Message;
            logger.LogError(ex, "تعذّر إصدار شهادة {Host}.", host);
        }
        finally { foreach (var f in written) try { File.Delete(f); } catch (IOException) { } }
    }

    private void Write(string file, string text)
    {
        File.WriteAllText(At(file) + ".tmp", text);
        File.Move(At(file) + ".tmp", At(file), overwrite: true);
    }

    private ECDsa LoadOrCreateAccount()
    {
        var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        if (File.Exists(At(AccountFile)))
        {
            try { key.ImportFromPem(File.ReadAllText(At(AccountFile))); return key; }
            catch (ArgumentException) { /* تالف: حسابٌ جديد لا يضرّ */ }
        }
        Write(AccountFile, key.ExportPkcs8PrivateKeyPem());
        return key;
    }

    /// <summary>عناوين هذا الجهاز على الشبكة الداخلية — ليكتبها المالك في الراوتر.</summary>
    public static IReadOnlyList<string> LocalAddresses()
        => [.. NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up && n.GetIPProperties().GatewayAddresses.Count > 0)
            .SelectMany(n => n.GetIPProperties().UnicastAddresses).Select(a => a.Address)
            .Where(a => a.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a)).Select(a => a.ToString()).Distinct()];
}

/// <summary>يصدر الشهادة عند التشغيل إن غابت، ويجدّدها قبل انتهائها بشهر.</summary>
public sealed class LanCertificateRenewer(LanCertificate cert, ILogger<LanCertificateRenewer> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!cert.Options.Enabled) return;
        while (!stoppingToken.IsCancellationRequested)
        {
            try { if (cert.NeedsRenewal(DateTime.UtcNow)) await cert.IssueAsync(stoppingToken); }
            catch (Exception ex) when (ex is not OperationCanceledException) { logger.LogError(ex, "فشلت دورة الشهادة."); }
            // ⚠️ Let's Encrypt يحدّ المحاولات الفاشلة بخمسٍ في الساعة ⟵ ستّ ساعات بين المحاولتين.
            try { await Task.Delay(cert.LastError is null ? TimeSpan.FromHours(12) : TimeSpan.FromHours(6), stoppingToken); } catch { return; }
        }
    }
}
