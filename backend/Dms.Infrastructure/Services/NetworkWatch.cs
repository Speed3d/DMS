using System.Net;
using Dms.Domain;
using Dms.Infrastructure.Persistence;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace Dms.Infrastructure.Services;

/// <summary>يدوّن مَن مُنع (أو كان سيُمنع) — <b>سطرٌ واحد في اليوم لكل عنوانٍ وشخص</b> (ADR-071).</summary>
/// <remarks>⚠️ بلا هذا الحدّ يملأ طالبٌ واحد سجلَّ التدقيق بآلاف السطور. وفشلُ التدوين لا يُفشل الطلب.</remarks>
public sealed class NetworkWatch(IServiceScopeFactory scopes, ILogger<NetworkWatch> logger)
{
    public const string Entity = "Network", WouldBlock = "NetworkWouldBlock", Blocked = "NetworkBlocked";

    private const int MaxPerDay = 500;
    private readonly object _gate = new();
    private readonly HashSet<(string, string, int?)> _seen = [];
    private DateTime _day;

    public async Task RecordAsync(string action, IPAddress? address, int? userId)
    {
        var ip = NetworkAccess.Show(address);
        lock (_gate)
        {
            var today = DateTime.UtcNow.Date;
            if (today != _day) { _seen.Clear(); _day = today; }
            if (_seen.Count >= MaxPerDay || !_seen.Add((action, ip, userId))) return;
        }
        try
        {
            using var scope = scopes.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            db.AuditLogs.Add(new AuditLog
            {
                UserId = userId, Action = action, EntityType = Entity, EntityId = ip, Timestamp = DateTime.UtcNow,
            });
            await db.SaveChangesAsync();
        }
        catch (Exception ex) { logger.LogWarning(ex, "تعذّر تدوين {Action} للعنوان {Address}", action, ip); }
    }
}
