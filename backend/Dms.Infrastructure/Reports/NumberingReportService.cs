using Dms.Documents.Reports;
using Dms.Domain;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.Reports;

/// <param name="Who">«حذفه فلان» · «اعتمده فلان» — و<c>null</c> في الفجوة.</param>
public sealed record NumberingReportRow(
    int From, int To, NumberingLineType Type, bool Reused, string Number, string Status,
    string? Title, string? EntityName, DateTime? Date, string? Who, DateTime? At, string? Note);

public sealed record NumberingReportResult(
    NumberingKind Kind, int Year, List<int> Years, NumberingShow Show,
    NumberingSummary Summary, List<NumberingReportRow> Rows);

public interface INumberingReportService
{
    Task<NumberingReportResult> BuildAsync(NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default);
    Task<byte[]> PdfAsync(NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default);
    Task<byte[]> ExcelAsync(NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default);
}

/// <summary>تقرير تدقيق الترقيم (ADR-070) — <b>قراءةٌ خالصة</b>، والقاعدة كلُّها في <see cref="NumberingAudit"/>.</summary>
/// <remarks>
/// 🔐 <b>الحدّ هنا لا على النقطة</b>: القسم يتبع النوع المطلوب، والنقاط الثلاث تمرّ بـ<see cref="BuildAsync"/> فلا
/// يُحجب الجدول ويبقى ملفّه مفتوحاً. و<b>المدير فأعلى</b> لأنه يكشف الكتب المحذوفة كالسلة (ADR-068).
/// 🔴 <c>IgnoreQueryFilters</c> لقراءة المحذوف <b>تُسقط عزل الشركة</b> — فـ<c>CompanyId</c> صريحٌ في كل استعلام.
/// </remarks>
public sealed class NumberingReportService(AppDbContext db, ICurrentUser current) : INumberingReportService
{
    private int RequireAccess(NumberingKind kind)
    {
        if (current.Role is not { } role || !RoleHierarchy.IsManagerOrAbove(role))
            throw new ForbiddenException("تقرير الترقيم للمدير فأعلى.");
        if (!current.HasModule(AppModule.Reports)
            || !current.HasModule(kind == NumberingKind.Outgoing ? AppModule.Outgoing : AppModule.Incoming))
            throw new ForbiddenException("لا تملك صلاحية الوصول لهذا القسم.");
        return current.ActiveCompanyId ?? throw new ValidationException("اختر الشركة أولاً.");
    }

    /// <summary>كتابٌ كما يحتاجه التقرير — من الصادر أو الوارد.</summary>
    private sealed record Book(
        int Id, int? Year, int? Serial, string? Number, string Title, string? Entity, DateTime Date,
        bool IsDeleted, int? DeletedBy, DateTime? DeletedAt, int? ActorId, DateTime? ActorAt);

    public async Task<NumberingReportResult> BuildAsync(
        NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default)
    {
        var companyId = RequireAccess(kind);
        if (!Enum.IsDefined(kind) || !Enum.IsDefined(show)) throw new ValidationException("خيار التقرير غير معروف.");
        var type = kind.ToString();
        var y = year ?? LocalClock.CurrentYear;

        var counters = await db.Counters.IgnoreQueryFilters().AsNoTracking()
            .Where(c => c.CompanyId == companyId && c.Type == type)
            .Select(c => new { c.Year, c.LastNumber }).ToListAsync(ct);
        var counter = counters.FirstOrDefault(c => c.Year == y)?.LastNumber ?? 0;

        var books = kind == NumberingKind.Outgoing
            ? await Select(Outgoing(companyId).Where(b => b.Year == y && b.SerialNo != null)).ToListAsync(ct)
            : await IncomingAsync(companyId, y, ct);

        // حركاتُ الاعتماد: أيُّها يدويّ، ومَن حمل الرقم ثم فقده.
        var approvals = new HashSet<(int Book, int Serial, bool Manual)>();
        if (kind == NumberingKind.Outgoing)
        {
            var mark = $"-{y}-";
            var logs = await db.OutgoingMovements.IgnoreQueryFilters().AsNoTracking()
                .Where(m => m.CompanyId == companyId && m.Action == OutgoingActions.Approved && m.Description.Contains(mark))
                .Select(m => new { m.OutgoingId, m.Description }).ToListAsync(ct);
            foreach (var l in logs)
                if (NumberingAudit.ParseApproval(l.Description, y) is { } p) approvals.Add((l.OutgoingId, p.Serial, p.Manual));
        }
        var manual = approvals.Where(a => a.Manual).Select(a => (a.Book, a.Serial)).ToHashSet();
        var holding = books.Select(b => (b.Id, b.Serial!.Value)).ToHashSet();
        var former = approvals.Select(a => (a.Book, a.Serial)).Distinct().Where(a => !holding.Contains(a)).ToList();

        var byId = books.ToDictionary(b => b.Id);
        var missing = former.Select(f => f.Book).Where(id => !byId.ContainsKey(id)).Distinct().ToList();
        if (missing.Count > 0)
            foreach (var b in await Select(Outgoing(companyId).Where(b => missing.Contains(b.OutgoingId))).ToListAsync(ct)) byId[b.Id] = b;

        var holders = books.Select(b => new SerialHolder(b.Serial!.Value, b.Id,
                b.IsDeleted ? SerialHolderState.Deleted : SerialHolderState.Live, manual.Contains((b.Id, b.Serial!.Value))))
            .Concat(former.Where(f => byId.ContainsKey(f.Book))
                .Select(f => new SerialHolder(f.Serial, f.Book, SerialHolderState.Former, manual.Contains(f))));
        var (summary, lines) = NumberingAudit.Build(holders, counter);
        lines = lines.Where(l => NumberingAudit.Matches(l, show)).ToList();

        var userIds = lines.Where(l => l.Holder is not null).Select(l => byId[l.Holder!.BookId])
            .SelectMany(b => new[] { b.DeletedBy, b.ActorId }).Where(x => x != null).Select(x => x!.Value).Distinct().ToList();
        var names = await db.Users.IgnoreQueryFilters().AsNoTracking().Where(u => userIds.Contains(u.UserId))
            .ToDictionaryAsync(u => u.UserId, u => u.FullName, ct);

        var prefix = await db.Companies.Where(c => c.CompanyId == companyId).Select(c => c.Prefix).FirstOrDefaultAsync(ct);
        var rows = lines.Select(l => ToRow(l, l.Holder is null ? null : byId[l.Holder.BookId], kind, y, prefix, summary, names)).ToList();
        var years = counters.Select(c => c.Year).Append(LocalClock.CurrentYear).Append(y).Distinct().OrderDescending().ToList();
        return new(kind, y, years, show, summary, rows);
    }

    private static NumberingReportRow ToRow(
        NumberingLine l, Book? b, NumberingKind kind, int year, string? prefix, NumberingSummary s, Dictionary<int, string> names)
    {
        var status = NumberingAudit.Label(l);
        if (b is null)
            return new(l.From, l.To, l.Type, false,
                l.Count == 1 ? $"{l.From:D5}" : $"من {l.From:D5} إلى {l.To:D5}", status, null, null, null, null, null,
                $"{NumberingAudit.CountLabel(l.Count)} بلا كتاب"
                + (l.From == 1 && s.First > l.To ? " — قبل أوّل كتابٍ في النظام" : ""));

        string Who(string verb, int? id) => $"{verb} {(id is { } i && names.TryGetValue(i, out var n) ? n : "—")}";
        return l.Type switch
        {
            NumberingLineType.Deleted => new(l.From, l.To, l.Type, l.Reused, b.Number ?? $"{l.From:D5}", status, b.Title, b.Entity, b.Date,
                Who("حذفه", b.DeletedBy), b.DeletedAt,
                l.From > Math.Max(s.Counter, s.Last ?? 0) ? "بعد آخر رقم — يأخذه الكتاب القادم حين يصله العدّاد" : null),
            NumberingLineType.Former => new(l.From, l.To, l.Type, l.Reused, $"{prefix}-{year}-{l.From:D5}", status, b.Title, b.Entity, b.Date,
                null, null, b.IsDeleted ? $"محذوفٌ الآن{(b.Number is null ? "" : $" برقم {b.Number}")}" : b.Number is null ? "عاد من السلة مسودّةً بلا رقم" : $"رقمه الآن {b.Number}"),
            _ => new(l.From, l.To, l.Type, l.Reused, b.Number ?? $"{l.From:D5}", status, b.Title, b.Entity, b.Date,
                Who(kind == NumberingKind.Outgoing ? "اعتمده" : "سجّله", b.ActorId), b.ActorAt, null),
        };
    }

    private IQueryable<OutgoingBook> Outgoing(int companyId)
        => db.OutgoingBooks.IgnoreQueryFilters().AsNoTracking().Where(b => b.CompanyId == companyId);

    // ⚠️ الفلترة قبل هذا لا بعده: EF لا يترجم شرطاً على حقول سجلٍّ مبنيّ.
    private static IQueryable<Book> Select(IQueryable<OutgoingBook> q) => q
        .Select(b => new Book(b.OutgoingId, b.Year, b.SerialNo, b.Number, b.Subject, b.Entity!.Name, b.Date,
            b.IsDeleted, b.DeletedByUserId, b.DeletedAt, b.ApprovedByUserId, b.ApprovedAt));

    private Task<List<Book>> IncomingAsync(int companyId, int year, CancellationToken ct) => db.IncomingBooks
        .IgnoreQueryFilters().AsNoTracking()
        .Where(b => b.CompanyId == companyId && b.Year == year && b.SerialNo != null)
        .Select(b => new Book(b.IncomingId, b.Year, b.SerialNo, b.IncomingNumber, b.Subject, b.Entity!.Name, b.ReceivedDate,
            b.IsDeleted, b.DeletedByUserId, b.DeletedAt, b.CreatedByUserId, b.CreatedAt)).ToListAsync(ct);

    // ───────────── الملفّان — بالسطور نفسها وبلا قصّ ─────────────

    private static readonly string[] Headers = ["الرقم", "الحالة", "الموضوع", "الجهة", "التاريخ", "مَن", "متى", "ملاحظة"];

    private static IReadOnlyList<string> Cells(NumberingReportRow r) =>
    [
        r.Number, r.Status, r.Title ?? "", r.EntityName ?? "", r.Date?.ToString("yyyy-MM-dd") ?? "", r.Who ?? "",
        r.At is { } at ? (at + LocalClock.Offset).ToString("yyyy-MM-dd HH:mm") : "", r.Note ?? "",
    ];

    private static string KindLabel(NumberingKind k) => k == NumberingKind.Outgoing ? "الصادر" : "الوارد";

    private static List<string> SummaryLines(NumberingReportResult r)
    {
        var s = r.Summary;
        var list = new List<string>
        {
            s.Used == 0 ? "لا كتب مرقّمة" : $"من {s.First:D5} إلى {s.Last:D5}",
            $"مستعمل: {s.Used:N0}", $"فجوات: {s.Gaps:N0}", $"محذوف: {s.Deleted:N0}", $"معاد استعماله: {s.Reused:N0}",
        };
        if (r.Kind == NumberingKind.Outgoing) list.Add($"يدوي: {s.Manual:N0}");
        return list;
    }

    public async Task<byte[]> PdfAsync(NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default)
    {
        var r = await BuildAsync(kind, year, show, ct);
        var company = await db.Companies.Where(c => c.CompanyId == current.ActiveCompanyId).Select(c => c.Name).FirstOrDefaultAsync(ct);
        float[] weights = [2.6f, 2f, 4f, 2.4f, 1.5f, 2.2f, 2f, 2.8f];
        return TableReportPdf.Generate(new($"تقرير ترقيم {KindLabel(kind)}", company ?? "—",
            $"سنة {r.Year} — {NumberingAudit.ShowLabel(show)}",
            Headers.Select((h, i) => new TableReportColumn(h, weights[i])).ToList(),
            r.Rows.Select(Cells).ToList(), SummaryLines(r)));
    }

    public async Task<byte[]> ExcelAsync(NumberingKind kind, int? year, NumberingShow show, CancellationToken ct = default)
    {
        var r = await BuildAsync(kind, year, show, ct);
        var rows = r.Rows.Select(Cells).ToList();
        rows.AddRange(SummaryLines(r).Select(s => (IReadOnlyList<string>)[s, "", "", "", "", "", "", ""]));
        return ExcelExporter.Create($"ترقيم {KindLabel(kind)} {r.Year}", Headers, rows);
    }
}
