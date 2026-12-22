using Dms.Api.Auth;
using Dms.Api.Dtos;
using Dms.Domain;
using Dms.Infrastructure.Auth;
using Dms.Infrastructure.Backup;
using Dms.Infrastructure.Jobs;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Dms.Api.Controllers;

[ApiController]
[Authorize(Roles = "SuperAdmin")] // النسخ الاحتياطي للسوبر أدمن فقط
[RequireModule(AppModule.Backup)]
[Route("api/[controller]")]
public sealed class BackupController(
    IBackupService backup, IBackupUploadService uploads, IBackgroundJobs jobs, ICurrentUser current) : ControllerBase
{
    [HttpGet]
    public async Task<ActionResult<List<BackupRecordDto>>> List(CancellationToken ct)
        => (await backup.ListAsync(ct)).Select(r => Map(r, backup.FileExists(r))).ToList();

    /// <summary>حالة تغطية النسخ — عمر آخر نسخة **كاملة** ومدى إلحاح أخذ واحدة جديدة.</summary>
    /// <remarks>
    /// 🔴 **لماذا هذه النقطة موجودة:** النسخ المجدولة صارت «قاعدة فقط» (لأن ٣٦ نسخة كاملة
    /// × 80 غيغا = 2.9 تيرابايت)، فهي **لا تحمي المرفقات**. حمايتها تعتمد على نسخة كاملة
    /// **يدوية** يأخذها المالك — و**أضعف حلقة في المنظومة هي ذاكرته**: لو نُسيت شهرين ثم
    /// تعطّل القرص ضاعت مرفقات شهرين، بينما النسخ اليومية تعمل بانتظام فتُعطي شعوراً زائفاً
    /// بالأمان. هذه النقطة تُحوّل «يدوي منسيّ» إلى «يدوي بتذكير».
    /// </remarks>
    [HttpGet("coverage")]
    public async Task<ActionResult<BackupCoverageDto>> Coverage(CancellationToken ct)
    {
        var records = await backup.ListAsync(ct);
        var schedule = await backup.GetScheduleAsync(ct);

        // ⚠️ **المرفوعة من جهازٍ آخر لا تُحسب** (ADR-055) — التغطية سؤالٌ عن بيانات **هذا** الخادم،
        //    ونسخةٌ جاءت من غيره لا تحميها.
        // 🔴 **ولا ما اختفى ملفّه (ADR-062)** — كان سجلٌّ بلا ملفٍّ يُطمئن التنبيه على نسخةٍ لا تُستعاد.
        var success = records.Where(r => r.Status == BackupStatus.Success).ToList();
        var present = success.Where(backup.FileExists).ToList();
        var missing = success.Count - present.Count;
        var own = present.Where(r => r.Type != BackupType.Uploaded).OrderByDescending(r => r.CreatedAt).ToList();
        var lastFull = own.FirstOrDefault(r => r.Scope == BackupScope.Full);
        var lastAny = own.FirstOrDefault();

        var now = DateTime.UtcNow;
        var scheduleOn = schedule.Enabled && schedule.Frequency != BackupFrequency.Off;
        var health = BackupHealth.Assess(lastFull?.CreatedAt, lastAny?.CreatedAt, scheduleOn, missing, now);
        var days = lastFull is null ? (int?)null : (int)(now - lastFull.CreatedAt).TotalDays;

        // الترتيب بالشدّة: ما يضيع به العملُ أوّلاً.
        var warnings = new List<string>();
        if (health.Warnings.Contains(BackupHealth.Warning.Stale))
            warnings.Add(health.DaysSinceAnyBackup is null
                ? "⚠️ لا توجد أيّ نسخة احتياطية على الخادم — خذ نسخة الآن."
                : $"⚠️ لم تُؤخذ أيّ نسخة احتياطية منذ {health.DaysSinceAnyBackup} يوماً.");
        if (health.Warnings.Contains(BackupHealth.Warning.ScheduleOff))
            warnings.Add("النسخ التلقائي متوقّف — فعّل الجدولة (يومي) من «الجدولة التلقائية» أدناه.");
        if (health.Warnings.Contains(BackupHealth.Warning.MissingFiles))
            warnings.Add($"{missing} من النسخ في القائمة ملفّها مفقودٌ من القرص — لا تُستعاد، واحذف سجلّها.");
        var fullMessage = MessageFor(health.FullUrgency, days);
        if (health.FullUrgency != BackupRetention.FullBackupUrgency.Ok) warnings.Add(fullMessage);

        return new BackupCoverageDto(
            lastFull?.CreatedAt,
            days,
            BackupRetention.FullBackupMaxAgeDays,
            health.Urgency.ToString(),
            warnings.Count > 0 ? warnings[0] : fullMessage,
            health.FullUrgency.ToString(),
            scheduleOn,
            health.DaysSinceAnyBackup,
            missing,
            warnings);
    }

    private static string MessageFor(BackupRetention.FullBackupUrgency u, int? days) => u switch
    {
        BackupRetention.FullBackupUrgency.Ok =>
            $"آخر نسخة كاملة قبل {days} يوماً — المرفقات محمية.",
        BackupRetention.FullBackupUrgency.Soon =>
            $"مضى {days} يوماً على آخر نسخة كاملة — يُستحسن أخذ واحدة خلال ٣ أيام.",
        BackupRetention.FullBackupUrgency.Urgent =>
            $"مضى {days} يوماً على آخر نسخة كاملة — تبقّى {BackupRetention.FullBackupMaxAgeDays - days} يوم/أيام.",
        _ => days is null
            ? "⚠️ لم تُؤخذ أي نسخة كاملة قط — المرفقات والأرشيف غير محميين من تعطّل القرص."
            : $"⚠️ مضى {days} يوماً على آخر نسخة كاملة (الحدّ {BackupRetention.FullBackupMaxAgeDays}) — المرفقات في خطر.",
    };

    // ════════ العمليات الطويلة — تبدأ هنا وتجري في الخلفية (حدّ Cloudflare ~100 ثانية) ════════
    //
    // 🔴 **كلُّها تردّ 202 فوراً برقم العملية**، والشاشة تسأل `GET /api/system/jobs/{id}`.
    //    كانت تجري **داخل الطلب** فلا تردّ إلا بعد انتهائها — وخلف النفق يُقطع الطلب بعد
    //    ~100 ثانية بالخطأ 524 والعملية ما زالت تعمل، فيظنّها المالك فشلت ويُعيدها.
    // ⚠️ **والفحوص قبل البدء لا بعده**: كلمة تأكيدٍ خاطئة أو مسارٌ مرفوض يعود 400 **فوراً**
    //    كما كان تماماً — لا فشلاً في شاشة المتابعة بعد ثوانٍ.

    [HttpPost("run")]
    public ActionResult<JobResponse> Run()
    {
        // النسخة اليدوية دائماً كاملة وتصنيفها Manual (لا تُقلَّم إلا عند تجاوز سقف كبير).
        var job = jobs.Start("backup", "نسخة احتياطية كاملة", current, async (sp, progress, ct) =>
        {
            var rec = await sp.GetRequiredService<IBackupService>()
                .RunAsync(BackupType.Manual, BackupScope.Full, RetentionCategory.Manual, ct, progress);
            // ⚠️ **نسخةٌ فاشلة فشلٌ لا نجاح** — سجلُّها محفوظ في القائمة، والعملية تقول «فشلت».
            if (rec.Status != BackupStatus.Success)
                throw new ConflictException("انتهت النسخة بالفشل: " + (rec.Note ?? "سببٌ غير معروف"));
            progress.Succeed($"تمت النسخة الاحتياطية ({SizeText(rec.SizeBytes)}).");
            return Map(rec);
        });
        return Accepted(JobResponse.From(job));
    }

    private static string SizeText(long b) =>
        b >= 1L << 30 ? $"{b / (double)(1L << 30):0.0} GB"
        : b >= 1L << 20 ? $"{b / (double)(1L << 20):0.0} MB"
        : $"{b / 1024.0:0} KB";

    /// <summary>
    /// **مرآة كاملة** إلى مسار يحدّده المالك (قرص خارجي عادةً): قاعدة + كل الملفات.
    /// </summary>
    /// <remarks>
    /// تُضيف ولا تُكرّر: الموجود بالحجم نفسه يُتخطّى، فالمرة الأولى تنسخ الأرشيف كاملاً
    /// والمرات التالية دقائق. **لا مسار افتراضي** — يُدخله المالك في كل مرة (قراره).
    /// </remarks>
    [HttpPost("mirror")]
    public ActionResult<JobResponse> Mirror(MirrorRequest req)
    {
        backup.ValidateMirrorTarget(req.TargetPath);
        var target = req.TargetPath;
        var job = jobs.Start("mirror", "مرآة كاملة إلى قرص خارجي", current, async (sp, progress, ct) =>
        {
            var r = await sp.GetRequiredService<IBackupService>().MirrorAsync(target, ct, progress);
            progress.Succeed($"المرآة اكتملت في {r.TargetPath} — نُسخ {r.Copied} ملفاً، وتُخطّي {r.Skipped} موجوداً سلفاً."
                + (r.DatabaseOk ? "" : $" ⚠️ لكن قاعدة البيانات لم تُنسخ: {r.Note}"));
            return r;
        });
        return Accepted(JobResponse.From(job));
    }

    /// <summary>استعادة من مرآة — تدميرية، تتطلب كلمة التأكيد نفسها.</summary>
    [HttpPost("mirror/restore")]
    public ActionResult<JobResponse> RestoreMirror(MirrorRestoreRequest req)
    {
        backup.EnsureMirrorRestorable(req.SourcePath, req.Confirmation);
        var (source, confirmation) = (req.SourcePath, req.Confirmation);
        var job = jobs.Start("mirror-restore", "استعادة من مرآة", current, async (sp, progress, ct) =>
        {
            var r = await sp.GetRequiredService<IBackupService>()
                .RestoreFromMirrorAsync(source, confirmation, ct, progress);
            progress.Succeed(r.Message);
            return r;
        });
        return Accepted(JobResponse.From(job));
    }

    /// <summary>استعادة نسخة احتياطية — عملية تدميرية تتطلب كلمة تأكيد في الجسم.</summary>
    [HttpPost("{id:int}/restore")]
    public async Task<ActionResult<JobResponse>> Restore(int id, RestoreBackupRequest req, CancellationToken ct)
    {
        await backup.EnsureRestorableAsync(id, req.Confirmation, req.Secret, ct);
        var (confirmation, secret) = (req.Confirmation, req.Secret);
        var job = jobs.Start("restore", "استعادة نسخة احتياطية", current, async (sp, progress, stop) =>
        {
            // رسالة النجاح (ومعها فجوة المرفقات إن وُجدت) تكتبها الخدمة نفسها.
            await sp.GetRequiredService<IBackupService>().RestoreAsync(id, confirmation, secret, stop, progress);
            return null;
        });
        return Accepted(JobResponse.From(job));
    }

    // ════════ استعادة نسخةٍ من جهاز المستخدم (ADR-055) — رفعٌ بقطع ثم فحصٌ خلفيّ ════════
    //
    // 🐛 **بلاغ المالك (2026-09-24)**: لا طريق لاستعادة نسخةٍ أُخذت على جهازٍ آخر. الآن: تبدأ الرفع ·
    //    تُرسل القطع بالترتيب (≤ 32 ميغا — حدّ Cloudflare 100) · ثم «اكتمل» فتُفحص في الخلفية وتصير
    //    نسخةً في القائمة. **والاستعادة بعدها بالزرّ القائم** بضماناته كلّها.

    /// <summary>يبدأ رفع نسخة — يفحص الاسم والحجم ومساحة القرص **قبل** أوّل بايت.</summary>
    [HttpPost("uploads")]
    public ActionResult<UploadSession> StartUpload(StartBackupUploadRequest req) =>
        uploads.Start(req.FileName, req.SizeBytes);

    /// <summary>قطعةٌ بالترتيب — الجسم بايتاتٌ خامّ (<c>application/octet-stream</c>).</summary>
    /// <remarks>⚠️ **حدُّ الطلب مرفوعٌ هنا وحدها** — الافتراض (~28 ميغا) أصغر من القطعة.</remarks>
    [HttpPut("uploads/{uploadId}/chunks/{index:int}")]
    [RequestSizeLimit(BackupUploadService.MaxChunkRequestBytes)]
    public async Task<ActionResult<UploadSession>> UploadChunk(string uploadId, int index, CancellationToken ct) =>
        await uploads.AppendAsync(uploadId, index, Request.Body, ct);

    /// <summary>اكتمل الرفع — يُفحص الملف **في الخلفية** (فكُّ القاعدة وقراءة ترويستها قد يطول) ويُسجَّل.</summary>
    [HttpPost("uploads/{uploadId}/complete")]
    public ActionResult<JobResponse> CompleteUpload(string uploadId, BackupSecretRequest? req = null)
    {
        var (part, name) = uploads.EnsureComplete(uploadId);
        var secret = req?.Secret;
        backup.EnsureUploadSecret(part, secret); // خاطئٌ ⟵ 400 والرفع باقٍ: يُعاد السرّ وحده
        var job = jobs.Start("backup-upload", "فحص نسخةٍ مرفوعة", current, async (sp, progress, ct) =>
            Map(await sp.GetRequiredService<IBackupService>().ImportUploadedAsync(part, name, secret, ct, progress)));
        return Accepted(JobResponse.From(job));
    }

    /// <summary>يُلغي رفعاً ويحذف ما وصل منه.</summary>
    [HttpDelete("uploads/{uploadId}")]
    public IActionResult AbortUpload(string uploadId)
    {
        uploads.Abort(uploadId);
        return NoContent();
    }

    [HttpGet("schedule")]
    public async Task<ActionResult<BackupScheduleDto>> GetSchedule(CancellationToken ct)
        => MapSchedule(await backup.GetScheduleAsync(ct));

    [HttpPut("schedule")]
    public async Task<ActionResult<BackupScheduleDto>> UpdateSchedule(UpdateBackupScheduleRequest req, CancellationToken ct)
        => MapSchedule(await backup.UpdateScheduleAsync(new UpdateScheduleInput(req.Frequency, req.Enabled, req.Hour), ct));

    /// <summary>حذف نسخة احتياطية (السجلّ + الملف). يُمنع حذف آخر نسخة ناجحة.</summary>
    [HttpDelete("{id:int}")]
    public async Task<IActionResult> Delete(int id, CancellationToken ct)
    {
        await backup.DeleteAsync(id, ct);
        return NoContent();
    }

    // ─────────── ملفاتٌ بلا سجلّ (ADR-059) — تُعرض وتُعاد أو تُحذف بقرار السوبر أدمن ───────────

    [HttpGet("unrecorded")]
    public async Task<ActionResult<List<UnrecordedBackupDto>>> Unrecorded(CancellationToken ct)
        => (await backup.ListUnrecordedAsync(ct))
            .Select(f => new UnrecordedBackupDto(f.FileName, f.SizeBytes, f.ModifiedAtUtc, f.HasFiles, f.AppVersion, f.LastMigration, f.CreatedAtUtc, f.Problem))
            .ToList();

    [HttpPost("unrecorded/{fileName}/adopt")]
    public async Task<ActionResult<BackupRecordDto>> Adopt(string fileName, CancellationToken ct)
        => Map(await backup.AdoptUnrecordedAsync(fileName, ct));

    [HttpDelete("unrecorded/{fileName}")]
    public async Task<IActionResult> DeleteUnrecorded(string fileName, CancellationToken ct)
    {
        await backup.DeleteUnrecordedAsync(fileName, ct);
        return NoContent();
    }

    [HttpGet("{id:int}/download")]
    public async Task<IActionResult> Download(int id, CancellationToken ct)
    {
        // 🔴 **تدفّقٌ من القرص لا مصفوفةٌ في الذاكرة**: كان الملف يُقرأ كلُّه قبل أوّل بايت
        //    (فيقطعه Cloudflare بعد ~100 ثانية) ويفشل تماماً فوق 2 غيغابايت.
        var (path, _) = await backup.GetFileAsync(id, ct);
        // بلا اسم ملف عمداً: الشاشة تجلب البايتات بـXHR وتحفظها باسم النسخة من بياناتها،
        // وترويسةُ «تنزيل» تجعل مديري التحميل يختطفون الطلب فلا يصل ردّ (نفس علّة ADR-019).
        return PhysicalFile(path, path.EndsWith(BackupCrypto.Extension, StringComparison.OrdinalIgnoreCase) ? "application/octet-stream" : "application/zip");
    }

    // ⚠️ `fileExists` يمرّره القائمة وحدها — ما يُنشأ الآن (نسخة · رفع · إعادة) ملفُّه موجودٌ بالبناء.
    private static BackupRecordDto Map(BackupRecord r, bool fileExists = true) =>
        new(r.BackupRecordId, r.CreatedAt, r.CreatedByUserId, r.FileName, r.SizeBytes, r.Type, r.Scope, r.Category, r.Status, r.Note,
            fileExists, r.FileName.EndsWith(BackupCrypto.Extension, StringComparison.OrdinalIgnoreCase));

    // ════════ تشفير النسخ (ADR-072) ════════

    [HttpGet("encryption")]
    public BackupEncryptionDto Encryption([FromServices] BackupKeyStore keys)
    {
        try { var k = keys.ActiveKeys; return new(k is not null, k?.CreatedAtUtc, null); }
        catch (ConflictException e) { return new(false, null, e.Message); }
    }

    /// <summary>يصنع المفاتيح ويعيد رمز الاسترداد <b>مرّةً واحدة</b> — والتشفير لا يبدأ إلا بعد <c>confirm</c>.</summary>
    [HttpPost("encryption/prepare")]
    public async Task<PrepareEncryptionResponse> PrepareEncryption(
        PrepareEncryptionRequest req, [FromServices] BackupKeyStore keys, [FromServices] IAuthService auth, CancellationToken ct)
    {
        await auth.ConfirmPasswordAsync(current.UserId!.Value, req.AccountPassword, "كلمة مرور حسابك غير صحيحة.", ct);
        BackupCrypto.EnsurePassword(req.Password);
        return new(await Task.Run(() => keys.Prepare(req.Password), ct));
    }

    [HttpPost("encryption/confirm")]
    public async Task<BackupEncryptionDto> ConfirmEncryption(
        ConfirmEncryptionRequest req, [FromServices] BackupKeyStore keys, [FromServices] IAuditService audit, [FromServices] AppDbContext db, CancellationToken ct)
    {
        keys.Confirm(req.CodeTail ?? "");
        await AuditEncryption("BackupEncryptionOn", audit, db, ct);
        return Encryption(keys);
    }

    [HttpPost("encryption/password")]
    public async Task<IActionResult> ChangeEncryptionPassword(
        ChangeBackupPasswordRequest req, [FromServices] BackupKeyStore keys, [FromServices] IAuditService audit, [FromServices] AppDbContext db, CancellationToken ct)
    {
        await Task.Run(() => keys.ChangePassword(req.CurrentSecret, req.NewPassword), ct);
        await AuditEncryption("BackupEncryptionPassword", audit, db, ct);
        return NoContent();
    }

    /// <summary>«هل ما زلت أتذكّر الكلمة؟» — يُجرَّب اليوم لا يوم الكارثة.</summary>
    [HttpPost("encryption/test")]
    public async Task<BackupSecretKindDto> TestSecret(BackupSecretRequest req, [FromServices] BackupKeyStore keys, CancellationToken ct)
    {
        var k = keys.ActiveKeys ?? throw new ConflictException("التشفير متوقّف.");
        return new(await Task.Run(() => BackupCrypto.Identify(k.KeyId, k.Wraps, req.Secret), ct)
                   ?? throw new ValidationException(BackupCrypto.WrongSecret));
    }

    [HttpPost("encryption/disable")]
    public async Task<BackupEncryptionDto> DisableEncryption(
        DisableEncryptionRequest req, [FromServices] BackupKeyStore keys, [FromServices] IAuthService auth,
        [FromServices] IAuditService audit, [FromServices] AppDbContext db, CancellationToken ct)
    {
        await auth.ConfirmPasswordAsync(current.UserId!.Value, req.AccountPassword, "كلمة مرور حسابك غير صحيحة.", ct);
        keys.Disable();
        await AuditEncryption("BackupEncryptionOff", audit, db, ct);
        return Encryption(keys);
    }

    private static async Task AuditEncryption(string action, IAuditService audit, AppDbContext db, CancellationToken ct)
    {
        audit.Add(action, nameof(BackupRecord), null); // بلا كلمةٍ ولا رمز
        await db.SaveChangesAsync(ct);
    }

    // ════════ نسخةٌ إلى الفلاش (ADR-072) ════════

    /// <summary>الأقراص الموصولة <b>بالسيرفر</b> — عدا قرص النظام وقرص البيانات.</summary>
    [HttpGet("drives")]
    public List<BackupDrive> Drives([FromServices] BackupDrives drives) => drives.List();

    [HttpPost("drives/copy")]
    public async Task<ActionResult<JobResponse>> CopyToDrive(FlashBackupRequest req, CancellationToken ct)
    {
        var (root, scope) = (req.Root, req.Full ? BackupScope.Full : BackupScope.DbOnly);
        await backup.EnsureDriveReadyAsync(root, scope, ct);
        var job = jobs.Start("backup-flash", "نسخة إلى قرصٍ خارجيّ", current, async (sp, progress, stop) =>
        {
            progress.Succeed(await sp.GetRequiredService<IBackupService>().ToDriveAsync(root, scope, stop, progress));
            return null;
        });
        return Accepted(JobResponse.From(job));
    }

    private static BackupScheduleDto MapSchedule(BackupSchedule s) =>
        new(s.Frequency, s.Enabled, s.Hour, s.LastRunAt, s.NextRunAt);
}
