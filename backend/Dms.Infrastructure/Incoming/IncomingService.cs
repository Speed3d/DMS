using Dms.Infrastructure.RecycleBin;
using Dms.Domain;
using Dms.Infrastructure.Notifications;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.Incoming;

// ----- مدخلات العمليات -----
public sealed record CreateIncomingInput(
    int? CompanyId,
    string? ExternalNumber,
    DateTime? ExternalDate,
    DateTime ReceivedDate,
    TimeSpan? ReceivedTime,
    int EntityId,
    string Subject,
    int? DocumentTypeId,
    ReceiveMethod ReceiveMethod,
    string? Keywords,
    string? Notes,
    decimal? Amount,
    Currency? Currency,
    decimal? ExchangeRate);

public sealed record UpdateIncomingInput(
    string? ExternalNumber,
    DateTime? ExternalDate,
    DateTime ReceivedDate,
    TimeSpan? ReceivedTime,
    int EntityId,
    string Subject,
    int? DocumentTypeId,
    ReceiveMethod ReceiveMethod,
    string? Keywords,
    string? Notes,
    decimal? Amount,
    Currency? Currency,
    decimal? ExchangeRate);

/// <summary>
/// بيانات عرض الكتاب الوارد مع الأسماء المرتبطة.
/// Hint: تُجهَّز في الخدمة (لا في الـ Controller) ليبقى الأخير مجرّد محوّل إلى DTO.
/// </summary>
public sealed record IncomingDetailData(
    IncomingBook Book,
    string EntityName,
    string? DocumentTypeName,
    string ReceivedByUserName,
    IReadOnlyList<ReplyLinkData> Replies,
    IReadOnlyList<AssignmentData> Departments,
    // عددُ الردود المحجوبة عن الطالب لأنه لا يملك قسم الصادر (G20 — ADR-053).
    int HiddenReplies = 0);

/// <summary>كتابٌ صادرٌ ردَّ على هذا الوارد — للعرض في بطاقة الردود (ADR-045).</summary>
public sealed record ReplyLinkData(int OutgoingId, string? Number, DateTime Date, string Subject, DateTime LinkedAt);

/// <summary>إسناد قسم مع اسمه واسم مَن أحاله (للعرض).</summary>
public sealed record AssignmentData(int DepartmentId, string Name, string? Note, string AssignedByUserName, DateTime AssignedAt);

/// <summary>قسم مُحال إليه مع ملاحظته الخاصة (ADR-018).</summary>
public sealed record ForwardTarget(int DepartmentId, string? Note);

/// <summary>حركة مع اسم منفّذها (Hint: الاسم لا يُخزَّن في السجل بل يُجلب عند العرض).</summary>
public sealed record MovementLogData(MovementLog Log, string PerformedByUserName);

public interface IIncomingService
{
    IQueryable<IncomingBook> Query();
    Task<IncomingBook> GetAsync(int id, CancellationToken ct = default);
    Task<IncomingDetailData> GetDetailAsync(int id, CancellationToken ct = default);
    Task<IncomingBook> CreateAsync(CreateIncomingInput input, CancellationToken ct = default);
    Task<IncomingBook> UpdateAsync(int id, UpdateIncomingInput input, CancellationToken ct = default);
    Task ChangeStatusAsync(int id, IncomingStatus newStatus, string? note, CancellationToken ct = default);
    Task ForwardAsync(int id, IReadOnlyList<ForwardTarget> targets, string? generalNote, CancellationToken ct = default);
    Task LinkToOutgoingAsync(int incomingId, int outgoingId, CancellationToken ct = default);

    /// <summary>فكّ ربط **ردٍّ بعينه** — المعرّف إلزاميّ بعد ADR-045 (الوارد قد يحمل ردوداً).</summary>
    Task UnlinkFromOutgoingAsync(int incomingId, int outgoingId, CancellationToken ct = default);

    /// <summary>ربطُ صادرٍ معتمد بعدّة واردات دفعةً واحدة — يُستعمل عند إنشاء الصادر وتعديله.</summary>
    Task LinkOutgoingToManyAsync(int outgoingId, IReadOnlyList<int> incomingIds, CancellationToken ct = default);
    Task SoftDeleteAsync(int id, CancellationToken ct = default);
    Task<RestoreResult> RestoreDeletedAsync(int id, string reason, CancellationToken ct = default);
    Task<List<MovementLogData>> GetMovementsAsync(int incomingId, CancellationToken ct = default);
}

public sealed class IncomingService(
    AppDbContext db,
    ICurrentUser current,
    INumberingService numbering,
    IAuditService audit,
    INotificationService notifications) : IIncomingService
{
    private const string CounterType = "Incoming";

    public IQueryable<IncomingBook> Query()
    {
        var q = db.IncomingBooks.AsQueryable();
        // الموظف/القارئ يرى ثلاثة أنواع من الكتب:
        //   1) ما استلمه بنفسه.
        //   2) ما أُحيل إلى قسمه — وهذا ما يجعل الإحالة مفيدة: كتاب مُحال لـ«المالية»
        //      يظهر لكل موظفي المالية.
        //   3) **ما أحاله هو بنفسه إلى أي قسم** — ولو لم يكن مستلِمَه ولا من قسم الوجهة.
        // المدير فأعلى يرى كل كتب الشركة (بلا تقييد هنا).
        //
        // ⚠️ البند (3) ليس تزيّناً: قبله كان موظفُ «المالية» الذي يُحيل كتاباً إلى «القانونية»
        //    **يفقد رؤيته للكتاب فور إحالته** إن لم يكن مستلِمَه — فيختفي من قائمته عملٌ
        //    باشره بنفسه ولا يقدر على متابعة مصيره. «مَن أحال يبقى يرى» قاعدةُ متابعةٍ لا
        //    امتياز، ونستند فيها إلى AssignedByUserId المسجَّل على الإسناد نفسه (ADR-018).
        // ⚠️ **صلاحية «يرى كل الوارد»** تتجاوز حدود القسم عمداً (لمدير متابعة أو مدقّق).
        //    قراءة خالصة: الإحالة وتغيير الحالة تبقيان محكومتين بصلاحياتهما.
        //    والعزل بين الشركات لا يُمسّ — الفلتر العام على `CompanyId` نافذ فوق هذا.
        if (current.Role is UserRole.Employee or UserRole.Reader && !current.CanViewAllIncoming)
        {
            var uid = current.UserId;
            var dept = current.DepartmentId;
            q = q.Where(b => b.ReceivedByUserId == uid
                             || (dept != null && b.Assignments.Any(a => a.DepartmentId == dept))
                             || b.Assignments.Any(a => a.AssignedByUserId == uid));
        }
        return q;
    }

    public async Task<IncomingBook> GetAsync(int id, CancellationToken ct = default)
        => await Query()
            .Include(b => b.Entity)
            .FirstOrDefaultAsync(b => b.IncomingId == id, ct)
           ?? throw new NotFoundException("الكتاب الوارد غير موجود أو لا تملك صلاحية رؤيته.");

    public async Task<IncomingDetailData> GetDetailAsync(int id, CancellationToken ct = default)
    {
        var book = await Query()
            .Include(b => b.Entity)
            .Include(b => b.Assignments).ThenInclude(a => a.Department)
            .FirstOrDefaultAsync(b => b.IncomingId == id, ct)
            ?? throw new NotFoundException("الكتاب الوارد غير موجود أو لا تملك صلاحية رؤيته.");

        var docTypeName = book.DocumentTypeId is null
            ? null
            : await db.DocumentTypes.Where(d => d.DocumentTypeId == book.DocumentTypeId)
                .Select(d => d.Name).FirstOrDefaultAsync(ct);

        // أسماء المُحيلين دفعةً واحدة (تفادي N+1)، ثم تُركَّب مع كل إسناد.
        var assignerIds = book.Assignments.Select(a => a.AssignedByUserId).Distinct().ToList();
        var assignerNames = new Dictionary<int, string>();
        foreach (var uid in assignerIds) assignerNames[uid] = await UserNameAsync(uid, ct);

        var departments = book.Assignments
            .OrderBy(a => a.AssignedAt)
            .Select(a => new AssignmentData(
                a.DepartmentId, a.Department?.Name ?? "—", a.Note,
                assignerNames.TryGetValue(a.AssignedByUserId, out var n) ? n : "—", a.AssignedAt))
            .ToList();

        // ⚠️ **الردود باستعلامٍ ثانٍ لا بـ`Include`** (درس ADR-034): `Include` نحو
        //    `OutgoingBooks` المفلتر يولّد `INNER JOIN` — وصادرٌ خرج من الفلتر (محذوفٌ
        //    ناعماً) كان **يحذف صفَّ الربط كلَّه** بدل أن يُفرّغ رقمه.
        var replyLinks = db.BookReplies
            .Where(r => r.IncomingId == id)
            .Join(db.OutgoingBooks, r => r.OutgoingId, o => o.OutgoingId, (r, o) => new { r, o });

        // 🔐 **G20 (ADR-053): رقمُ الصادر وموضوعُه لمن يملك قسم الصادر وحده.** كان يُعرض لكلّ
        //    من يرى الوارد — ومَن لا يملك الصادر يرى الآن **العدد وحده** («المحجوب بالعدد»،
        //    نهج ADR-045). والرؤية داخل القسم كاملة (ADR-030) فلا حاجة لـ`Query()` هنا.
        List<ReplyLinkData> replies = [];
        var hiddenReplies = 0;
        if (current.HasModule(AppModule.Outgoing))
            replies = await replyLinks
                .OrderBy(x => x.r.LinkedAt)
                .Select(x => new ReplyLinkData(x.o.OutgoingId, x.o.Number, x.o.Date, x.o.Subject, x.r.LinkedAt))
                .ToListAsync(ct);
        else
            hiddenReplies = await replyLinks.CountAsync(ct);

        return new IncomingDetailData(
            book,
            book.Entity?.Name ?? "—",
            docTypeName,
            await UserNameAsync(book.ReceivedByUserId, ct),
            replies,
            departments,
            hiddenReplies);
    }

    public async Task<IncomingBook> CreateAsync(CreateIncomingInput input, CancellationToken ct = default)
    {
        RequireRole(UserRole.Employee); // موظف فأعلى
        var companyId = ResolveCompanyId(input.CompanyId);
        await ValidateRefsAsync(companyId, input.EntityId, input.DocumentTypeId, ct);
        ValidateRequired(input.Subject);

        var amountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);
        var year = input.ReceivedDate.Year;

        // وحدة قابلة لإعادة المحاولة لمعاملة الترقيم
        var strategy = db.Database.CreateExecutionStrategy();
        IncomingBook book = null!;

        await strategy.ExecuteAsync(async () =>
        {
            await using var tx = await db.Database.BeginTransactionAsync(ct);
            var serial = await numbering.NextSerialAsync(companyId, year, CounterType, ct);
            var company = await db.Companies.FindAsync(new object[] { companyId }, ct);

            book = new IncomingBook
            {
                CompanyId = companyId,
                Year = year,
                SerialNo = serial,
                IncomingNumber = $"{company!.Prefix}-IN-{year}-{serial:D5}",
                ExternalNumber = input.ExternalNumber?.Trim(),
                ExternalDate = input.ExternalDate,
                ReceivedDate = input.ReceivedDate,
                ReceivedTime = input.ReceivedTime,
                EntityId = input.EntityId,
                Subject = input.Subject.Trim(),
                DocumentTypeId = input.DocumentTypeId,
                ReceiveMethod = input.ReceiveMethod,
                Keywords = input.Keywords?.Trim(),
                Notes = input.Notes?.Trim(),
                Amount = input.Amount,
                Currency = input.Currency,
                ExchangeRate = input.ExchangeRate,
                AmountInIqd = amountInIqd,
                Status = IncomingStatus.New,
                ReceivedByUserId = current.UserId!.Value,
                CreatedByUserId = current.UserId!.Value,
                CreatedAt = DateTime.UtcNow,
                LastAction = "تم التسجيل"
            };

            db.IncomingBooks.Add(book);
            
            var log = new MovementLog
            {
                CompanyId = companyId,
                IncomingBook = book,
                Action = "Registered",
                Description = $"تم تسجيل الكتاب الوارد رقم {book.IncomingNumber}",
                PerformedByUserId = current.UserId.Value,
                PerformedAt = DateTime.UtcNow
            };
            db.MovementLogs.Add(log);

            audit.Add("Create", nameof(IncomingBook), null, $"تسجيل وارد: {book.Subject}", companyId);
            await db.SaveChangesAsync(ct);
            await tx.CommitAsync(ct);
        });

        return book;
    }

    public async Task<IncomingBook> UpdateAsync(int id, UpdateIncomingInput input, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        EnsureEditable(book);

        await ValidateRefsAsync(book.CompanyId, input.EntityId, input.DocumentTypeId, ct);
        ValidateRequired(input.Subject);

        book.ExternalNumber = input.ExternalNumber?.Trim();
        book.ExternalDate = input.ExternalDate;
        book.ReceivedDate = input.ReceivedDate;
        book.ReceivedTime = input.ReceivedTime;
        book.EntityId = input.EntityId;
        book.Subject = input.Subject.Trim();
        book.DocumentTypeId = input.DocumentTypeId;
        book.ReceiveMethod = input.ReceiveMethod;
        book.Keywords = input.Keywords?.Trim();
        book.Notes = input.Notes?.Trim();
        book.Amount = input.Amount;
        book.Currency = input.Currency;
        book.ExchangeRate = input.ExchangeRate;
        book.AmountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);
        book.UpdatedAt = DateTime.UtcNow;

        var log = new MovementLog
        {
            CompanyId = book.CompanyId,
            IncomingId = book.IncomingId,
            Action = "Updated",
            Description = "تم تعديل بيانات الكتاب",
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow
        };
        db.MovementLogs.Add(log);

        audit.Add("Update", nameof(IncomingBook), id.ToString(), "تعديل وارد", book.CompanyId);
        await db.SaveChangesAsync(ct);
        return book;
    }

    public async Task ChangeStatusAsync(int id, IncomingStatus newStatus, string? note, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        var oldStatus = book.Status;

        IncomingWorkflow.EnsureTransitionAllowed(oldStatus, newStatus);  // مصفوفة الانتقالات (منطق المجال)
        EnsureStatusChangePermission(oldStatus, newStatus);               // صلاحية الدور

        // Hint: الانتقال لـ«تم الرد» يتم تلقائياً عند الربط بصادر؛ فإن تمّ يدوياً (ردّ ورقي خارج النظام)
        // تصبح الملاحظة إلزامية لتوثيق سبب الرد.
        // ⚠️ **كان `book.ReplyOutgoingId is null`** قبل ADR-045 — والسؤال الآن «هل ثمّة أيُّ ردّ؟»
        //    لا «هل ثمّة ردٌّ واحد؟». وبلا هذا التحويل يصير وضعُ «تم الرد» يدوياً **بلا ملاحظة**
        //    ممكناً لكتابٍ بلا ردٍّ إطلاقاً، فينهار الحارس من حيث لا يُقصد.
        if (newStatus == IncomingStatus.Replied
            && !await db.BookReplies.AnyAsync(r => r.IncomingId == id, ct)
            && string.IsNullOrWhiteSpace(note))
            throw new ValidationException("يجب إدخال ملاحظة عند تغيير الحالة إلى (تم الرد) يدوياً بدون ربط بكتاب صادر.");

        // ⚠️ **فكّ الأرشفة يتطلّب سبباً إلزامياً.** الأرشفة تُغلق باب التعديل على السجل الرسمي،
        //    وفكّها يفتحه من جديد — فالسبب ليس تزيّناً بل الأثر الوحيد الذي يشرح لاحقاً
        //    **لماذا** خرج كتابٌ من الأرشيف ومن أذِن بذلك. بدونه يصير الفكّ عمليةً بلا ذاكرة.
        if (oldStatus == IncomingStatus.Archived && string.IsNullOrWhiteSpace(note))
            throw new ValidationException("يجب إدخال سبب فكّ الأرشفة — يُسجَّل في سجل الحركة والتدقيق.");

        book.Status = newStatus;
        book.LastAction = $"تغيير الحالة إلى {ArabicName(newStatus)}";
        book.UpdatedAt = DateTime.UtcNow;

        var description = $"تغيير الحالة من ({ArabicName(oldStatus)}) إلى ({ArabicName(newStatus)})";
        if (!string.IsNullOrWhiteSpace(note)) description += $". ملاحظة: {note.Trim()}";

        var log = new MovementLog
        {
            CompanyId = book.CompanyId,
            IncomingId = book.IncomingId,
            Action = "StatusChanged",
            Description = description,
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow
        };
        db.MovementLogs.Add(log);

        audit.Add("ChangeStatus", nameof(IncomingBook), id.ToString(), newStatus.ToString(), book.CompanyId);
        await db.SaveChangesAsync(ct);
    }

    /// <summary>إحالة الكتاب إلى **قسم واحد أو أكثر** معاً، بملاحظة لكل قسم وملاحظة عامة (ADR-018).</summary>
    /// <remarks>
    /// الإحالة **تراكمية**: تُضيف أقساماً ولا تُزيح الموجود (قرار المالك) — لأن الإزاحة الضمنية
    /// تُفقد قسماً كتابَه بلا أن يقصد أحد. وإعادة الإحالة لقسم موجود **تُحدّث ملاحظته** ولا تُكرّره.
    /// </remarks>
    public async Task ForwardAsync(int id, IReadOnlyList<ForwardTarget> targets, string? generalNote, CancellationToken ct = default)
    {
        // القارئ لا يُحيل: دوره اطّلاع لا معالجة.
        if (current.Role is UserRole.Reader)
            throw new ForbiddenException("القارئ لا يملك صلاحية إحالة الكتب.");

        if (targets is null || targets.Count == 0)
            throw new ValidationException("اختر قسماً واحداً على الأقل للإحالة إليه.");

        var book = await db.IncomingBooks.Include(b => b.Assignments)
                       .FirstOrDefaultAsync(b => b.IncomingId == id, ct) is { } found
                       && (await Query().AnyAsync(b => b.IncomingId == id, ct))
                   ? found
                   : throw new NotFoundException("الكتاب الوارد غير موجود أو لا تملك صلاحية رؤيته.");

        // Hint: الإحالة إجراء تشغيلي على كتاب قيد المعالجة — لا تُقبل على مغلق أو مؤرشف.
        if (!IncomingWorkflow.IsOperable(book.Status))
            throw new ValidationException(
                $"لا يمكن إحالة كتاب في حالة ({ArabicName(book.Status)}) — الإحالة متاحة للكتب (جديد) أو (قيد المراجعة) فقط.");

        var wantedIds = targets.Select(t => t.DepartmentId).Distinct().ToList();
        var depts = await db.Departments
            .Where(d => wantedIds.Contains(d.DepartmentId) && d.CompanyId == book.CompanyId)
            .ToListAsync(ct);

        // نتحقّق من **كل** الأقسام قبل تعديل أي شيء — إحالة نصفية أسوأ من رفض كامل.
        foreach (var wanted in wantedIds)
        {
            var d = depts.FirstOrDefault(x => x.DepartmentId == wanted)
                    ?? throw new ValidationException("أحد الأقسام المحدّدة غير موجود في هذه الشركة.");
            if (!d.IsActive)
                throw new ValidationException($"القسم «{d.Name}» معطّل — لا يمكن الإحالة إليه.");
        }

        var now = DateTime.UtcNow;
        var uid = current.UserId!.Value;
        var added = new List<string>();
        var general = generalNote?.Trim();

        foreach (var t in targets)
        {
            var dept = depts.First(d => d.DepartmentId == t.DepartmentId);
            var note = string.IsNullOrWhiteSpace(t.Note) ? null : t.Note!.Trim();

            var existing = book.Assignments.FirstOrDefault(a => a.DepartmentId == dept.DepartmentId);
            if (existing is not null)
            {
                existing.Note = note ?? existing.Note;   // إعادة إحالة = تحديث توجيه، لا تكرار
                existing.AssignedByUserId = uid;
                existing.AssignedAt = now;
            }
            else
            {
                book.Assignments.Add(new IncomingAssignment
                {
                    DepartmentId = dept.DepartmentId,
                    Note = note,
                    AssignedByUserId = uid,
                    AssignedAt = now,
                });
            }
            added.Add(dept.Name);

            // سطر سجلّ **لكل قسم**: من يقرأ المسار يحتاج توجيه كل قسم على حدة.
            var parts = new List<string> { $"أُحيل إلى ({dept.Name})" };
            if (note is not null) parts.Add($"ملاحظة القسم: {note}");
            if (!string.IsNullOrWhiteSpace(general)) parts.Add($"ملاحظة عامة: {general}");

            db.MovementLogs.Add(new MovementLog
            {
                CompanyId = book.CompanyId,
                IncomingId = book.IncomingId,
                Action = "Forwarded",
                Description = string.Join(". ", parts),
                ToDepartment = dept.Name,
                PerformedByUserId = uid,
                PerformedAt = now,
            });
        }

        if (book.Status == IncomingStatus.New)
            book.Status = IncomingStatus.InReview;  // الإحالة تنقل الجديد تلقائياً لقيد المراجعة
        book.LastAction = $"محال إلى {string.Join("، ", added)}";
        book.UpdatedAt = now;

        // 🔔 **إشعارُ الإحالة** (الدفعة ٤): يصل **كلَّ موظفي القسم المُحال إليه** — وهو أقوى
        //    إشعارٍ عمليّ لأن الإحالة تعني «عليك عمل».
        // ⚠️ **قبل `SaveChanges`**: `SendManyAsync` يُضيف ولا يحفظ (الحفظ على المُستدعي).
        // ⚠️ **ولا يُشعَر المُحيل نفسه** — الخدمة تُسقط الفاعل من المستلِمين.
        foreach (var t in targets.DistinctBy(x => x.DepartmentId))
        {
            var members = await notifications.DepartmentMembersAsync(book.CompanyId, t.DepartmentId, ct);
            if (members.Count == 0) continue;

            await notifications.SendManyAsync(members, new NotificationInput(
                RecipientUserId: 0,
                CompanyId: book.CompanyId,
                Title: "أُحيل إليك كتاب وارد",
                Body: book.Subject,
                Category: NotificationKeys.IncomingCategory,
                EntityType: nameof(IncomingBook),
                EntityId: book.IncomingId,
                Priority: NotificationPriority.Normal,
                DedupKey: NotificationKeys.IncomingForwarded(book.IncomingId, t.DepartmentId)), ct);
        }

        audit.Add("Forward", nameof(IncomingBook), id.ToString(), string.Join("، ", added), book.CompanyId);
        await db.SaveChangesAsync(ct);
    }
    /// <inheritdoc/>
    /// <remarks>
    /// 🔴 **سقط حارسا «واحدٌ لواحد» هنا (ADR-045).** كانا يردّان 409 على ربطٍ ثانٍ من أيّ
    /// جهة، وقد كسرهما العمل الفعليّ: صادرٌ واحد يُجيب ثلاثة واردات، وواردٌ يُجاب بردٍّ
    /// أوّليّ ثم نهائيّ. والباقي من الحرّاس **أضيق لا أوسع**: الزوج نفسه لا يُربط مرّتين.
    /// </remarks>
    public async Task LinkToOutgoingAsync(int incomingId, int outgoingId, CancellationToken ct = default)
    {
        // Hint: الربط ينقل الكتاب إلى «تم الرد» — فهو قرار إداري بصلاحية المدير فأعلى،
        // وإلا صار طريقاً للالتفاف على قيد الموظف (جديد ← قيد المراجعة فقط) في تغيير الحالة.
        RequireRole(UserRole.Manager);

        var incoming = await GetAsync(incomingId, ct);
        var outgoing = await LoadLinkableOutgoingAsync(outgoingId, incoming.CompanyId, ct);

        await LinkCoreAsync(incoming, outgoing, ct);
        await db.SaveChangesAsync(ct);
    }

    /// <inheritdoc/>
    /// <remarks>
    /// ⚠️ **الصلاحية هنا صلاحيةُ الصادر لا الوارد**: الرابط يُنشأ لحظةَ إنشاء الكتاب الصادر
    /// أو تعديله، ومَن يعتمد صادراً هو مَن يقرّر على ماذا يردّ. والحارس أن كل واردٍ يمرّ
    /// بـ<see cref="Query"/> — فلا يُربط ما لا يُرى.
    /// </remarks>
    public async Task LinkOutgoingToManyAsync(int outgoingId, IReadOnlyList<int> incomingIds, CancellationToken ct = default)
    {
        if (incomingIds is null || incomingIds.Count == 0) return;

        RequireRole(UserRole.Manager);

        foreach (var incomingId in incomingIds.Distinct())
        {
            var incoming = await GetAsync(incomingId, ct);
            var outgoing = await LoadLinkableOutgoingAsync(outgoingId, incoming.CompanyId, ct);

            // ⚠️ **المربوط سلفاً يُتخطّى بصمت** لا يرمي: هذه دالّة «اجعل الحالة كذا» تُنادى
            //    عند كل حفظٍ للصادر، فرميُها على ما هو مربوطٌ أصلاً يُفشل حفظاً سليماً.
            if (await db.BookReplies.AnyAsync(r => r.IncomingId == incoming.IncomingId && r.OutgoingId == outgoingId, ct))
                continue;

            await LinkCoreAsync(incoming, outgoing, ct);
        }

        await db.SaveChangesAsync(ct);
    }

    public async Task UnlinkFromOutgoingAsync(int incomingId, int outgoingId, CancellationToken ct = default)
    {
        // Hint: فك الربط يُرجع الكتاب من «تم الرد» — نفس صلاحية الربط.
        RequireRole(UserRole.Manager);

        var incoming = await GetAsync(incomingId, ct);

        // Hint: الكتاب المؤرشف سجل رسمي مغلق — لا يُعدَّل ارتباطه.
        // ⚠️ **وقرارُ «المؤرشف يُضمّ لمعاملة» لا يشمل هذا**: الضمّ إشارةٌ لا تمسّ حالةً،
        //    وفكُّ الردّ **يُغيّر حالة السجلّ الرسميّ**.
        if (incoming.Status == IncomingStatus.Archived)
            throw new ValidationException("لا يمكن فك ارتباط كتاب مؤرشف.");

        var link = await db.BookReplies
                       .FirstOrDefaultAsync(r => r.IncomingId == incomingId && r.OutgoingId == outgoingId, ct)
                   ?? throw new ValidationException("هذا الكتاب الصادر غير مرتبط بالكتاب الوارد.");

        db.BookReplies.Remove(link);

        var outgoing = await db.OutgoingBooks
            .FirstOrDefaultAsync(o => o.OutgoingId == outgoingId, ct);

        await ApplyStatusAfterUnlinkAsync(incoming, outgoingId, ct);

        // 🔐 **بلا رقم الصادر (G20 — ADR-053)**: «آخر إجراء» وسجلُّ الحركة يقرؤهما كلُّ من يرى
        //    الوارد — ومنهم من لا يملك قسم الصادر. والرقم يبقى في سجلّ التدقيق وحده.
        incoming.LastAction = "تم فك الارتباط من كتابٍ صادر";
        incoming.UpdatedAt = DateTime.UtcNow;

        db.MovementLogs.Add(new MovementLog
        {
            CompanyId = incoming.CompanyId,
            IncomingId = incoming.IncomingId,
            Action = "UnlinkedFromOutgoing",
            Description = "تم فك ربط الكتاب من كتابٍ صادر",
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow
        });
        // 📜 **وفي سجلّ الصادر أيضاً** (ADR-056) — الحركة تخصّ الكتابين. والوصف محايد، ورقمُ الوارد
        //    يُعرض لمن يراه وحده (من `RelatedIncomingId`).
        if (outgoing is not null)
            db.OutgoingMovements.Add(new OutgoingMovement
            {
                CompanyId = outgoing.CompanyId,
                OutgoingId = outgoing.OutgoingId,
                Action = OutgoingActions.UnlinkedIncoming,
                Description = "فُكّ ربطُه بكتابٍ وارد",
                RelatedIncomingId = incoming.IncomingId,
                PerformedByUserId = current.UserId!.Value,
                PerformedAt = DateTime.UtcNow
            });

        audit.Add("Unlink", nameof(IncomingBook), incomingId.ToString(),
            outgoing?.Number is { } num ? $"Unlinked from {num}" : null, incoming.CompanyId);
        await db.SaveChangesAsync(ct);
    }

    // ─────────────────────────── مساعدات الربط ───────────────────────────

    /// <summary>يجلب الصادر ويتحقّق من صلاحيته للربط — **مصدرٌ واحد لحرّاس الصادر**.</summary>
    private async Task<OutgoingBook> LoadLinkableOutgoingAsync(int outgoingId, int companyId, CancellationToken ct)
    {
        var outgoing = await db.OutgoingBooks.FirstOrDefaultAsync(b => b.OutgoingId == outgoingId, ct)
            ?? throw new NotFoundException("الكتاب الصادر غير موجود.");

        // 🔴 **فحصٌ صريح للشركة لا اتّكالاً على الفلتر العام**: السوبر أدمن بلا شركة فعّالة
        //    يُعطّل الفلتر كلَّه (`AppDbContext` المُنشئ)، فيصير ربطُ كتابَي شركتين ممكناً.
        if (outgoing.CompanyId != companyId)
            throw new ValidationException("لا يمكن ربط كتب من شركات مختلفة.");

        if (outgoing.Status != BookStatus.Final)
            throw new ValidationException("يمكن الربط فقط مع الكتب الصادرة المعتمدة.");

        return outgoing;
    }

    /// <summary>ينشئ الرابط ويرفع الحالة ويكتب السجلّ — **بلا حفظ** (المُستدعي يحفظ).</summary>
    private async Task LinkCoreAsync(IncomingBook incoming, OutgoingBook outgoing, CancellationToken ct)
    {
        // 🔴 **قاعدةٌ ثانية لا توسيعٌ لـIsOperable**: تلك تحرس الإحالة أيضاً، وتوسيعُها
        //    لقبول «تم الرد» كان يفتح الإحالة على كتابٍ مُجابٍ عنه — قاعدةٌ لم تتغيّر.
        if (!BookReplyRules.CanLink(incoming.Status))
            throw new ValidationException(
                $"لا يمكن ربط كتاب في حالة ({ArabicName(incoming.Status)}) بكتاب صادر — الربط متاح للكتب (جديد) أو (قيد المراجعة) أو (تم الرد).");

        // ⚠️ **فحصُ وجودٍ يعطي 409 عربية**؛ والفهرس الفريد حارسُ التسابق فوقه. وبلا هذا
        //    الفحص يخرج `DbUpdateException` خاماً إلى المستخدم (500 بلا معنى).
        if (await db.BookReplies.AnyAsync(
                r => r.IncomingId == incoming.IncomingId && r.OutgoingId == outgoing.OutgoingId, ct))
            throw new ConflictException("هذا الكتاب الصادر مرتبط بهذا الوارد أصلاً.");

        db.BookReplies.Add(new BookReply
        {
            IncomingId = incoming.IncomingId,
            OutgoingId = outgoing.OutgoingId,
            CompanyId = incoming.CompanyId,
            LinkedByUserId = current.UserId,
            LinkedAt = DateTime.UtcNow
        });

        incoming.Status = IncomingStatus.Replied;   // الربط بصادر معتمد = ردّ رسمي
        // 🔐 **النصوص الثلاثة بلا رقم الصادر (G20 — ADR-053)** — كان «آخر إجراء» يحمله لكل من
        //    يرى الوارد، فيُفشي ما حجبته `replies`. كشفه `gaps-e2e` بمطابقة الردّ الخامّ كلِّه.
        //    والرقم لمن يملك قسم الصادر في بطاقة الردود، وفي سجلّ التدقيق (`Linked to …`).
        incoming.LastAction = "تم الرد بكتابٍ صادر";
        incoming.UpdatedAt = DateTime.UtcNow;

        db.MovementLogs.Add(new MovementLog
        {
            CompanyId = incoming.CompanyId,
            IncomingId = incoming.IncomingId,
            Action = "LinkedToOutgoing",
            Description = "تم ربط الكتاب بردٍّ صادر",
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow
        });
        // 📜 **وفي سجلّ الصادر أيضاً** (ADR-056) — «رُبط ردّاً على كتابٍ وارد»، والرقم لمن يرى الوارد وحده.
        db.OutgoingMovements.Add(new OutgoingMovement
        {
            CompanyId = outgoing.CompanyId,
            OutgoingId = outgoing.OutgoingId,
            Action = OutgoingActions.LinkedIncoming,
            Description = "رُبط ردّاً على كتابٍ وارد",
            RelatedIncomingId = incoming.IncomingId,
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow
        });

        audit.Add("Link", nameof(IncomingBook), incoming.IncomingId.ToString(),
            $"Linked to {outgoing.Number}", incoming.CompanyId);

        // 🔔 **إشعارُ الردّ** (الدفعة ٤): يصل **مَن سجّل الوارد** — فهو مَن ينتظر مصيره.
        // ⚠️ **والصادر في المفتاح**: الوارد يُجاب بردٍّ أوّليّ ثم نهائيّ، وهما خبران مختلفان.
        await notifications.SendAsync(new NotificationInput(
            RecipientUserId: incoming.ReceivedByUserId,
            CompanyId: incoming.CompanyId,
            Title: "صدر ردٌّ على كتابٍ استلمتَه",
            // ⚠️ **يصل مَن سجّل الوارد** — وقد لا يملك قسم الصادر، فلا رقمَ في النصّ.
            Body: $"{incoming.Subject} — صدر بشأنه ردٌّ رسميّ",
            Category: NotificationKeys.IncomingCategory,
            EntityType: nameof(IncomingBook),
            EntityId: incoming.IncomingId,
            Priority: NotificationPriority.Normal,
            DedupKey: NotificationKeys.IncomingReplied(incoming.IncomingId, outgoing.OutgoingId)), ct);
    }

    /// <summary>
    /// يطبّق <see cref="BookReplyRules.StatusAfterUnlink"/> — **بجمع مدخلاته من القاعدة**.
    /// </summary>
    /// <remarks>
    /// ⚠️ **`becameRepliedByLink` يُشتقّ من سجلّ الحركة** لا من عمود: آخرُ سطرٍ يمسّ الحالة
    /// إمّا `LinkedToOutgoing` (فالربط رفعها) أو `StatusChanged` (فإنسانٌ رفعها بملاحظة).
    /// والفرق يحسم هل يجوز إنزالها — ولولاه لمُحي توثيق «ردٍّ ورقيّ خارج النظام».
    /// </remarks>
    private async Task ApplyStatusAfterUnlinkAsync(IncomingBook incoming, int removedOutgoingId, CancellationToken ct)
    {
        var remaining = await db.BookReplies
            .CountAsync(r => r.IncomingId == incoming.IncomingId && r.OutgoingId != removedOutgoingId, ct);

        var hasAssignments = await db.IncomingBooks
            .Where(b => b.IncomingId == incoming.IncomingId)
            .SelectMany(b => b.Assignments)
            .AnyAsync(ct);

        var lastStatusAction = await db.MovementLogs
            .Where(m => m.IncomingId == incoming.IncomingId
                        && (m.Action == "LinkedToOutgoing" || m.Action == "StatusChanged"))
            .OrderByDescending(m => m.PerformedAt).ThenByDescending(m => m.MovementId)
            .Select(m => m.Action)
            .FirstOrDefaultAsync(ct);

        incoming.Status = BookReplyRules.StatusAfterUnlink(
            incoming.Status,
            remaining,
            hasAssignments,
            becameRepliedByLink: lastStatusAction == "LinkedToOutgoing");
    }

    public async Task SoftDeleteAsync(int id, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        
        if (book.Status == IncomingStatus.Archived && current.Role != UserRole.SuperAdmin)
        {
            throw new ForbiddenException("فقط السوبر أدمن يمكنه حذف الكتب المؤرشفة.");
        }

        if (book.Status != IncomingStatus.New)
            RequireRole(UserRole.Manager); // المدير فأعلى للكتب قيد المعالجة

        // 🔴 **تُحذف روابط الردّ حذفاً فعلياً لا ناعماً** (ADR-045): `BookReply` جدولُ ربطٍ
        //    بلا حذفٍ ناعم، وصفٌّ يشير إلى كتابٍ محذوف **يختفي من كل استعلام** (الملاحة
        //    الإلزامية نحو جدولٍ مفلتر) — فيبقى الطرف الآخر «تم الرد» بردٍّ لا يُرى،
        //    و«فكّ الربط» يقول «غير مرتبط»: طريقٌ مسدودٌ صامت.
        var links = await db.BookReplies.Where(r => r.IncomingId == id).ToListAsync(ct);
        book.DeletedReplyLinks = RecycleBinRules.PackLinks(links.Select(l => l.OutgoingId));   // لتعود مع الاستعادة (ADR-068)
        db.BookReplies.RemoveRange(links);

        book.IsDeleted = true;
        book.DeletedByUserId = current.UserId;
        book.DeletedAt = DateTime.UtcNow;
        
        audit.Add("Delete", nameof(IncomingBook), id.ToString(), "حذف ناعم", book.CompanyId);
        await db.SaveChangesAsync(ct);
    }

    /// <summary>استعادة واردٍ من سلة المحذوفات (ADR-068) — رقمُه لا يُعاد استعماله فيعود به دائماً.</summary>
    public async Task<RestoreResult> RestoreDeletedAsync(int id, string reason, CancellationToken ct = default)
    {
        var companyId = current.ActiveCompanyId ?? throw new ValidationException("اختر الشركة أولاً.");
        var book = await db.IncomingBooks.IgnoreQueryFilters()
                       .FirstOrDefaultAsync(b => b.IncomingId == id && b.CompanyId == companyId && b.IsDeleted, ct)
                   ?? throw new NotFoundException("الكتاب غير موجود في سلة المحذوفات.");
        if (RecycleBinRules.IncomingBlocker(book.Status, current.Role!.Value) is { } why) throw new ForbiddenException(why);

        var links = RecycleBinRules.UnpackLinks(book.DeletedReplyLinks);
        book.IsDeleted = false;
        book.DeletedByUserId = null;
        book.DeletedAt = null;
        book.DeletedReplyLinks = null;
        if (book.CaseFileId is { } cf && !await db.CaseFiles.AnyAsync(c => c.CaseFileId == cf, ct))
            book.CaseFileId = null;   // طُويت معاملتُه أو دُمجت أثناء غيابه

        // المعتمد الحيّ وحده: صادرٌ عاد مسودّةً لم يعُد ردّاً.
        var alive = links.Count == 0 ? [] : await db.OutgoingBooks
            .Where(o => links.Contains(o.OutgoingId) && o.Status == BookStatus.Final).Select(o => o.OutgoingId).ToListAsync(ct);
        foreach (var o in alive)
            db.BookReplies.Add(new BookReply
            {
                IncomingId = id, OutgoingId = o, CompanyId = companyId, LinkedByUserId = current.UserId, LinkedAt = DateTime.UtcNow,
            });

        db.MovementLogs.Add(new MovementLog
        {
            CompanyId = companyId, IncomingId = id, Action = "Restored",
            Description = $"استُعيد من سلة المحذوفات — {reason}",
            PerformedByUserId = current.UserId!.Value, PerformedAt = DateTime.UtcNow,
        });
        audit.Add("RestoreDeleted", nameof(IncomingBook), id.ToString(), $"{book.IncomingNumber} · السبب: {reason}", companyId);
        try { await db.SaveChangesAsync(ct); }
        catch (DbUpdateException e) when (e is DbUpdateConcurrencyException || e.InnerException is Microsoft.Data.SqlClient.SqlException { Number: 2601 or 2627 })
        { throw new ConflictException("استعاد غيرُك هذا الكتاب للتوّ."); }
        return new RestoreResult(book.IncomingNumber, true,
            $"عاد الكتاب {book.IncomingNumber} إلى الوارد." + (alive.Count > 0 ? $" وعاد ربطه بـ{alive.Count} صادر." : ""));
    }

    public async Task<List<MovementLogData>> GetMovementsAsync(int incomingId, CancellationToken ct = default)
    {
        // سجل الحركة يراه **كل من يستطيع إحالة الكتاب** (قرار المالك): من يقرّر الوجهة
        // التالية يحتاج أن يعرف أين مرّ الكتاب وما كُتب في ملاحظات الإحالات السابقة.
        // القارئ مستثنى لأنه لا يُحيل أصلاً — انظر EnsureCanForward.
        if (current.Role is UserRole.Reader)
            throw new ForbiddenException("لا تملك صلاحية رؤية سجل الحركة.");

        _ = await GetAsync(incomingId, ct); // تحقّق أمني: الكتاب ضمن شركة المستخدم ورؤيته

        var logs = await db.MovementLogs
            .Where(m => m.IncomingId == incomingId)
            .OrderBy(m => m.PerformedAt)
            .ToListAsync(ct);

        // Hint: جلب الأسماء دفعة واحدة بدل استعلام لكل حركة (تفادي N+1).
        // التجاوز المقصود للفلتر مشروح في UserNameAsync.
        var userIds = logs.Select(l => l.PerformedByUserId).Distinct().ToList();
        var names = await db.Users.IgnoreQueryFilters()
            .Where(u => userIds.Contains(u.UserId))
            .ToDictionaryAsync(u => u.UserId, u => u.FullName, ct);

        return logs
            .Select(l => new MovementLogData(l, names.TryGetValue(l.PerformedByUserId, out var n) ? n : "—"))
            .ToList();
    }

    // --- الوظائف المساعدة ----------------

    /// <summary>الاسم العربي للحالة (Hint: اختصار لـ IncomingWorkflow.ArabicName داخل هذا الملف).</summary>
    private static string ArabicName(IncomingStatus status) => IncomingWorkflow.ArabicName(status);

    /// <summary>
    /// اسم المستخدم للعرض.
    /// Hint: تجاوز مقصود لفلتر الشركة على المستخدمين — السوبر أدمن بلا CompanyId فيختفي اسمه
    /// وقت وجود شركة فعّالة. لا يُكشف سوى الاسم لمستخدم نفّذ إجراءً على كتاب يراه الطالب أصلاً.
    /// شرطة عند تعذّر الجلب: لا نُفشل عرض الكتاب بسبب اسم.
    /// </summary>
    private async Task<string> UserNameAsync(int userId, CancellationToken ct) =>
        await db.Users.IgnoreQueryFilters()
            .Where(u => u.UserId == userId)
            .Select(u => u.FullName)
            .FirstOrDefaultAsync(ct) ?? "—";

    /// <summary>
    /// صلاحية تعديل بيانات الكتاب.
    /// Hint: المؤرشف سجل نهائي لا يُعدَّل مطلقاً · المدير فأعلى يصحّح البيانات في بقية الحالات
    /// (الأخطاء تُكتشف غالباً بعد الإحالة) · الموظف يعدّل كتابه ما دام في حالة (جديد).
    /// </summary>
    private void EnsureEditable(IncomingBook book)
    {
        if (book.Status == IncomingStatus.Archived)
            throw new ValidationException("لا يمكن تعديل كتاب مؤرشف — الأرشفة نهائية.");

        var role = RequireAnyRole();
        if ((int)role <= (int)UserRole.Manager) return;   // المدير فأعلى

        if (book.Status != IncomingStatus.New)
            throw new ForbiddenException(
                $"صلاحيتك تسمح بالتعديل في حالة (جديد) فقط — الكتاب حالياً ({ArabicName(book.Status)}).");

        if (book.CreatedByUserId != current.UserId)
            throw new ForbiddenException("لا تملك صلاحية تعديل كتاب أنشأه غيرك.");
    }

    /// <summary>
    /// صلاحية الدور في تغيير الحالة.
    /// Hint: الأرشفة للمدير فأعلى دائماً. الموظف/القارئ يقتصر على «جديد ← قيد المراجعة»،
    ///       إلا من مُنح صلاحية CanManageIncoming فيستطيع كل الانتقالات عدا الأرشفة (نمط CanApprove للصادر).
    /// </summary>
    private void EnsureStatusChangePermission(IncomingStatus from, IncomingStatus to)
    {
        // الأرشفة **وفكّها** كلاهما للمدير فأعلى — والفكّ يفتح قفل التعديل على السجل
        // الرسمي، فلا يُترك لصلاحية «إدارة الوارد» التي تُمنح للموظفين.
        if (to == IncomingStatus.Archived || from == IncomingStatus.Archived)
        {
            RequireRole(UserRole.Manager);
            return;
        }

        var role = RequireAnyRole();
        if (role is UserRole.Employee or UserRole.Reader
            && !current.CanManageIncoming
            && !(from == IncomingStatus.New && to == IncomingStatus.InReview))
            throw new ForbiddenException(
                "صلاحيتك تسمح فقط بتحويل الكتاب (جديد) إلى (قيد المراجعة). لإدارة بقية الحالات تحتاج صلاحية «إدارة الوارد».");
    }

    private int ResolveCompanyId(int? requested)
    {
        if (current.ActiveCompanyId is not null) return current.ActiveCompanyId.Value;
        if (current.IsSuperAdmin && requested is not null) return requested.Value;
        throw new ValidationException("تعذّر تحديد الشركة. حدّد الشركة الفعّالة.");
    }

    private async Task ValidateRefsAsync(int companyId, int entityId, int? docTypeId, CancellationToken ct)
    {
        if (!await db.Entities.AnyAsync(e => e.EntityId == entityId && e.CompanyId == companyId, ct))
            throw new ValidationException("الجهة غير موجودة في هذه الشركة.");
            
        if (docTypeId.HasValue && !await db.DocumentTypes.AnyAsync(d => d.DocumentTypeId == docTypeId.Value && d.CompanyId == companyId, ct))
            throw new ValidationException("نوع الكتاب غير موجود.");
    }

    private static void ValidateRequired(string subject)
    {
        if (string.IsNullOrWhiteSpace(subject)) throw new ValidationException("الموضوع مطلوب.");
    }

    private UserRole RequireAnyRole() =>
        current.Role ?? throw new ForbiddenException("غير مصرّح.");

    private void RequireRole(UserRole minimumOrHigher)
    {
        var role = RequireAnyRole();
        if ((int)role > (int)minimumOrHigher)
            throw new ForbiddenException("صلاحيتك لا تسمح بهذه العملية.");
    }
}
