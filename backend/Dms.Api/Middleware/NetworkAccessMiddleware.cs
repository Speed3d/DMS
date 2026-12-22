using System.Net;
using System.Text.Json;
using Dms.Domain;
using Dms.Infrastructure.Services;

namespace Dms.Api.Middleware;

/// <summary>عنوان الطالب الحقيقيّ — <b>موضعٌ واحد</b> لكل قرارٍ يُبنى على العنوان (ADR-071).</summary>
public static class ClientAddress
{
    public static IPAddress? Of(HttpContext ctx)
    {
        var h = ctx.Request.Headers;
        return NetworkAccess.ResolveClient(ctx.Connection.RemoteIpAddress,
            h.ContainsKey("CF-Ray") || h.ContainsKey("CF-Connecting-IP"), h["CF-Connecting-IP"].ToString());
    }
}

/// <summary>القائمة البيضاء (ADR-071): يردّ 403 لمصادَقٍ خارج الشبكة المسموح لها وليس من المصرّح لهم من أيّ مكان.</summary>
/// <remarks>
/// ⚠️ <b>بعد المصادقة</b> — يحتاج أن يعرف مَن الطالب. وغيرُ المصادَق يمرّ: كلُّ نقطةٍ غير عامّة تردّه 401، والدخول
/// والتجديد يفحصهما <c>AuthService</c>. والمفتوح أثناء الإيقاف مفتوحٌ هنا: صفحة التحقق · الحالة · الخروج.
/// </remarks>
public sealed class NetworkAccessMiddleware(RequestDelegate next, ISystemControl system, NetworkWatch watch)
{
    public async Task Invoke(HttpContext ctx)
    {
        var rules = system.Network;
        if (rules.Mode != NetworkMode.Off && ctx.User.Identity?.IsAuthenticated == true
            && !SystemAccess.IsOpenDuringLockdown(ctx.Request.Path.Value))
        {
            var address = ClientAddress.Of(ctx);
            var verdict = NetworkAccess.Decide(rules, address, ctx.User.Identity.Name);
            if (verdict != NetworkVerdict.Allowed)
            {
                int? uid = int.TryParse(ctx.User.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value, out var id) ? id : null;
                await watch.RecordAsync(verdict == NetworkVerdict.Blocked ? NetworkWatch.Blocked : NetworkWatch.WouldBlock, address, uid);
            }
            if (verdict == NetworkVerdict.Blocked)
            {
                ctx.Response.StatusCode = StatusCodes.Status403Forbidden;
                ctx.Response.ContentType = "application/json; charset=utf-8";
                await ctx.Response.WriteAsync(JsonSerializer.Serialize(Body(NetworkAccess.BlockedMessage(address))));
                return;
            }
        }
        await next(ctx);
    }

    /// <summary><c>network</c> ليعرفه العميل منعاً للعنوان — لا جلسةً منتهية ولا صلاحيةً ناقصة.</summary>
    public static object Body(string message) => new { error = message, network = true };
}
