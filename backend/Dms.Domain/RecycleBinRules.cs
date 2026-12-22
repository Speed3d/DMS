namespace Dms.Domain;

/// <summary>أنواع ما في سلة المحذوفات.</summary>
public enum RecycleKind { Outgoing, Incoming, Archive, Task }

/// <summary>قواعد سلة المحذوفات والاستعادة (ADR-068، قرار المالك 2026-12-22).</summary>
/// <remarks>
/// <b>المدير فأعلى</b>، في شركاته والأقسام التي يملكها · <b>والسبب إلزاميّ</b> · <b>ولا حذفَ نهائيّ</b>:
/// سجلٌّ رسميّ لا يختفي بلا أثر (إزالةُ الشركة كلِّها طريقُها ADR-047).
/// </remarks>
public static class RecycleBinRules
{
    public const int MinReason = 3;
    public const int MaxReason = 300;

    /// <summary>أقصى ما تعرضه القائمة — والباقي يُعلَن بالعدد ويُوصل إليه بالبحث.</summary>
    public const int PageSize = 200;

    public static AppModule ModuleOf(RecycleKind kind) => kind switch
    {
        RecycleKind.Outgoing => AppModule.Outgoing,
        RecycleKind.Incoming => AppModule.Incoming,
        RecycleKind.Archive => AppModule.Archive,
        RecycleKind.Task => AppModule.Tasks,
        _ => throw new ValidationException("نوعٌ غير معروف."),
    };

    public static string RequireReason(string? reason)
    {
        var r = reason?.Trim() ?? "";
        if (r.Length < MinReason) throw new ValidationException("اكتب سبب الاستعادة.");
        if (r.Length > MaxReason) throw new ValidationException($"سبب الاستعادة أطول من {MaxReason} حرف.");
        return r;
    }

    /// <summary>
    /// الوارد المؤرشف لا يحذفه إلا السوبر أدمن — <b>فلا يستعيده غيرُه</b>: مَن لا يملك القرار لا يملك نقضه.
    /// </summary>
    public static string? IncomingBlocker(IncomingStatus status, UserRole role) =>
        status == IncomingStatus.Archived && role != UserRole.SuperAdmin
            ? "كتابٌ مؤرشف — يستعيده السوبر أدمن وحده." : null;

    // ─────────── روابط الردّ: تُحذف مع الكتاب فعلياً (ADR-045)، فتُحفظ معرّفاتها عليه لتعود معه ───────────

    public static string? PackLinks(IEnumerable<int> ids)
    {
        var s = string.Join(',', ids.Distinct());
        return s.Length == 0 ? null : s;
    }

    public static IReadOnlyList<int> UnpackLinks(string? packed) =>
        string.IsNullOrWhiteSpace(packed) ? []
        : packed.Split(',').Select(p => int.TryParse(p, out var i) ? i : 0).Where(i => i > 0).Distinct().ToList();
}
