using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using Dms.Domain;
using Dms.Infrastructure.Notifications;
using Dms.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

namespace Dms.Infrastructure.Services;

/// <summary>يسأل الإنترنت: ما عنوان هذا السيرفر؟ — لكلٍّ من IPv4 وIPv6 على حدة (ADR-073).</summary>
/// <remarks>
/// المصدر Cloudflare نفسه الذي يمرّ منه النظام، وصفحته <c>/cdn-cgi/trace</c> تعيد عنوان السائل وحده — لا طرفَ ثالثاً جديداً
/// ولا بيانات تُرسَل. 🔐 وHTTPS إلزاميّ: مَن يزوّر الردّ يُدخل عنوانه إلى القائمة.
/// </remarks>
public sealed class OfficeAddressProbe(IConfiguration config)
{
    public const string UrlsKey = "Network:AddressProbeUrls";
    private static readonly string[] Defaults = ["https://www.cloudflare.com/cdn-cgi/trace", "https://one.one.one.one/cdn-cgi/trace"];

    public async Task<(IPAddress? V4, IPAddress? V6)> AskAsync(CancellationToken ct)
    {
        var v4 = AskAsync(AddressFamily.InterNetwork, ct);
        var v6 = AskAsync(AddressFamily.InterNetworkV6, ct);
        return (await v4, await v6);
    }

    private async Task<IPAddress?> AskAsync(AddressFamily family, CancellationToken ct)
    {
        var urls = config[UrlsKey] is { } custom && !string.IsNullOrWhiteSpace(custom)
            ? custom.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries) : Defaults;
        using var handler = new SocketsHttpHandler
        {
            UseProxy = false, AllowAutoRedirect = false,
            ConnectCallback = async (ctx, token) =>
            {
                var socket = new Socket(family, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
                try
                {
                    var ips = await Dns.GetHostAddressesAsync(ctx.DnsEndPoint.Host, family, token);
                    await socket.ConnectAsync(ips, ctx.DnsEndPoint.Port, token);
                    return new NetworkStream(socket, ownsSocket: true);
                }
                catch { socket.Dispose(); throw; }
            },
        };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(6), MaxResponseContentBufferSize = 16 * 1024 };
        foreach (var url in urls)
        {
            try
            {
                if (ParseTrace(await http.GetStringAsync(url, ct)) is { } ip && ip.AddressFamily == family) return ip;
            }
            catch (Exception ex) when (ex is HttpRequestException or SocketException or IOException
                                       || ex is OperationCanceledException && !ct.IsCancellationRequested) { /* المصدر التالي */ }
        }
        return null;
    }

    public static IPAddress? ParseTrace(string body)
        => NetworkAccess.ParseAddress(body.Split('\n').FirstOrDefault(l => l.StartsWith("ip=", StringComparison.Ordinal))?[3..]);
}

/// <summary>يراقب عنوان المكتب ويحدّث القائمة البيضاء حين يتغيّر — ويُشعر السوبر أدمن (ADR-073).</summary>
public sealed class OfficeAddressWatcher(
    ISystemControl system, IMaintenanceState maintenance, OfficeAddressProbe probe,
    IServiceScopeFactory scopes, IConfiguration config, ILogger<OfficeAddressWatcher> logger) : BackgroundService
{
    public const string Action = "OfficeAddressChanged";

    /// <summary>آخر فحصٍ ناجح — للعرض وحده، فلا يُكتب الملفّ كلَّ دقيقة.</summary>
    public DateTime? LastSeenUtc { get; private set; }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // دقيقة: بين تغيّر العنوان واكتشافه يُمنع المكتب، فالمدّة هي أقصى انقطاع.
        var every = TimeSpan.FromSeconds(int.TryParse(config["Network:OfficeCheckSeconds"], out var s) && s > 0 ? s : 60);
        while (!stoppingToken.IsCancellationRequested)
        {
            try { if (system.Network.Office is not null) await CheckAsync(stoppingToken); }
            catch (Exception ex) when (ex is not OperationCanceledException) { logger.LogError(ex, "فشل فحص عنوان المكتب."); }
            try { await Task.Delay(every, stoppingToken); } catch { return; }
        }
    }

    /// <summary>يفحص الآن ويحفظ ما تغيّر.</summary>
    /// <returns><c>false</c> إن تعذّرت معرفة العنوان.</returns>
    public async Task<bool> CheckAsync(CancellationToken ct)
    {
        var (v4, v6) = await probe.AskAsync(ct);
        if (v4 is null && v6 is null) return false;
        LastSeenUtc = DateTime.UtcNow;
        var known = system.Network.Office?.Current ?? [];
        if (NetworkAccess.NextOffice(known, v4, v6) is not { } next || !system.SetOfficeAddress(next)) return true;
        var details = $"{(known.Count == 0 ? "—" : string.Join(" · ", known))} ← {string.Join(" · ", next)}";
        logger.LogWarning("تغيّر عنوان إنترنت المكتب: {Details}", details);
        if (!maintenance.IsActive) await RecordAsync(details, notify: known.Count > 0, ct);
        return true;
    }

    private async Task RecordAsync(string details, bool notify, CancellationToken ct)
    {
        try
        {
            using var scope = scopes.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            scope.ServiceProvider.GetRequiredService<IAuditService>().Add(Action, NetworkWatch.Entity, null, details);
            // الإشعار تابعٌ لشركة (ADR-046) والعنوان شأنٌ نظاميّ ⟵ في الشركة الأولى، لكل سوبر أدمن.
            var company = await db.Companies.IgnoreQueryFilters().Where(c => c.IsActive).OrderBy(c => c.CompanyId)
                .Select(c => (int?)c.CompanyId).FirstOrDefaultAsync(ct);
            if (notify && company is { } cid)
            {
                var supers = await db.Users.IgnoreQueryFilters().Where(u => u.IsActive && u.Role == UserRole.SuperAdmin)
                    .Select(u => u.UserId).ToListAsync(ct);
                await scope.ServiceProvider.GetRequiredService<INotificationService>().SendManyAsync(supers, new NotificationInput(
                    0, cid, "تغيّر عنوان إنترنت المكتب", $"{details}\nحُدّثت القائمة البيضاء وحدها — لا شيء عليك.", "System"), ct);
            }
            await db.SaveChangesAsync(ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException) { logger.LogWarning(ex, "تعذّر تدوين تغيّر عنوان المكتب."); }
    }
}
