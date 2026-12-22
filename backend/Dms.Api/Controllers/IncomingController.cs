using Dms.Infrastructure.Persistence;
using System.ComponentModel.DataAnnotations;
using Dms.Api.Auth;
using Dms.Api.Dtos;
using Dms.Domain;
using Dms.Infrastructure.Services;
using Dms.Infrastructure.Attachments;
using Dms.Infrastructure.Incoming;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace Dms.Api.Controllers;

[ApiController]
[Authorize]
[RequireModule(AppModule.Incoming)]
[Route("api/[controller]")]
public sealed class IncomingController(
    IIncomingService incomingService,
    IAttachmentService attachmentService) : ControllerBase
{
    [HttpGet]
    public async Task<ActionResult<List<IncomingListItem>>> List(
        [FromQuery] string? search, [FromQuery] string? status, [FromQuery] int? entityId,
        [FromQuery] DateTime? from, [FromQuery] DateTime? to,
        [FromQuery] int? documentTypeId, [FromQuery] int? departmentId,
        [FromQuery] int? receiveMethod, [FromQuery] string? searchIn, CancellationToken ct)
    {
        var q = incomingService.Query().Include(b => b.Entity)
            .Include(b => b.Assignments).ThenInclude(a => a.Department).AsQueryable();

        q = q.SearchText(search, searchIn,
            new("number", b => b.IncomingNumber), new("number", b => b.ExternalNumber),
            new("subject", b => b.Subject), new("entity", b => b.Entity!.Name),
            new("notes", b => b.Notes), new("notes", b => b.Keywords),
            new("date", Date: b => b.ReceivedDate), new("date", Date: b => b.ExternalDate));

        // ⚠️ المؤرشف يُستبعد من القائمة **الافتراضية** فقط — مكانه صار قسم الأرشيف.
        //    ويظهر فور اختيار الحالة «مؤرشف» صراحةً من الفلتر، فلا يضيع على من يبحث عنه.
        //
        // Hint: الاستبعاد هنا في الـController **عمداً لا في `Query()`**: الأخيرة تحكم رؤية
        //       الكتاب في كل مسار — المرفقات وسجل الحركة وعدسة الأرشيف وفكّ الأرشفة نفسه —
        //       فحجبُ المؤرشف فيها كان سيُعطّل هذه المسارات كلها لا القائمة وحدها.
        if (!string.IsNullOrWhiteSpace(status))
        {
            if (!Enum.TryParse<IncomingStatus>(status, ignoreCase: true, out var parsedStatus))
                throw new Dms.Domain.ValidationException("قيمة الحالة غير صحيحة.");
            q = q.Where(b => b.Status == parsedStatus);
        }
        else
        {
            q = q.Where(b => b.Status != IncomingStatus.Archived);
        }

        if (entityId.HasValue)
            q = q.Where(b => b.EntityId == entityId.Value);

        if (from.HasValue)
            q = q.Where(b => b.ReceivedDate >= from.Value);

        if (to.HasValue)
            q = q.Where(b => b.ReceivedDate <= to.Value);

        if (documentTypeId.HasValue)
            q = q.Where(b => b.DocumentTypeId == documentTypeId.Value);

        // الفلترة بالقسم صارت «أي إسناد لهذا القسم» بعد تعدّد الأقسام (ADR-018).
        if (departmentId.HasValue)
            q = q.Where(b => b.Assignments.Any(a => a.DepartmentId == departmentId.Value));

        if (receiveMethod.HasValue)
        {
            if (!Enum.IsDefined(typeof(ReceiveMethod), receiveMethod.Value))
                throw new Dms.Domain.ValidationException("قيمة طريقة الاستلام غير صحيحة.");
            q = q.Where(b => b.ReceiveMethod == (ReceiveMethod)receiveMethod.Value);
        }

        var list = await q.OrderByDescending(b => b.ReceivedDate)
            .Select(b => new IncomingListItem(
                b.IncomingId, b.IncomingNumber, b.ExternalNumber, b.ReceivedDate,
                b.Subject, b.Entity!.Name, b.Status,
                // الأقسام صارت متعدّدة (ADR-018) — تُعرض مجموعةً في عمود واحد.
                b.Assignments.Select(a => a.Department!.Name).ToList(), b.AmountInIqd,
                b.CaseFileId, null))
            .ToListAsync(ct);

        // 🔎 ما وُجد في الملاحظات أو الكلمات المفتاحية أو رقم الجهة — ولا تعرضه القائمة (ADR-067).
        var terms = ArabicSearch.Terms(search);
        if (terms.Count == 0) return Ok(list);
        static string?[] Shown(IncomingListItem r) => [r.IncomingNumber, r.Subject, r.EntityName];
        var ids = list.Where(r => terms.Any(t => !Shown(r).Any(s => ArabicSearch.Fold(s).Contains(t))))
            .Take(200).Select(r => r.IncomingId).ToList();
        if (ids.Count == 0) return Ok(list);
        var hidden = await incomingService.Query().Where(b => ids.Contains(b.IncomingId))
            .Select(b => new { b.IncomingId, b.ExternalNumber, b.Notes, b.Keywords }).ToDictionaryAsync(b => b.IncomingId, ct);
        return Ok(list.Select(r => hidden.TryGetValue(r.IncomingId, out var h)
            ? r with { MatchHint = ArabicSearch.Hint(terms, Shown(r),
                ("رقم كتاب الجهة", h.ExternalNumber), ("الملاحظات", h.Notes), ("الكلمات المفتاحية", h.Keywords)) } : r).ToList());
    }

    [HttpGet("{id:int}")]
    public async Task<ActionResult<IncomingDetail>> Get(int id, CancellationToken ct)
        => Map(await incomingService.GetDetailAsync(id, ct));

    /// <summary>تحويل بيانات العرض إلى عقد الـ API (Hint: الأسماء تُجهَّز في الخدمة).</summary>
    private static IncomingDetail Map(IncomingDetailData d)
    {
        var b = d.Book;
        return new IncomingDetail(
            b.IncomingId, b.CompanyId, b.IncomingNumber, b.Year, b.SerialNo,
            b.ExternalNumber, b.ExternalDate, b.ReceivedDate, b.ReceivedTime,
            b.EntityId, d.EntityName, b.Subject, b.DocumentTypeId, d.DocumentTypeName,
            b.ReceiveMethod, b.ReceivedByUserId, d.ReceivedByUserName,
            b.Status,
            d.Departments.Select(a => new IncomingAssignmentDto(
                a.DepartmentId, a.Name, a.Note, a.AssignedByUserName, a.AssignedAt)).ToList(),
            b.LastAction, b.Keywords, b.Notes,
            b.Amount, b.Currency, b.ExchangeRate, b.AmountInIqd,
            d.Replies.Select(r => new ReplyLinkDto(
                r.OutgoingId, r.Number, r.Date, r.Subject, r.LinkedAt)).ToList(),
            b.CreatedAt,
            d.HiddenReplies);
    }

    [HttpPost]
    public async Task<ActionResult<IncomingDetail>> Create(
        CreateIncomingRequest req,
        [FromHeader(Name = IdempotencyKey.HeaderName)] string? idempotencyKey,
        [FromServices] IIdempotencyService idempotency,
        CancellationToken ct)
    {
        // ⚠️ **مرّةً واحدة لكل مفتاح** (ADR-051) — وإلا سُجّل الواردُ نفسه مرّتين بعد انقطاع.
        var id = await idempotency.ExecuteAsync(idempotencyKey, nameof(IncomingBook), async () =>
            (await incomingService.CreateAsync(new CreateIncomingInput(
                req.CompanyId, req.ExternalNumber, req.ExternalDate, req.ReceivedDate,
                req.ReceivedTime, req.EntityId, req.Subject, req.DocumentTypeId,
                req.ReceiveMethod, req.Keywords, req.Notes,
                req.Amount, req.Currency, req.ExchangeRate), ct)).IncomingId, ct);

        return await Get(id, ct);
    }

    [HttpPut("{id:int}")]
    public async Task<ActionResult<IncomingDetail>> Update(int id, UpdateIncomingRequest req, CancellationToken ct)
    {
        await incomingService.UpdateAsync(id, new UpdateIncomingInput(
            req.ExternalNumber, req.ExternalDate, req.ReceivedDate, req.ReceivedTime,
            req.EntityId, req.Subject, req.DocumentTypeId, req.ReceiveMethod,
            req.Keywords, req.Notes,
            req.Amount, req.Currency, req.ExchangeRate), ct);

        return await Get(id, ct);
    }

    [HttpPost("{id:int}/status")]
    public async Task<ActionResult<IncomingDetail>> ChangeStatus(int id, ChangeStatusRequest req, CancellationToken ct)
    {
        await incomingService.ChangeStatusAsync(id, req.Status, req.Note, ct);
        return await DetailAfterMutationAsync(id, ct);
    }

    [HttpPost("{id:int}/forward")]
    public async Task<ActionResult<IncomingDetail>> Forward(int id, ForwardRequest req, CancellationToken ct)
    {
        var targets = (req.Departments ?? new List<ForwardTargetDto>())
            .Select(t => new ForwardTarget(t.DepartmentId, t.Note)).ToList();
        await incomingService.ForwardAsync(id, targets, req.GeneralNote, ct);
        return await DetailAfterMutationAsync(id, ct);
    }

    /// <summary>
    /// يُعيد تفاصيل الكتاب بعد عملية ناجحة — أو <c>204</c> إن لم يعُد المنفِّذ يراه.
    /// </summary>
    /// <remarks>
    /// ⚠️ كانت هذه العمليات تُنهي بـ<c>return await Get(id, ct)</c>، فإذا **أخرجت العمليةُ
    /// الكتابَ من رؤية المنفِّذ** (إحالة موظف لكتاب قسمه إلى قسم آخر، أو أرشفة) فشلت القراءة
    /// التالية بـ<c>404</c> — **بعد أن كُتب التغيير وحُفظ**. فيرى المستخدم فشلاً لعملية نجحت،
    /// فيُعيدها أو يظنّ بياناته ضاعت. الردّ الصحيح هنا «تمّت، ولم يعُد الكتاب لديك».
    /// </remarks>
    private async Task<ActionResult<IncomingDetail>> DetailAfterMutationAsync(int id, CancellationToken ct)
    {
        try
        {
            return Map(await incomingService.GetDetailAsync(id, ct));
        }
        catch (NotFoundException)
        {
            return NoContent();
        }
    }

    [HttpPost("{id:int}/link/{outgoingId:int}")]
    public async Task<ActionResult<IncomingDetail>> Link(int id, int outgoingId, CancellationToken ct)
    {
        await incomingService.LinkToOutgoingAsync(id, outgoingId, ct);
        return await Get(id, ct);
    }

    /// <summary>فكّ ربط **ردٍّ بعينه** — المعرّف إلزاميّ منذ ADR-045.</summary>
    /// <remarks>
    /// ⚠️ **كان `DELETE /{id}/link` بلا معرّف** لأن الوارد لم يكن يحمل إلا ردّاً واحداً.
    /// وبعد تعدّد الردود صار المسار القديم **غامضاً**: أيَّ ردٍّ يفكّ؟ فحُذف ولم يُترك
    /// يفكّ «الأول» — وفكُّ ردٍّ لم يقصده المستخدم أسوأ من رسالة خطأ.
    /// </remarks>
    [HttpDelete("{id:int}/link/{outgoingId:int}")]
    public async Task<ActionResult<IncomingDetail>> Unlink(int id, int outgoingId, CancellationToken ct)
    {
        await incomingService.UnlinkFromOutgoingAsync(id, outgoingId, ct);
        return await Get(id, ct);
    }

    [HttpDelete("{id:int}")]
    public async Task<IActionResult> Delete(int id, CancellationToken ct)
    {
        await incomingService.SoftDeleteAsync(id, ct);
        return NoContent();
    }

    // ----------------- سجل الحركة -----------------
    [HttpGet("{id:int}/movements")]
    public async Task<ActionResult<List<MovementLogItem>>> GetMovements(int id, CancellationToken ct)
    {
        var movements = await incomingService.GetMovementsAsync(id, ct);
        return movements.Select(m => new MovementLogItem(
            m.Log.MovementId, m.Log.Action, m.Log.Description,
            m.Log.FromDepartment, m.Log.ToDepartment,
            m.PerformedByUserName, m.Log.PerformedAt)).ToList();
    }

    // ----------------- المرفقات -----------------
    [HttpGet("{id:int}/attachments")]
    public async Task<ActionResult<List<AttachmentResponse>>> GetAttachments(int id, CancellationToken ct)
    {
        var atts = await attachmentService.ListAsync(OwnerType.Incoming, id, ct);
        return atts.Select(a => new AttachmentResponse(a.AttachmentId, a.FileName, a.FileType, a.FileSize, a.UploadedAt)).ToList();
    }

    [HttpPost("{id:int}/attachments")]
    public async Task<ActionResult<AttachmentResponse>> UploadAttachment(int id, IFormFile file, CancellationToken ct)
    {
        using var ms = new MemoryStream();
        await file.CopyToAsync(ms, ct);
        var att = await attachmentService.AddAsync(OwnerType.Incoming, id, file.FileName, ms.ToArray(), ct);
        return new AttachmentResponse(att.AttachmentId, att.FileName, att.FileType, att.FileSize, att.UploadedAt);
    }

    [HttpDelete("{id:int}/attachments/{attachmentId:int}")]
    public async Task<IActionResult> DeleteAttachment(int id, int attachmentId, CancellationToken ct)
    {
        await attachmentService.DeleteAsync(attachmentId, ct);
        return NoContent();
    }

    /// <summary>
    /// تنزيل مرفق.
    /// Hint: يتطلب مصادقة كبقية النقاط — التحقق من ملكية المرفق وصلاحية القسم يتم داخل
    /// AttachmentService.GetAsync. (أُزيلت سِمة AllowAnonymous ومعامل token الذي كان يُستقبل ويُهمَل.)
    /// </summary>
    [HttpGet("{id:int}/attachments/{attachmentId:int}/download")]
    public async Task<IActionResult> DownloadAttachment(int id, int attachmentId, bool inline, CancellationToken ct)
    {
        var (meta, content) = await attachmentService.GetAsync(attachmentId, ct);

        // ⚠️ `inline=true` للعرض داخل البرنامج: نُرسل **النوع الحقيقي** وبلا اسم ملف.
        // تمرير اسم الملف يجعل ASP.NET يضع `Content-Disposition: attachment`، فتُعامَل
        // الاستجابة كتنزيل — و**مديرو التحميل (مثل IDM) يختطفون الطلب** حتى حين نجلبه
        // بـXHR للعرض، فيصل العميل بلا ردّ ويظنّها انقطاع شبكة. هذا ما كان يُفشل زر العين
        // لكل المستخدمين بلا استثناء بينما يبدو التنزيل ناجحاً.
        if (inline) return File(content, MimeTypes.For(meta.FileName));

        return File(content, "application/octet-stream", meta.FileName);
    }
}
