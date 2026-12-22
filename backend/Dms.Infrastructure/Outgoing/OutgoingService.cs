using Dms.Infrastructure.RecycleBin;
using System.Text.Json;
using Dms.Documents.Storage;
using Dms.Domain;
using Dms.Domain.BookTables;
using Dms.Infrastructure.Documents;
using Dms.Infrastructure.Notifications;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.Outgoing;

// ----- مدخلات العمليات -----
public sealed record CreateOutgoingInput(
    int? CompanyId, int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, string? BodyJson = null,
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

public sealed record UpdateOutgoingInput(
    int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, string? BodyJson = null,
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

public sealed record EditApprovedInput(
    int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate,
    byte[] RowVersion, string? ChangeNote, string? BodyJson = null,
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

/// <summary>
/// النوع وخيارات الطباعة كما وصلت في الطلب (ADR-057) — <c>null</c> في أيّ حقل = **لم يُرسَل**:
/// الافتراض عند الإنشاء، والقائم عند التعديل (فعميلٌ أقدم لا يعرفها لا يصفّرها صامتاً — قاعدة ADR-048).
/// </summary>
internal sealed record PrintChoice(
    int? OutgoingBookTypeId, bool? PrintEntity, bool? PrintSubject, bool? PageNumbers, SignaturePlacement? SignaturePlacement)
{
    public static PrintChoice Of(CreateOutgoingInput i) => new(i.OutgoingBookTypeId, i.PrintEntity, i.PrintSubject, i.PageNumbers, i.SignaturePlacement);
    public static PrintChoice Of(UpdateOutgoingInput i) => new(i.OutgoingBookTypeId, i.PrintEntity, i.PrintSubject, i.PageNumbers, i.SignaturePlacement);
    public static PrintChoice Of(EditApprovedInput i) => new(i.OutgoingBookTypeId, i.PrintEntity, i.PrintSubject, i.PageNumbers, i.SignaturePlacement);

    /// <summary>يطبّق ما أُرسل ويُبقي ما لم يُرسَل.</summary>
    public void ApplyOptions(OutgoingBook b)
    {
        if (PrintEntity is { } pe) b.PrintEntity = pe;
        if (PrintSubject is { } ps) b.PrintSubject = ps;
        if (PageNumbers is { } pn) b.PageNumbers = pn;
        if (SignaturePlacement is { } sp) b.SignaturePlacement = sp;
    }
}

/// <summary>حركةٌ في سجلّ الصادر مع اسم منفّذها (ADR-056).</summary>
public sealed record OutgoingMovementData(OutgoingMovement Log, string PerformedByUserName);

public sealed record CheckSerialResult(
    int Serial,
    string FormattedNumber,
    int CurrentCounter,
    bool IsAvailable,
    string? ExistingBookSubject,
    DateTime? ExistingBookDate,
    string Status);

public sealed record NumberingInfoResult(
    int CurrentCounter,
    int NextSerial,
    string NextFormattedNumber,
    int Year,
    string CompanyPrefix);

public interface IOutgoingService
{
    /// <summary>سجلّ حركة الكتاب — لكل مَن يراه عدا القارئ (ADR-056).</summary>
    Task<List<OutgoingMovementData>> GetMovementsAsync(int outgoingId, CancellationToken ct = default);

    IQueryable<OutgoingBook> Query();
    /// <summary>هل يملك المستخدم الحالي صلاحية اعتماد فعّالة (دور/علَم/تفويض نشط)؟</summary>
    bool CanCurrentUserApprove();
    Task<OutgoingBook> GetAsync(int id, CancellationToken ct = default);
    Task<OutgoingBook> CreateDraftAsync(CreateOutgoingInput input, CancellationToken ct = default);
    Task<OutgoingBook> UpdateDraftAsync(int id, UpdateOutgoingInput input, CancellationToken ct = default);
    Task ApproveAsync(int id, int? manualSerial = null, CancellationToken ct = default);
    Task<CheckSerialResult> CheckSerialAsync(int serial, int? year = null, CancellationToken ct = default);
    Task<NumberingInfoResult> GetNumberingInfoAsync(int? year = null, CancellationToken ct = default);
    Task EditAfterApprovalAsync(int id, EditApprovedInput input, CancellationToken ct = default);
    Task SoftDeleteAsync(int id, CancellationToken ct = default);
    Task<RestoreResult> RestoreDeletedAsync(int id, string reason, CancellationToken ct = default);
    Task<byte[]> GetPdfAsync(int id, CancellationToken ct = default);
    Task<byte[]> GetWordAsync(int id, CancellationToken ct = default);
    Task<byte[]> PreviewPdfAsync(CreateOutgoingInput input, CancellationToken ct = default);
    Task<byte[]> PreviewDraftPdfAsync(int id, CancellationToken ct = default);
}

public sealed class OutgoingService(
    AppDbContext db,
    ICurrentUser current,
    INumberingService numbering,
    IAuditService audit,
    BookRenderer renderer,
    IFileStorage storage,
    INotificationService notifications) : IOutgoingService
{
    private const string CounterType = "Outgoing";

    /// <summary>
    /// قاعدة رؤية الصادر: **مَن يملك قسم الصادر يرى كل كتب شركته** (ADR-030).
    /// </summary>
    /// <remarks>
    /// 🔴 **تغيّرت بقرار المالك (2026-08-10).** كانت تقصر الموظف والقارئ على **ما أنشآه**،
    /// فكان موظفٌ يصدر كتاباً ولا يراه زميله ولا يرى كتاب رئيسه — ولا يعرف أحدٌ ما صدر عن
    /// شركته ولا تسلسله. والصادر **سجلٌّ مؤسَّسيّ** لا ملفٌّ شخصيّ: الرقم فيه متسلسل على
    /// مستوى الشركة، فمن يرى نصفه يرى تسلسلاً بثقوب.
    ///
    /// والقياس على الوارد مقصود: هناك يرى الموظف كتب قسمه لا كتبه وحدها (ADR-015/018)،
    /// وهو ما أثبت نفعه عملياً.
    ///
    /// ⚠️ **الرؤية ليست التحرير.** التعديل يبقى محكوماً بـ<see cref="EnsureCanModifyDraft"/>
    /// (المدير أيّ مسودّة · والموظف مسودّته وحدها)، والاعتماد بـ<see cref="EffectiveCanApprove"/>.
    /// وسّعنا ما يُقرأ ولم نمسّ ما يُكتب.
    ///
    /// ⚠️ **والبوّابة قبلها:** <c>[RequireModule(AppModule.Outgoing)]</c> على وحدة التحكّم —
    /// فمن لا يملك القسم لا يبلغ هذا الاستعلام أصلاً. والعزل بين الشركات يفرضه الفلتر العام.
    ///
    /// 🔴 **ولا تُنسَخ هذه القاعدة في مكانٍ آخر**: المرفقات تنادي هذه الدالّة نفسها. نسخةٌ
    /// ثانية منها في <c>AttachmentService</c> كلّفت الوارد عيباً حقيقياً (موظف القسم يرى
    /// الكتاب ويُمنع من مرفقاته).
    /// </remarks>
    public IQueryable<OutgoingBook> Query() => db.OutgoingBooks.AsQueryable();

    public async Task<OutgoingBook> GetAsync(int id, CancellationToken ct = default)
        => await Query().FirstOrDefaultAsync(b => b.OutgoingId == id, ct)
           ?? throw new NotFoundException("الكتاب غير موجود أو لا تملك صلاحية رؤيته.");

    public async Task<OutgoingBook> CreateDraftAsync(CreateOutgoingInput input, CancellationToken ct = default)
    {
        RequireRole(UserRole.Employee); // موظف فأعلى
        var companyId = ResolveCompanyId(input.CompanyId);
        await ValidateRefsAsync(companyId, input.EntityId, input.TemplateId, ct);

        var amountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);
        ValidateRequired(input.Subject, input.BodyHtml);
        ValidateSize(input.BodyHtml, input.BodyJson);
        BookTableRules.ValidateBody(input.BodyHtml);
        var choice = PrintChoice.Of(input);
        var typeId = await ResolveBookTypeAsync(companyId, choice.OutgoingBookTypeId, current: null, ct);

        var book = new OutgoingBook
        {
            CompanyId = companyId,
            EntityId = input.EntityId,
            TemplateId = input.TemplateId,
            Date = input.Date,
            HeaderPhrase = input.HeaderPhrase?.Trim(),
            SignatoryName = input.SignatoryName?.Trim(),
            SignatoryTitle = input.SignatoryTitle?.Trim(),
            Subject = input.Subject.Trim(),
            BodyHtml = input.BodyHtml,
            BodyJson = input.BodyJson,
            Amount = input.Amount,
            Currency = input.Currency,
            ExchangeRate = input.ExchangeRate,
            AmountInIqd = amountInIqd,
            Status = BookStatus.Draft,
            OutgoingBookTypeId = typeId,
            CreatedByUserId = current.UserId!.Value,
            CreatedAt = DateTime.UtcNow,
        };
        choice.ApplyOptions(book);
        db.OutgoingBooks.Add(book);
        audit.Add("Create", nameof(OutgoingBook), null, $"مسودّة: {book.Subject}", companyId);
        Log(book, OutgoingActions.Created, "إنشاء مسودّة");
        await db.SaveChangesAsync(ct);
        return book;
    }

    public async Task<OutgoingBook> UpdateDraftAsync(int id, UpdateOutgoingInput input, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        if (book.Status != BookStatus.Draft)
            throw new ValidationException("لا يمكن تعديل كتاب معتمد عبر هذه العملية (استخدم التعديل بعد الاعتماد).");
        EnsureCanModifyDraft(book);
        await ValidateRefsAsync(book.CompanyId, input.EntityId, input.TemplateId, ct);
        ValidateRequired(input.Subject, input.BodyHtml);
        ValidateSize(input.BodyHtml, input.BodyJson);
        BookTableRules.ValidateBody(input.BodyHtml);
        var choice = PrintChoice.Of(input);
        var typeId = await ResolveBookTypeAsync(book.CompanyId, choice.OutgoingBookTypeId, book.OutgoingBookTypeId, ct);
        var before = OutgoingFields.Of(book);
        var beforeHtml = book.BodyHtml;

        book.EntityId = input.EntityId;
        book.TemplateId = input.TemplateId;
        book.Date = input.Date;
        book.HeaderPhrase = input.HeaderPhrase?.Trim();
        book.SignatoryName = input.SignatoryName?.Trim();
        book.SignatoryTitle = input.SignatoryTitle?.Trim();
        book.Subject = input.Subject.Trim();
        book.BodyHtml = input.BodyHtml;
        book.BodyJson = input.BodyJson;
        book.Amount = input.Amount;
        book.Currency = input.Currency;
        book.ExchangeRate = input.ExchangeRate;
        book.AmountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);
        book.OutgoingBookTypeId = typeId;
        choice.ApplyOptions(book);
        book.UpdatedAt = DateTime.UtcNow;

        audit.Add("Update", nameof(OutgoingBook), id.ToString(), "تعديل مسودّة", book.CompanyId);
        Log(book, OutgoingActions.Edited,
            OutgoingChanges.Summary("تعديل المسودّة", OutgoingChanges.Describe(before, OutgoingFields.Of(book))),
            details: BookTableDiff.Describe(beforeHtml, book.BodyHtml).Details);
        await db.SaveChangesAsync(ct);
        return book;
    }

    public async Task<NumberingInfoResult> GetNumberingInfoAsync(int? year = null, CancellationToken ct = default)
    {
        var companyId = ResolveCompanyId(null);
        var company = await db.Companies.FirstOrDefaultAsync(c => c.CompanyId == companyId, ct)
            ?? throw new NotFoundException("الشركة غير موجودة.");

        var currentYear = year ?? LocalClock.CurrentYear;
        var counter = await numbering.GetCurrentCounterAsync(companyId, currentYear, CounterType, ct);

        var nextSerial = counter + 1;
        while (await db.OutgoingBooks.IgnoreQueryFilters()
            .AnyAsync(b => b.CompanyId == companyId && b.Year == currentYear && !b.IsDeleted && b.Status == BookStatus.Final && b.SerialNo == nextSerial, ct))
        {
            nextSerial++;
        }

        var formatted = $"{company.Prefix}-{currentYear}-{nextSerial:D5}";
        return new NumberingInfoResult(counter, nextSerial, formatted, currentYear, company.Prefix);
    }

    public async Task<CheckSerialResult> CheckSerialAsync(int serial, int? year = null, CancellationToken ct = default)
    {
        if (serial <= 0)
            throw new ValidationException("رقم التسلسل يجب أن يكون رقماً موجباً أكبر من الصفر.");

        var companyId = ResolveCompanyId(null);
        var company = await db.Companies.FirstOrDefaultAsync(c => c.CompanyId == companyId, ct)
            ?? throw new NotFoundException("الشركة غير موجودة.");

        var currentYear = year ?? LocalClock.CurrentYear;
        var formatted = $"{company.Prefix}-{currentYear}-{serial:D5}";
        var counter = await numbering.GetCurrentCounterAsync(companyId, currentYear, CounterType, ct);

        var existing = await db.OutgoingBooks.IgnoreQueryFilters()
            .Where(b => b.CompanyId == companyId && b.Year == currentYear && !b.IsDeleted && b.Status == BookStatus.Final && b.SerialNo == serial)
            .Select(b => new { b.Subject, b.Date })
            .FirstOrDefaultAsync(ct);

        if (existing != null)
        {
            return new CheckSerialResult(serial, formatted, counter, false, existing.Subject, existing.Date, OutgoingSerialRules.AlreadyUsed);
        }

        var status = OutgoingSerialRules.ClassifyFree(serial, counter);
        return new CheckSerialResult(serial, formatted, counter, true, null, null, status);
    }

    public async Task ApproveAsync(int id, int? manualSerial = null, CancellationToken ct = default)
    {
        if (!EffectiveCanApprove())
            throw new ForbiddenException("لا تملك صلاحية الاعتماد.");

        var book = await GetAsync(id, ct);
        if (book.Status != BookStatus.Draft)
            throw new ValidationException("الكتاب معتمد بالفعل.");
        ValidateRequired(book.Subject, book.BodyHtml);
        BookTableRules.EnsureNoFormulaErrors(book.BodyHtml);   // ADR-060: لا يُعتمد كتابٌ بمعادلةٍ خاطئة — قبل أيّ ترقيم

        if (manualSerial.HasValue && manualSerial.Value <= 0)
            throw new ValidationException("رقم التسلسل اليدوي يجب أن يكون أكبر من الصفر.");

        var (company, template, entity) = await LoadRefsAsync(book, ct);

        // وحدة قابلة لإعادة المحاولة (متوافقة مع EnableRetryOnFailure) تضمّ المعاملة كاملة.
        // كتابة التخزين (PDF) ليست جزءاً من المعاملة؛ عند إعادة المحاولة نحذف PDF المحاولة السابقة
        // لتفادي ملفات يتيمة (شائع مع Azure SQL / بدء LocalDB البارد).
        var strategy = db.Database.CreateExecutionStrategy();
        string? pendingPdfKey = null;
        try
        {
            await strategy.ExecuteAsync(async () =>
            {
                if (pendingPdfKey is not null)
                {
                    try { await storage.DeleteAsync(pendingPdfKey, ct); } catch { /* تجاهل */ }
                    pendingPdfKey = null;
                }

                await using var tx = await db.Database.BeginTransactionAsync(ct);

                var year = LocalClock.CurrentYear;   // بغداد لا UTC — وإلا أخذ كتابُ فجر 1 يناير سنةً سابقة (G21)
                int serial;

                if (manualSerial.HasValue)
                {
                    if (!await numbering.TryRegisterManualSerialAsync(book.CompanyId, year, CounterType, manualSerial.Value, ct))
                        throw new ConflictException(UsedSerialMessage(company.Prefix, year, manualSerial.Value));
                    serial = manualSerial.Value;
                }
                else
                {
                    serial = await numbering.NextSerialAsync(book.CompanyId, year, CounterType, ct);
                }

                book.Year = year;
                book.SerialNo = serial;
                book.Number = $"{company.Prefix}-{year}-{serial:D5}";
                book.Status = BookStatus.Final;
                book.ApprovedByUserId = current.UserId;
                book.ApprovedAt = DateTime.UtcNow;
                book.AmountInIqd = FinancialCalculator.ComputeIqd(book.Amount, book.Currency, book.ExchangeRate);

                var render = await renderer.RenderPdfAsync(book, template, entity, company, false, ct);
                book.QrContent = render.QrContent;
                book.QrSignature = render.QrSignature;
                pendingPdfKey = await storage.SaveAsync($"{book.Number}.pdf", render.Pdf, ct);
                book.GeneratedPdfBlobKey = pendingPdfKey;

                var manualNote = manualSerial.HasValue ? NumberingAudit.ManualNote : "";   // يقرؤه تقرير الترقيم (ADR-070)
                audit.Add("Approve", nameof(OutgoingBook), id.ToString(), $"اعتماد ورقم {book.Number}{manualNote}", book.CompanyId);
                Log(book, OutgoingActions.Approved, $"اعتماد برقم {book.Number}{manualNote}");

                // 🔔 **إشعارُ الاعتماد** (الدفعة ٤): يصل **مُنشئ المسودّة** — فهو مَن ينتظر
                //    صدور الرقم الرسميّ ليتصرّف بالكتاب.
                // ⚠️ **ولا يصل المعتمِد نفسه** إن كان هو المُنشئ: الخدمة تُسقط الفاعل.
                // ⚠️ **وداخل المعاملة قبل الحفظ** — فلا إشعارَ باعتمادٍ لم يُثبَّت.
                await notifications.SendAsync(new NotificationInput(
                    RecipientUserId: book.CreatedByUserId,
                    CompanyId: book.CompanyId,
                    Title: "اعتُمد كتابك الصادر",
                    Body: $"{book.Subject} — الرقم {book.Number}",
                    Category: NotificationKeys.OutgoingCategory,
                    EntityType: nameof(OutgoingBook),
                    EntityId: book.OutgoingId,
                    Priority: NotificationPriority.Normal,
                    DedupKey: NotificationKeys.OutgoingApproved(book.OutgoingId)), ct);

                await db.SaveChangesAsync(ct);
                await tx.CommitAsync(ct);
            });
        }
        catch (Exception ex)
        {
            // فشل نهائي (بعد استنفاد المحاولات): الـ DB لم يُثبَّت ⇒ احذف الـ PDF اليتيم.
            if (pendingPdfKey is not null)
            {
                try { await storage.DeleteAsync(pendingPdfKey, ct); } catch { /* تجاهل */ }
            }

            // 🛡️ **الفهرس الفريد آخرُ حارس** (ADR-064): إن سبق كتابٌ إلى الرقم رغم القفل، يُقال ذلك بـ409 لا بـ500.
            if (ex is DbUpdateException { InnerException: SqlException { Number: 2601 or 2627 } })
                throw new ConflictException(manualSerial.HasValue
                    ? UsedSerialMessage(company.Prefix, LocalClock.CurrentYear, manualSerial.Value)
                    : "سبق كتابٌ آخر إلى الرقم نفسه. أعِد المحاولة.");
            throw;
        }
    }

    private static string UsedSerialMessage(string prefix, int year, int serial) =>
        $"الرقم {prefix}-{year}-{serial:D5} مستخدم بالفعل لكتاب صادر آخر.";

    public async Task EditAfterApprovalAsync(int id, EditApprovedInput input, CancellationToken ct = default)
    {
        RequireRole(UserRole.Manager); // المدير فأعلى
        var book = await GetAsync(id, ct);
        if (book.Status != BookStatus.Final)
            throw new ValidationException("التعديل بعد الاعتماد يخص الكتب المعتمدة فقط.");
        await ValidateRefsAsync(book.CompanyId, input.EntityId, input.TemplateId, ct);
        ValidateRequired(input.Subject, input.BodyHtml);
        ValidateSize(input.BodyHtml, input.BodyJson, input.ChangeNote);
        BookTableRules.ValidateBody(input.BodyHtml);
        BookTableRules.EnsureNoFormulaErrors(input.BodyHtml);   // ADR-060: الكتاب المعتمد لا يُطبع بـ«#خطأ»
        var choice = PrintChoice.Of(input);
        var typeId = await ResolveBookTypeAsync(book.CompanyId, choice.OutgoingBookTypeId, book.OutgoingBookTypeId, ct);

        // تزامن متفائل: امنع الكتابة فوق نسخة قديمة
        db.Entry(book).Property(b => b.RowVersion).OriginalValue = input.RowVersion;

        // سناب-شوت للنسخة الحالية قبل التعديل
        var lastVersion = await db.DocumentVersions
            .Where(v => v.DocType == OwnerType.Outgoing && v.DocId == id)
            .MaxAsync(v => (int?)v.VersionNo, ct) ?? 0;

        db.DocumentVersions.Add(new DocumentVersion
        {
            DocType = OwnerType.Outgoing,
            DocId = id,
            VersionNo = lastVersion + 1,
            SnapshotJson = Snapshot(book),
            ChangedByUserId = current.UserId!.Value,
            ChangedAt = DateTime.UtcNow,
            ChangeNote = input.ChangeNote,
        });

        // تطبيق التعديلات (الرقم يبقى ثابتاً)
        var beforeEdit = OutgoingFields.Of(book);
        var beforeHtml = book.BodyHtml;
        book.EntityId = input.EntityId;
        book.TemplateId = input.TemplateId;
        book.Date = input.Date;
        book.HeaderPhrase = input.HeaderPhrase?.Trim();
        book.SignatoryName = input.SignatoryName?.Trim();
        book.SignatoryTitle = input.SignatoryTitle?.Trim();
        book.Subject = input.Subject.Trim();
        book.BodyHtml = input.BodyHtml;
        book.BodyJson = input.BodyJson;
        book.Amount = input.Amount;
        book.Currency = input.Currency;
        book.ExchangeRate = input.ExchangeRate;
        book.AmountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);
        book.OutgoingBookTypeId = typeId;
        choice.ApplyOptions(book);
        book.UpdatedAt = DateTime.UtcNow;

        // إعادة توليد PDF/QR — يُحفظ بمفتاح جديد (فريد) دون المساس بالـ PDF القديم،
        // ثم يُنظَّف القديم بعد نجاح الحفظ (أو الجديد عند فشل التزامن) لتفادي الملفات اليتيمة.
        var (company, template, entity) = await LoadRefsAsync(book, ct);
        var render = await renderer.RenderPdfAsync(book, template, entity, company, false, ct);
        book.QrContent = render.QrContent;
        book.QrSignature = render.QrSignature;
        var oldPdfKey = book.GeneratedPdfBlobKey;
        var newPdfKey = await storage.SaveAsync($"{book.Number}.pdf", render.Pdf, ct);
        book.GeneratedPdfBlobKey = newPdfKey;

        audit.Add("EditApproved", nameof(OutgoingBook), id.ToString(),
            $"تعديل بعد الاعتماد (إصدار {lastVersion + 1})", book.CompanyId);
        Log(book, OutgoingActions.EditedApproved,
            OutgoingChanges.Summary($"تعديل بعد الاعتماد (الإصدار {lastVersion + 1})",
                OutgoingChanges.Describe(beforeEdit, OutgoingFields.Of(book)))
            + (string.IsNullOrWhiteSpace(input.ChangeNote) ? "" : $" — {input.ChangeNote.Trim()}"),
            details: BookTableDiff.Describe(beforeHtml, book.BodyHtml).Details);

        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateConcurrencyException)
        {
            // الـ DB لم يُحفظ ⇒ الـ PDF الجديد يتيم؛ احذفه وأبقِ القديم مرجعاً صحيحاً.
            try { await storage.DeleteAsync(newPdfKey, ct); } catch { /* تجاهل فشل حذف */ }
            throw new ConflictException("تم تعديل الكتاب من مستخدم آخر — أعد التحميل وحاول مجدداً.");
        }

        // نجاح: احذف الـ PDF القديم (لم يعُد مرجعاً في الـ DB).
        if (!string.IsNullOrEmpty(oldPdfKey))
        {
            try { await storage.DeleteAsync(oldPdfKey, ct); } catch { /* تجاهل فشل حذف */ }
        }
    }

    public async Task SoftDeleteAsync(int id, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        if (book.Status == BookStatus.Final)
            RequireRole(UserRole.Manager);      // المعتمد: المدير فأعلى
        else
            EnsureCanModifyDraft(book);          // المسودّة: المالك أو المدير فأعلى

        // 🔴 **عيبٌ كان قائماً وعولج مع ADR-045:** حذفُ الصادر لم يكن يُفرغ الربط إطلاقاً
        //    (بخلاف حذف الوارد الذي كان يُفرغ جهةً واحدة) — فيبقى الوارد **«تم الرد» بردٍّ
        //    محذوف**، ولا سبيل لإعادته. والروابط تُحذف فعلياً لأن `BookReply` بلا حذفٍ ناعم.
        // ⚠️ **ولا تُخفَّض حالةُ الوارد هنا**: الخفضُ قرارٌ له قواعده في `BookReplyRules`،
        //    وحذفُ الصادر لا يعني أن الردّ لم يقع — بل أن مستنده أُزيل. يبقى الأثر في
        //    سجلّ الحركة، ويُنزلها المستخدم يدوياً إن شاء.
        var links = await db.BookReplies.Where(r => r.OutgoingId == id).ToListAsync(ct);
        book.DeletedReplyLinks = RecycleBinRules.PackLinks(links.Select(l => l.IncomingId));   // لتعود مع الاستعادة (ADR-068)
        db.BookReplies.RemoveRange(links);

        var wasFinal = book.Status == BookStatus.Final && book.SerialNo.HasValue && book.Year.HasValue;
        var serialToFree = book.SerialNo;
        var yearToFree = book.Year;
        var numberToFree = book.Number;

        book.IsDeleted = true;
        book.DeletedByUserId = current.UserId;
        book.DeletedAt = DateTime.UtcNow;

        audit.Add("Delete", nameof(OutgoingBook), id.ToString(), $"حذف ناعم — الرقم {numberToFree ?? "مسودة"}", book.CompanyId);
        Log(book, OutgoingActions.Deleted, $"حذف الكتاب — {numberToFree ?? "مسودة"}");

        if (!wasFinal)
        {
            await db.SaveChangesAsync(ct);
            return;
        }

        // 🔄 **التراجع عن العداد إن كان المحذوف آخر رقم (ADR-064) — في معاملةٍ واحدة مع الحذف وسطر التدقيق**:
        //    القفل يبقى حتى الالتزام فلا يعتمد غيرُه بينهما، ولا يُثبَّت حذفٌ بلا تراجعه ولا تراجعٌ بلا سطره.
        var rollbackLogged = false;
        await db.Database.CreateExecutionStrategy().ExecuteAsync(async () =>
        {
            await using var tx = await db.Database.BeginTransactionAsync(ct);
            if (await numbering.DecrementIfLastAsync(book.CompanyId, yearToFree!.Value, CounterType, serialToFree!.Value, ct)
                && !rollbackLogged)
            {
                audit.Add("CounterRollback", nameof(Counter), book.CompanyId.ToString(),
                    $"تراجع عداد الصادر لسنة {yearToFree.Value} بعد حذف آخر كتاب معتمد ({numberToFree})", book.CompanyId);
                rollbackLogged = true;
            }
            await db.SaveChangesAsync(ct);
            await tx.CommitAsync(ct);
        });
    }

    public async Task<byte[]> GetPdfAsync(int id, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        if (book.GeneratedPdfBlobKey is null)
            throw new ValidationException("لا يوجد PDF — يُولَّد عند الاعتماد.");
        return await storage.ReadAsync(book.GeneratedPdfBlobKey, ct);
    }

    public async Task<byte[]> GetWordAsync(int id, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        var (company, template, entity) = await LoadRefsAsync(book, ct);
        return await renderer.RenderWordAsync(book, template, entity, company, ct);
    }

    public async Task<byte[]> PreviewPdfAsync(CreateOutgoingInput input, CancellationToken ct = default)
    {
        var companyId = ResolveCompanyId(input.CompanyId);
        ValidateSize(input.BodyHtml, input.BodyJson);
        BookTableRules.ValidateBody(input.BodyHtml);
        await ValidateRefsAsync(companyId, input.EntityId, input.TemplateId, ct);

        var company = await db.Companies.FindAsync([companyId], ct);
        var template = await db.Templates.FindAsync([input.TemplateId], ct);
        var entity = await db.Entities.FindAsync([input.EntityId], ct);

        var amountInIqd = FinancialCalculator.ComputeIqd(input.Amount, input.Currency, input.ExchangeRate);

        var book = new OutgoingBook
        {
            CompanyId = companyId,
            EntityId = input.EntityId,
            TemplateId = input.TemplateId,
            Date = input.Date,
            HeaderPhrase = input.HeaderPhrase?.Trim(),
            SignatoryName = input.SignatoryName?.Trim(),
            SignatoryTitle = input.SignatoryTitle?.Trim(),
            Subject = input.Subject.Trim(),
            BodyHtml = input.BodyHtml,
            Amount = input.Amount,
            Currency = input.Currency,
            ExchangeRate = input.ExchangeRate,
            AmountInIqd = amountInIqd,
            Status = BookStatus.Draft,
            Number = "مسودة (معاينة)", // نص وهمي لغرض العرض
            CreatedByUserId = current.UserId ?? 0,
            CreatedAt = DateTime.UtcNow,
        };
        PrintChoice.Of(input).ApplyOptions(book);

        var result = await renderer.RenderPdfAsync(book, template!, entity!, company!, isPreview: true, ct);
        return result.Pdf;
    }

    public async Task<byte[]> PreviewDraftPdfAsync(int id, CancellationToken ct = default)
    {
        var book = await GetAsync(id, ct);
        var (company, template, entity) = await LoadRefsAsync(book, ct);
        var result = await renderer.RenderPdfAsync(book, template, entity, company, isPreview: true, ct);
        return result.Pdf;
    }

    // --- الوظائف المساعدة ----------------

    private int ResolveCompanyId(int? requested)
    {
        if (current.ActiveCompanyId is not null) return current.ActiveCompanyId.Value;
        if (current.IsSuperAdmin && requested is not null) return requested.Value;
        throw new ValidationException("تعذّر تحديد الشركة. حدّد الشركة الفعّالة.");
    }

    private async Task ValidateRefsAsync(int companyId, int entityId, int? templateId, CancellationToken ct)
    {
        if (!await db.Entities.AnyAsync(e => e.EntityId == entityId && e.CompanyId == companyId, ct))
            throw new ValidationException("الجهة غير موجودة في هذه الشركة.");
        if (templateId.HasValue && !await db.Templates.AnyAsync(t => t.TemplateId == templateId.Value && t.CompanyId == companyId && t.IsActive, ct))
            throw new ValidationException("القالب غير موجود أو غير مُفعّل في هذه الشركة.");
    }

    /// <summary>
    /// نوع الكتاب (ADR-057): المُرسَل يجب أن يكون من الشركة نفسها؛ وغيابُه ⟵ القائم عند التعديل،
    /// أو «كتاب رسمي» عند الإنشاء (قرار المالك) — وإن لم يوجد فأوّل نوعٍ في الشركة، وإلا بلا نوع.
    /// </summary>
    private async Task<int?> ResolveBookTypeAsync(int companyId, int? requested, int? current, CancellationToken ct)
    {
        if (requested is { } id)
            return await db.OutgoingBookTypes.AnyAsync(t => t.OutgoingBookTypeId == id && t.CompanyId == companyId, ct)
                ? id
                : throw new ValidationException("نوع الكتاب غير موجود في هذه الشركة.");
        if (current is not null) return current;

        var types = db.OutgoingBookTypes.Where(t => t.CompanyId == companyId);
        return await types.Where(t => t.Name == DefaultOutgoingBookTypes.Default)
                   .Select(t => (int?)t.OutgoingBookTypeId).FirstOrDefaultAsync(ct)
               ?? await types.OrderBy(t => t.OutgoingBookTypeId).Select(t => (int?)t.OutgoingBookTypeId).FirstOrDefaultAsync(ct);
    }

    private async Task<(Company company, Template template, Entity entity)> LoadRefsAsync(OutgoingBook book, CancellationToken ct)
    {
        var company = await db.Companies.FirstOrDefaultAsync(c => c.CompanyId == book.CompanyId, ct)
                      ?? throw new NotFoundException("الشركة غير موجودة.");
        var template = await db.Templates.FirstOrDefaultAsync(t => t.TemplateId == book.TemplateId, ct)
                       ?? throw new NotFoundException("القالب غير موجود.");
        var entity = await db.Entities.FirstOrDefaultAsync(e => e.EntityId == book.EntityId, ct)
                     ?? throw new NotFoundException("الجهة غير موجودة.");
        return (company, template, entity);
    }

    private static void ValidateRequired(string subject, string body)
    {
        if (string.IsNullOrWhiteSpace(subject)) throw new ValidationException("الموضوع مطلوب.");
        if (string.IsNullOrWhiteSpace(body)) throw new ValidationException("نص الكتاب مطلوب.");
    }

    /// <summary>حدود الحجم (<see cref="OutgoingContentLimits"/>) — قبل أيّ كتابةٍ أو رسم PDF.</summary>
    private static void ValidateSize(string? bodyHtml, string? bodyJson, string? changeNote = null)
    {
        if (OutgoingContentLimits.Violation(bodyHtml, bodyJson, changeNote) is { } error)
            throw new ValidationException(error);
    }

    private void EnsureCanModifyDraft(OutgoingBook book)
    {
        var role = RequireAnyRole();
        if (RoleHierarchy.IsManagerOrAbove(role)) return;        // المدير فأعلى: أي مسودّة
        if (book.CreatedByUserId == current.UserId) return;       // الموظف: مسودّته فقط
        throw new ForbiddenException("لا تملك صلاحية تعديل هذه المسودّة.");
    }

    public bool CanCurrentUserApprove() => EffectiveCanApprove();

    // ─────────────────────────── سجلّ حركة الصادر (ADR-056) ───────────────────────────

    /// <summary>يضيف حركةً للكتاب — تُحفظ مع العملية نفسها (لا سطرَ بلا عمليته ولا عمليةَ بلا سطرها).</summary>
    /// <remarks>⚠️ **بخاصية التنقّل لا بالمعرّف** — عند الإنشاء لا معرّف بعد، وEF يملؤه عند الحفظ.</remarks>
    /// <summary>استعادة كتابٍ من سلة المحذوفات (ADR-068) — والصلاحية يفحصها <c>RecycleBinService</c>.</summary>
    /// <remarks>
    /// 🔴 <b>الرقم قد يكون لكتابٍ آخر الآن</b> (ADR-064: رقم المحذوف يُعاد استعماله). فالشاغرُ يعود به ويُرفع العداد إن لزم،
    /// <b>والمأخوذ يعود مسودّةً بلا رقم</b> (قرار المالك). والفحص بعد قفل العداد — كالاعتماد تماماً.
    /// <para>⚠️ <b>وختمُه الموقّع (<c>QrContent</c>) يبقى على المسودّة</b>: ورقتُه القديمة ما زالت بين يدي أحدهم، فيقال لمن
    /// يمسحها «لم يعُد ضمن السجلّات» لا «تم التلاعب». ويُستبدل عند اعتماده.</para>
    /// </remarks>
    public async Task<RestoreResult> RestoreDeletedAsync(int id, string reason, CancellationToken ct = default)
    {
        var companyId = current.ActiveCompanyId ?? throw new ValidationException("اختر الشركة أولاً.");
        RestoreResult? result = null;

        try
        {
            await db.Database.CreateExecutionStrategy().ExecuteAsync(async () =>
            {
                // كلُّ محاولةٍ من الصفر: ما حُفظ في محاولةٍ انقطعت يُعدّ «غير متغيّر» في المتتبِّع، فتنجح الثانية بلا أن تكتب شيئاً.
                db.ChangeTracker.Clear();
                await using var tx = await db.Database.BeginTransactionAsync(ct);

                var book = await db.OutgoingBooks.IgnoreQueryFilters()
                               .FirstOrDefaultAsync(b => b.OutgoingId == id && b.CompanyId == companyId && b.IsDeleted, ct)
                           ?? throw new NotFoundException("الكتاب غير موجود في سلة المحذوفات.");
                var oldNumber = book.Number;
                var numbered = book.Status == BookStatus.Final && book is { SerialNo: not null, Year: not null };
                var links = RecycleBinRules.UnpackLinks(book.DeletedReplyLinks);

                var kept = !numbered
                    || await numbering.TryRegisterManualSerialAsync(companyId, book.Year!.Value, CounterType, book.SerialNo!.Value, ct);

                book.IsDeleted = false;
                book.DeletedByUserId = null;
                book.DeletedAt = null;
                book.DeletedReplyLinks = null;
                book.UpdatedAt = DateTime.UtcNow;
                // المعاملة قد تكون طُويت أو دُمجت أثناء غيابه.
                if (book.CaseFileId is { } cf && !await db.CaseFiles.AnyAsync(c => c.CaseFileId == cf, ct))
                    book.CaseFileId = null;

                var relinked = 0;
                if (kept && book.Status == BookStatus.Final && links.Count > 0)
                {
                    // الواردات الحيّة وحدها (الفلتر العام نافذ) — وما حُذف منها يعيد رابطَه هو حين يُستعاد.
                    var alive = await db.IncomingBooks.Where(b => links.Contains(b.IncomingId)).Select(b => b.IncomingId).ToListAsync(ct);
                    foreach (var inc in alive)
                    {
                        db.BookReplies.Add(new BookReply
                        {
                            IncomingId = inc, OutgoingId = id, CompanyId = companyId,
                            LinkedByUserId = current.UserId, LinkedAt = DateTime.UtcNow,
                        });
                        Log(book, OutgoingActions.LinkedIncoming, "عاد الربط بكتابٍ وارد مع الاستعادة", inc);
                    }
                    relinked = alive.Count;
                }

                string message;
                if (!kept)
                {
                    // الرقم القديم وملفُّه يبقيان في إصدارٍ محفوظ — فالكتاب صدر به فعلاً يوماً.
                    var last = await db.DocumentVersions.Where(v => v.DocType == OwnerType.Outgoing && v.DocId == id)
                        .MaxAsync(v => (int?)v.VersionNo, ct) ?? 0;
                    db.DocumentVersions.Add(new DocumentVersion
                    {
                        DocType = OwnerType.Outgoing, DocId = id, VersionNo = last + 1, SnapshotJson = Snapshot(book),
                        ChangedByUserId = current.UserId!.Value, ChangedAt = DateTime.UtcNow,
                        ChangeNote = $"استُعيد مسودّةً بلا رقم — كان {oldNumber} (الملف: {book.GeneratedPdfBlobKey})",
                    });
                    book.Status = BookStatus.Draft;
                    book.Number = null; book.Year = null; book.SerialNo = null;
                    book.ApprovedByUserId = null; book.ApprovedAt = null;
                    book.GeneratedPdfBlobKey = null;
                    message = $"عاد الكتاب مسودّةً بلا رقم لأن الرقم {oldNumber} لكتابٍ آخر الآن. اعتمده ليأخذ رقماً جديداً."
                              + (links.Count > 0 ? " وحدّد الواردات التي يردّ عليها عند الاعتماد." : "");
                }
                else if (!numbered) message = "عادت المسودّة إلى قائمة الصادر.";
                else message = $"عاد الكتاب برقمه {oldNumber}."
                               + (relinked > 0 ? $" وعاد ربطه بـ{relinked} وارد." : "")
                               + (relinked < links.Count ? " وبعض الواردات المرتبطة به محذوفةٌ الآن." : "");

                audit.Add("RestoreDeleted", nameof(OutgoingBook), id.ToString(),
                    $"{oldNumber ?? "مسودّة"}{(kept ? "" : " — بلا رقم")} · السبب: {reason}", companyId);
                Log(book, OutgoingActions.Restored,
                    $"استعادة من سلة المحذوفات{(kept ? "" : $" مسودّةً بلا رقم (كان {oldNumber})")} — {reason}");
                result = new RestoreResult(book.Number, kept, message);
                await db.SaveChangesAsync(ct);
                await tx.CommitAsync(ct);
            });
        }
        catch (DbUpdateConcurrencyException) { throw new ConflictException("استعاد غيرُك هذا الكتاب للتوّ."); }
        catch (DbUpdateException e) when (e.InnerException is SqlException { Number: 2601 or 2627 })
        { throw new ConflictException("سبق كتابٌ آخر إلى الرقم نفسه. أعِد المحاولة."); }
        return result!;
    }

    private void Log(OutgoingBook book, string action, string description, int? relatedIncomingId = null, string? details = null) =>
        db.OutgoingMovements.Add(new OutgoingMovement
        {
            OutgoingBook = book,
            CompanyId = book.CompanyId,
            Action = action,
            Description = description.Length > 500 ? description[..500] : description,
            Details = details,
            RelatedIncomingId = relatedIncomingId,
            PerformedByUserId = current.UserId!.Value,
            PerformedAt = DateTime.UtcNow,
        });

    public async Task<List<OutgoingMovementData>> GetMovementsAsync(int outgoingId, CancellationToken ct = default)
    {
        // 🔐 **كالوارد: كلُّ مَن يرى الكتاب عدا القارئ** (قرار المالك 2026-09-25) — دوره اطّلاعٌ لا معالجة.
        if (current.Role is UserRole.Reader)
            throw new ForbiddenException("لا تملك صلاحية رؤية سجل الحركة.");
        _ = await GetAsync(outgoingId, ct); // تحقّقٌ أمنيّ: الكتاب في شركته ورؤيته

        var logs = await db.OutgoingMovements
            .Where(m => m.OutgoingId == outgoingId)
            .OrderBy(m => m.PerformedAt).ThenBy(m => m.MovementId)
            .ToListAsync(ct);

        // الأسماء دفعةً واحدة — وبتجاوز الفلتر عمداً: السوبر أدمن بلا شركة (درس ADR-034 — لا يُمحى السطر).
        var userIds = logs.Select(l => l.PerformedByUserId).Distinct().ToList();
        var names = await db.Users.IgnoreQueryFilters()
            .Where(u => userIds.Contains(u.UserId))
            .ToDictionaryAsync(u => u.UserId, u => u.FullName, ct);

        // ⚠️ **رقم الوارد المرتبط لا يُحلّ هنا** — قاعدة رؤية الوارد في `IncomingService.Query()` وحدها،
        //    فيحلّه المُستدعي (وحدة التحكّم) بها. (نسخُ قاعدة الرؤية أوّلُ الطريق إلى تباعدها.)
        return logs.Select(l => new OutgoingMovementData(
                l, names.TryGetValue(l.PerformedByUserId, out var n) ? n : "—"))
            .ToList();
    }

    private bool EffectiveCanApprove()
    {
        var role = current.Role ?? UserRole.Reader;
        if (RoleHierarchy.IsManagerOrAbove(role)) return true;
        // 🔐 **ولا بتفويض (G22 — ADR-053)**: التفويض يمنح الاعتماد لأيّ مستلِم، والقارئ منهم.
        if (!RoleHierarchy.IsEmployeeOrAbove(role)) return false;
        if (current.CanApprove) return true;
        // تفويض نشط ضمن المدّة
        var now = DateTime.UtcNow;
        return db.ApprovalDelegations.Any(d => d.ToUserId == current.UserId && d.IsActive
            && d.StartDate <= now && (d.EndDate == null || d.EndDate >= now));
    }

    private UserRole RequireAnyRole() =>
        current.Role ?? throw new ForbiddenException("غير مصرّح.");

    private void RequireRole(UserRole minimumOrHigher)
    {
        var role = RequireAnyRole();
        if ((int)role > (int)minimumOrHigher)
            throw new ForbiddenException("صلاحيتك لا تسمح بهذه العملية.");
    }

    /// <remarks>ADR-057: صارت تحفظ <c>BodyJson</c> (كانت تُسقطه فلا يُستعاد تنسيق إصدارٍ سابق) والنوعَ والخيارات.</remarks>
    private static string Snapshot(OutgoingBook b) => JsonSerializer.Serialize(new
    {
        b.Number, b.Date, b.EntityId, b.TemplateId, b.Subject, b.BodyHtml, b.BodyJson,
        b.HeaderPhrase, b.SignatoryName, b.SignatoryTitle,
        b.Amount, b.Currency, b.ExchangeRate, b.AmountInIqd, b.QrContent,
        b.OutgoingBookTypeId, b.PrintEntity, b.PrintSubject, b.PageNumbers, b.SignaturePlacement,
    });
}
