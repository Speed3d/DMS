using Dms.Api.Auth;
using Dms.Api.Dtos;
using Dms.Documents.Security;
using Dms.Infrastructure.Documents;
using Dms.Domain;
using Dms.Domain.BookTables;
using Dms.Infrastructure.Services;
using Dms.Infrastructure.Incoming;
using Dms.Infrastructure.Outgoing;
using Dms.Infrastructure.Persistence;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Options;
using Microsoft.EntityFrameworkCore;

namespace Dms.Api.Controllers;

[ApiController]
[Authorize]
[RequireModule(AppModule.Outgoing)]
[Route("api/[controller]")]
public sealed class OutgoingController(
    IOutgoingService svc, IIncomingService incoming, AppDbContext db,
    IOptions<QrSigningOptions> qrOptions, ICurrentUser current) : ControllerBase
{
    [HttpGet]
    public async Task<ActionResult<List<OutgoingListItem>>> List(
        [FromQuery] BookStatus? status, [FromQuery] string? search, [FromQuery] int? typeId,
        [FromQuery] string? searchIn = null, CancellationToken ct = default)
    {
        var q = svc.Query();
        if (status is not null) q = q.Where(b => b.Status == status);
        if (typeId is not null) q = q.Where(b => b.OutgoingBookTypeId == typeId);
        q = q.SearchText(search, searchIn,
            new("number", b => b.Number), new("subject", b => b.Subject), new("entity", b => b.Entity!.Name),
            new("body", b => b.BodySearch, Folded: true), new("date", Date: b => b.Date));

        var rows = await q.OrderByDescending(b => b.CreatedAt)
            .Select(b => new OutgoingListItem(
                b.OutgoingId, b.Number, b.Date, b.Subject, b.Entity!.Name,
                b.Status, b.AmountInIqd, b.CreatedAt, b.CaseFileId,
                // علاقةٌ اختيارية ⟵ LEFT JOIN: الفلتر العام على الأنواع لا يحذف الكتاب من القائمة (درس ADR-034).
                b.OutgoingBookTypeId, b.OutgoingBookType != null ? b.OutgoingBookType.Name : null, null))
            .ToListAsync(ct);

        // 🔎 ما وُجد في **المتن** يُعرض مقتطفه — وإلا ظهر كتابٌ لا أثر فيه لما كُتب (ADR-067).
        var terms = ArabicSearch.Terms(search);
        if (terms.Count == 0) return rows;
        static string?[] Shown(OutgoingListItem r) => [r.Number, r.Subject, r.EntityName];
        // للصفوف الأولى وحدها: بحثٌ واسع لا يجرّ متون آلاف الكتب إلى الذاكرة.
        var ids = rows.Where(r => terms.Any(t => !Shown(r).Any(s => ArabicSearch.Fold(s).Contains(t))))
            .Take(200).Select(r => r.OutgoingId).ToList();
        if (ids.Count == 0) return rows;
        var bodies = await svc.Query().Where(b => ids.Contains(b.OutgoingId))
            .Select(b => new { b.OutgoingId, b.BodyHtml }).ToDictionaryAsync(b => b.OutgoingId, b => b.BodyHtml, ct);
        return rows.Select(r => bodies.TryGetValue(r.OutgoingId, out var body)
            ? r with { MatchHint = ArabicSearch.Hint(terms, Shown(r), ("المتن", OutgoingBodyText.Extract(body))) } : r).ToList();
    }

    [HttpGet("{id:int}")]
    public async Task<ActionResult<OutgoingDetail>> Get(int id, CancellationToken ct)
    {
        var book = await svc.GetAsync(id, ct);
        var entityName = await db.Entities.Where(e => e.EntityId == book.EntityId)
            .Select(e => e.Name).FirstOrDefaultAsync(ct) ?? "";
        // الربط العكسي: الكتب الواردة التي يردّ عليها هذا الصادر (ADR-045).
        // 🔐 **يمرّ بـ`IIncomingService.Query()` لا بـ`db.IncomingBooks`** — وهو تصحيحُ
        //    تسريبٍ كان قائماً: القراءة المباشرة كانت تكشف رقم واردٍ **محجوبٍ بحدّ القسم**
        //    لكلّ من يرى الصادر، والكلُّ يراه (ADR-030). ومع تعدّد الردود كانت ستصير قائمةً.
        //
        // 🔐 **G20 (ADR-053): و`Query()` لا تفحص قسم الوارد** — فمَن يملك الصادر وحده كان يرى
        //    رقم الوارد وموضوعه. الآن: بلا قسم الوارد لا يُقرأ منه شيء، **وما يُحجب يُعدّ**
        //    (نهج ADR-045) — وكان المحجوب بحدّ القسم يُسقَط صامتاً.
        List<ReplyLinkDto> repliesTo = current.HasModule(AppModule.Incoming)
            ? await db.BookReplies
                .Where(r => r.OutgoingId == id)
                .OrderBy(r => r.LinkedAt)
                .Join(incoming.Query(), r => r.IncomingId, i => i.IncomingId,
                    (r, i) => new ReplyLinkDto(i.IncomingId, i.IncomingNumber, i.ReceivedDate, i.Subject, r.LinkedAt))
                .ToListAsync(ct)
            : [];
        // الكلُّ من الوارد **غير المحذوف في الشركة** (الفلتر العام نافذ) — والمحجوب هو الفرق.
        var allReplies = await db.BookReplies
            .Where(r => r.OutgoingId == id)
            .Join(db.IncomingBooks, r => r.IncomingId, i => i.IncomingId, (r, i) => r.IncomingId)
            .CountAsync(ct);

        var typeName = book.OutgoingBookTypeId is { } tid
            ? await db.OutgoingBookTypes.Where(t => t.OutgoingBookTypeId == tid).Select(t => t.Name).FirstOrDefaultAsync(ct)
            : null;

        return Detail(book, entityName, svc.CanCurrentUserApprove(), repliesTo,
            hiddenReplies: allReplies - repliesTo.Count, typeName: typeName);
    }

    /// <summary>سجلّ حركة الكتاب — الإنشاء والتعديل والاعتماد والربط والحذف (ADR-056).</summary>
    /// <remarks>
    /// 🔐 **رقم الوارد المرتبط لمن يراه وحده** (G20 — ADR-053): بقسم الوارد **وضمن رؤيته** (`Query()` — القاعدة
    /// لا تُنسخ). ولغيره الحركة نفسها بوصفها المحايد، بلا رقمٍ ولا معرّف.
    /// </remarks>
    [HttpGet("{id:int}/movements")]
    public async Task<ActionResult<List<OutgoingMovementItem>>> Movements(int id, CancellationToken ct)
    {
        var logs = await svc.GetMovementsAsync(id, ct);
        var related = logs.Where(m => m.Log.RelatedIncomingId is not null)
            .Select(m => m.Log.RelatedIncomingId!.Value).Distinct().ToList();
        var visible = related.Count == 0 || !current.HasModule(AppModule.Incoming)
            ? new Dictionary<int, string?>()
            : await incoming.Query().Where(i => related.Contains(i.IncomingId))
                .ToDictionaryAsync(i => i.IncomingId, i => i.IncomingNumber, ct);

        return logs.Select(m =>
        {
            var rid = m.Log.RelatedIncomingId;
            var seen = rid is { } r && visible.ContainsKey(r);
            return new OutgoingMovementItem(
                m.Log.MovementId, m.Log.Action, m.Log.Description,
                seen ? rid : null, seen ? visible[rid!.Value] : null,
                m.PerformedByUserName, m.Log.PerformedAt, m.Log.Details);
        }).ToList();
    }

    [HttpPost]
    public async Task<ActionResult<OutgoingDetail>> Create(
        CreateOutgoingRequest req,
        [FromHeader(Name = IdempotencyKey.HeaderName)] string? idempotencyKey,
        [FromServices] IIdempotencyService idempotency,
        CancellationToken ct)
    {
        // ⚠️ **مرّةً واحدة لكل مفتاح** (ADR-051): مسوّدةٌ أُرسلت فضاع ردُّها ثم أُرسلت ثانيةً
        //    تعيد الكتاب الأوّل لا تُنشئ ثانياً برقمٍ ثانٍ.
        var id = await idempotency.ExecuteAsync(idempotencyKey, nameof(OutgoingBook), async () =>
            (await svc.CreateDraftAsync(new CreateOutgoingInput(
                req.CompanyId, req.EntityId, req.TemplateId, req.Date, req.HeaderPhrase, req.SignatoryName, req.SignatoryTitle, req.Subject, req.BodyHtml,
                req.Amount, req.Currency, req.ExchangeRate, req.BodyJson,
                req.OutgoingBookTypeId, req.PrintEntity, req.PrintSubject, req.PageNumbers, req.SignaturePlacement), ct)).OutgoingId, ct);
        return await Get(id, ct);
    }

    [HttpPut("{id:int}")]
    public async Task<ActionResult<OutgoingDetail>> Update(int id, UpdateOutgoingRequest req, CancellationToken ct)
    {
        await svc.UpdateDraftAsync(id, new UpdateOutgoingInput(
            req.EntityId, req.TemplateId, req.Date, req.HeaderPhrase, req.SignatoryName, req.SignatoryTitle, req.Subject, req.BodyHtml,
            req.Amount, req.Currency, req.ExchangeRate, req.BodyJson,
            req.OutgoingBookTypeId, req.PrintEntity, req.PrintSubject, req.PageNumbers, req.SignaturePlacement), ct);
        return await Get(id, ct);
    }

    /// <summary>معلومات الترقيم الحالي والتسلسل التلقائي المقترح (ADR-064).</summary>
    [HttpGet("numbering-info")]
    public async Task<ActionResult<NumberingInfoResponse>> NumberingInfo(
        [FromQuery] int? year, CancellationToken ct)
    {
        var res = await svc.GetNumberingInfoAsync(year, ct);
        return new NumberingInfoResponse(
            res.CurrentCounter,
            res.NextSerial,
            res.NextFormattedNumber,
            res.Year,
            res.CompanyPrefix);
    }

    /// <summary>فحص توفر تسلسل يدوي قبل الاعتماد (ADR-064).</summary>
    [HttpGet("check-serial")]
    public async Task<ActionResult<CheckSerialResponse>> CheckSerial(
        [FromQuery] int serial, [FromQuery] int? year, CancellationToken ct)
    {
        var res = await svc.CheckSerialAsync(serial, year, ct);
        return new CheckSerialResponse(
            res.Serial,
            res.FormattedNumber,
            res.CurrentCounter,
            res.IsAvailable,
            res.ExistingBookSubject,
            res.ExistingBookDate,
            res.Status);
    }

    [HttpPost("{id:int}/approve")]
    public async Task<ActionResult<OutgoingDetail>> Approve(
        int id, [FromBody] ApproveOutgoingRequest? req, CancellationToken ct)
    {
        await svc.ApproveAsync(id, req?.ManualSerial, ct);

        // ⚠️ **بعد الاعتماد لا قبله** — الربط يشترط صادراً `Final`، والاعتماد هو ما يجعله كذلك.
        // ⚠️ **وكلُّ واردٍ يمرّ بـ`Query()` داخل الخدمة**، فلا يُربط ما لا يراه المعتمِد.
        if (req?.ReplyToIncomingIds is { Count: > 0 } ids)
            await incoming.LinkOutgoingToManyAsync(id, ids, ct);

        return await Get(id, ct);
    }

    [HttpPut("{id:int}/edit-approved")]
    public async Task<ActionResult<OutgoingDetail>> EditApproved(int id, EditApprovedRequest req, CancellationToken ct)
    {
        await svc.EditAfterApprovalAsync(id, new EditApprovedInput(
            req.EntityId, req.TemplateId, req.Date, req.HeaderPhrase, req.SignatoryName, req.SignatoryTitle, req.Subject, req.BodyHtml,
            req.Amount, req.Currency, req.ExchangeRate,
            Convert.FromBase64String(req.RowVersion), req.ChangeNote, req.BodyJson,
            req.OutgoingBookTypeId, req.PrintEntity, req.PrintSubject, req.PageNumbers, req.SignaturePlacement), ct);
        return await Get(id, ct);
    }

    [HttpDelete("{id:int}")]
    public async Task<IActionResult> Delete(int id, CancellationToken ct)
    {
        await svc.SoftDeleteAsync(id, ct);
        return NoContent();
    }

    [HttpGet("{id:int}/versions")]
    public async Task<ActionResult<List<VersionResponse>>> Versions(int id, CancellationToken ct)
    {
        await svc.GetAsync(id, ct); // يتحقق من الرؤية
        return await db.DocumentVersions
            .Where(v => v.DocType == OwnerType.Outgoing && v.DocId == id)
            .OrderByDescending(v => v.VersionNo)
            .Select(v => new VersionResponse(v.VersionNo, v.ChangedAt, v.ChangedByUserId, v.ChangeNote))
            .ToListAsync(ct);
    }

    [HttpGet("{id:int}/pdf")]
    public async Task<IActionResult> Pdf(int id, CancellationToken ct)
    {
        var bytes = await svc.GetPdfAsync(id, ct);
        return File(bytes, "application/pdf");
    }

    [HttpPost("preview")]
    public async Task<IActionResult> Preview(CreateOutgoingRequest req, CancellationToken ct)
    {
        var bytes = await svc.PreviewPdfAsync(new CreateOutgoingInput(
            req.CompanyId, req.EntityId, req.TemplateId, req.Date, req.HeaderPhrase, req.SignatoryName, req.SignatoryTitle, req.Subject, req.BodyHtml,
            req.Amount, req.Currency, req.ExchangeRate, req.BodyJson,
            req.OutgoingBookTypeId, req.PrintEntity, req.PrintSubject, req.PageNumbers, req.SignaturePlacement), ct);
        return File(bytes, "application/pdf");
    }

    [HttpGet("{id:int}/preview-draft")]
    public async Task<IActionResult> PreviewDraft(int id, CancellationToken ct)
    {
        var bytes = await svc.PreviewDraftPdfAsync(id, ct);
        return File(bytes, "application/pdf");
    }

    [HttpGet("{id:int}/word")]
    public async Task<IActionResult> Word(int id, CancellationToken ct)
    {
        var bytes = await svc.GetWordAsync(id, ct);
        // بلا اسم ملف عمداً: الشاشة تجلب البايتات بـXHR وتسمّي الملف برقم الكتاب، وترويسةُ
        // «تنزيل» تجعل مديري التحميل يختطفون الطلب فلا يصل ردّ (مبدأ ADR-019).
        return File(bytes, "application/vnd.openxmlformats-officedocument.wordprocessingml.document");
    }

    /// <summary>
    /// المبلغ بالحروف لخلية «كتابة بالحروف» في محرّر الجداول (ADR-057) — **التفقيط في الخادم وحده**،
    /// فالمحرّر والطباعة يقرآن الصياغة نفسها ولا يتباعدان.
    /// </summary>
    [HttpGet("number-words")]
    public ActionResult<NumberWordsResponse> NumberWords([FromQuery] decimal value, [FromQuery] string currency = "IQD")
        => new NumberWordsResponse(ArabicNumberWords.ToWords(value, currency));

    private OutgoingDetail Detail(OutgoingBook b, string entityName, bool canApprove,
        List<ReplyLinkDto>? repliesTo = null, int hiddenReplies = 0, string? typeName = null) => new(
        b.OutgoingId, b.CompanyId, b.Number, b.Year, b.SerialNo, b.Date,
        b.EntityId, entityName, b.TemplateId, b.HeaderPhrase, b.SignatoryName, b.SignatoryTitle, b.Subject, b.BodyHtml,
        b.Status, b.Amount, b.Currency, b.ExchangeRate, b.AmountInIqd,
        b.Status == BookStatus.Final ? b.QrContent : null, b.GeneratedPdfBlobKey != null, b.ApprovedByUserId, b.ApprovedAt,
        b.CreatedAt, b.UpdatedAt, b.RowVersion is null ? "" : Convert.ToBase64String(b.RowVersion), canApprove, b.BodyJson,
        repliesTo ?? [],
        VerifyUrl(b),
        hiddenReplies,
        b.OutgoingBookTypeId, typeName, b.PrintEntity, b.PrintSubject, b.PageNumbers, b.SignaturePlacement);

    /// <summary>رابط التحقق العامّ — **للمعتمد وحده**، فالمسودّة بلا رمزٍ مطبوع.</summary>
    private string? VerifyUrl(OutgoingBook b)
    {
        if (b.Status != BookStatus.Final || b.OutgoingId <= 0) return null;

        var token = PublicLink.CreateToken(b.OutgoingId, qrOptions.Value.PrivateKeyBase64);
        var baseUrl = qrOptions.Value.PublicBaseUrl.TrimEnd('/');
        return string.IsNullOrWhiteSpace(baseUrl) ? $"/v/{token}" : $"{baseUrl}/v/{token}";
    }
}
