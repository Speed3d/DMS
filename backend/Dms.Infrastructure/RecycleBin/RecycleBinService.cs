using Dms.Domain;
using Dms.Infrastructure.Archive;
using Dms.Infrastructure.Incoming;
using Dms.Infrastructure.Outgoing;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Dms.Infrastructure.Tasks;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.RecycleBin;

/// <param name="Note">ما سيتغيّر عند الاستعادة (رقمٌ أُعيد استعماله) — يُعرض <b>قبلها</b>.</param>
/// <param name="Blocked">سببُ المنع لهذا المستخدم، أو <c>null</c>.</param>
public sealed record RecycleItem(
    RecycleKind Kind, int Id, string? Number, string Title, string? EntityName,
    DateTime DeletedAt, string DeletedBy, string? Note, string? Blocked);

public sealed record RecycleCount(RecycleKind Kind, int Count);

/// <param name="Total">كلُّ المطابق — وقد يزيد على المعروض.</param>
public sealed record RecyclePage(RecycleKind Kind, List<RecycleCount> Counts, int Total, List<RecycleItem> Items);

/// <summary>نتيجة الاستعادة كما تُقال للمستخدم.</summary>
public sealed record RestoreResult(string? Number, bool KeptNumber, string Message);

public interface IRecycleBinService
{
    Task<RecyclePage> ListAsync(RecycleKind? kind, string? search, CancellationToken ct = default);
    Task<RestoreResult> RestoreAsync(RecycleKind kind, int id, string? reason, CancellationToken ct = default);
}

/// <summary>سلة المحذوفات (ADR-068) — تعرض وتوجّه، <b>والاستعادة نفسها في خدمة كل قسم</b> بجوار حذفه.</summary>
/// <remarks>
/// 🔴 <b>كلُّ استعلامٍ هنا بـ<c>IgnoreQueryFilters</c></b> (المحذوف محجوبٌ بالفلتر العام)، <b>وهو يُسقط عزل الشركة معه</b> —
/// فشرط <c>CompanyId</c> يُكتب صراحةً في كلٍّ منها.
/// </remarks>
public sealed class RecycleBinService(
    AppDbContext db, ICurrentUser current,
    IOutgoingService outgoing, IIncomingService incoming, IArchiveService archive, ITaskService tasks) : IRecycleBinService
{
    private int RequireAccess()
    {
        if (current.Role is not { } role || !RoleHierarchy.IsManagerOrAbove(role))
            throw new ForbiddenException("سلة المحذوفات للمدير فأعلى.");
        return current.ActiveCompanyId ?? throw new ValidationException("اختر الشركة أولاً.");
    }

    public async Task<RecyclePage> ListAsync(RecycleKind? kind, string? search, CancellationToken ct = default)
    {
        var companyId = RequireAccess();
        var allowed = Enum.GetValues<RecycleKind>().Where(k => current.HasModule(RecycleBinRules.ModuleOf(k))).ToList();
        if (allowed.Count == 0) throw new ForbiddenException("لا تملك قسماً فيه سلة محذوفات.");
        var chosen = kind ?? allowed[0];
        if (!allowed.Contains(chosen)) throw new ForbiddenException("لا تملك صلاحية الوصول لهذا القسم.");

        var o = db.OutgoingBooks.IgnoreQueryFilters().Where(b => b.CompanyId == companyId && b.IsDeleted);
        var i = db.IncomingBooks.IgnoreQueryFilters().Where(b => b.CompanyId == companyId && b.IsDeleted);
        var a = db.ArchiveDocs.IgnoreQueryFilters().Where(b => b.CompanyId == companyId && b.IsDeleted);
        var t = db.DmsTasks.IgnoreQueryFilters().Where(b => b.CompanyId == companyId && b.IsDeleted);

        var counts = new List<RecycleCount>();
        foreach (var k in allowed)
            counts.Add(new(k, k switch
            {
                RecycleKind.Outgoing => await o.CountAsync(ct),
                RecycleKind.Incoming => await i.CountAsync(ct),
                RecycleKind.Archive => await a.CountAsync(ct),
                _ => await t.CountAsync(ct),
            }));

        int total;
        List<Row> rows;
        switch (chosen)
        {
            case RecycleKind.Outgoing:
                o = o.SearchText(search, null, new("number", b => b.Number), new("subject", b => b.Subject), new("entity", b => b.Entity!.Name));
                total = await o.CountAsync(ct);
                rows = await o.OrderByDescending(b => b.DeletedAt).Take(RecycleBinRules.PageSize)
                    .Select(b => new Row(b.OutgoingId, b.Number, b.Subject, b.Entity!.Name, b.DeletedAt, b.DeletedByUserId, b.Year, b.SerialNo, null))
                    .ToListAsync(ct);
                break;
            case RecycleKind.Incoming:
                i = i.SearchText(search, null, new("number", b => b.IncomingNumber), new("number", b => b.ExternalNumber),
                    new("subject", b => b.Subject), new("entity", b => b.Entity!.Name));
                total = await i.CountAsync(ct);
                rows = await i.OrderByDescending(b => b.DeletedAt).Take(RecycleBinRules.PageSize)
                    .Select(b => new Row(b.IncomingId, b.IncomingNumber, b.Subject, b.Entity!.Name, b.DeletedAt, b.DeletedByUserId, null, null, b.Status))
                    .ToListAsync(ct);
                break;
            case RecycleKind.Archive:
                a = a.SearchText(search, null, new("number", b => b.ArchiveNumber), new("number", b => b.BookNumber), new("subject", b => b.Title));
                total = await a.CountAsync(ct);
                rows = await a.OrderByDescending(b => b.DeletedAt).Take(RecycleBinRules.PageSize)
                    .Select(b => new Row(b.ArchiveId, b.ArchiveNumber, b.Title, null, b.DeletedAt, b.DeletedByUserId, null, null, null))
                    .ToListAsync(ct);
                break;
            default:
                t = t.SearchText(search, null, new("number", b => b.TaskNumber), new("subject", b => b.Title));
                total = await t.CountAsync(ct);
                rows = await t.OrderByDescending(b => b.DeletedAt).Take(RecycleBinRules.PageSize)
                    .Select(b => new Row(b.TaskId, b.TaskNumber, b.Title, null, b.DeletedAt, b.DeletedByUserId, null, null, null))
                    .ToListAsync(ct);
                break;
        }

        // الأسماء باستعلامٍ ثانٍ: مستخدمٌ خارج الشركة لا يحذف السطر (درس ADR-034).
        var userIds = rows.Select(r => r.DeletedBy).OfType<int>().Distinct().ToList();
        var names = await db.Users.IgnoreQueryFilters().Where(u => userIds.Contains(u.UserId))
            .ToDictionaryAsync(u => u.UserId, u => u.FullName, ct);

        // أيُّ أرقام الصادر المحذوف أخذها كتابٌ حيّ؟
        var serials = rows.Where(r => r.Serial is not null).Select(r => r.Serial!.Value).Distinct().ToList();
        var taken = serials.Count == 0 ? [] : (await db.OutgoingBooks.IgnoreQueryFilters()
                .Where(b => b.CompanyId == companyId && !b.IsDeleted && b.SerialNo != null && serials.Contains(b.SerialNo.Value))
                .Select(b => new { b.Year, b.SerialNo }).ToListAsync(ct))
            .Select(x => (x.Year, x.SerialNo)).ToHashSet();

        return new RecyclePage(chosen, counts, total, rows.Select(r => new RecycleItem(
            chosen, r.Id, r.Number, r.Title, r.Entity,
            DateTime.SpecifyKind(r.DeletedAt ?? DateTime.UnixEpoch, DateTimeKind.Utc),
            r.DeletedBy is { } u && names.TryGetValue(u, out var n) ? n : "—",
            r.Serial is not null && taken.Contains((r.Year, r.Serial))
                ? $"الرقم {r.Number} أخذه كتابٌ آخر — سيعود هذا الكتاب مسودّةً بلا رقم، ويأخذ رقماً جديداً عند اعتماده." : null,
            r.Status is { } st ? RecycleBinRules.IncomingBlocker(st, current.Role!.Value) : null)).ToList());
    }

    private sealed record Row(
        int Id, string? Number, string Title, string? Entity, DateTime? DeletedAt, int? DeletedBy,
        int? Year, int? Serial, IncomingStatus? Status);

    public Task<RestoreResult> RestoreAsync(RecycleKind kind, int id, string? reason, CancellationToken ct = default)
    {
        RequireAccess();
        if (!current.HasModule(RecycleBinRules.ModuleOf(kind)))
            throw new ForbiddenException("لا تملك صلاحية الوصول لهذا القسم.");
        var why = RecycleBinRules.RequireReason(reason);
        return kind switch
        {
            RecycleKind.Outgoing => outgoing.RestoreDeletedAsync(id, why, ct),
            RecycleKind.Incoming => incoming.RestoreDeletedAsync(id, why, ct),
            RecycleKind.Archive => archive.RestoreDeletedAsync(id, why, ct),
            _ => tasks.RestoreDeletedAsync(id, why, ct),
        };
    }
}
