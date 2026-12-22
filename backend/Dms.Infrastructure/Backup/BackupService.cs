using System.Data;
using System.IO.Compression;
using System.Text.Json;
using Dms.Domain;
using Dms.Infrastructure.Jobs;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;

namespace Dms.Infrastructure.Backup;

public sealed record UpdateScheduleInput(BackupFrequency Frequency, bool Enabled, int Hour);

public interface IBackupService
{
    /// <summary>ينشئ نسخة احتياطية بالنطاق والتصنيف المحدّدين، ثم يقلّم النسخ الزائدة عن السقف.</summary>
    /// <param name="progress">مُبلّغ التقدّم حين تجري عمليةً خلفية — <c>null</c> للنسخة المجدولة.</param>
    Task<BackupRecord> RunAsync(BackupType type, BackupScope scope, RetentionCategory category,
        CancellationToken ct = default, IJobProgress? progress = null);

    Task<List<BackupRecord>> ListAsync(CancellationToken ct = default);

    /// <summary>هل ملفّ هذه النسخة موجودٌ على القرص؟ (ADR-062) — سجلٌّ بلا ملفٍّ ليس نسخة.</summary>
    bool FileExists(BackupRecord rec);
    Task<BackupSchedule> GetScheduleAsync(CancellationToken ct = default);
    Task<BackupSchedule> UpdateScheduleAsync(UpdateScheduleInput input, CancellationToken ct = default);

    /// <summary>مسار ملف النسخة على القرص — يُرسَل **تدفّقاً** لا يُحمَّل في الذاكرة.</summary>
    /// <remarks>
    /// 🔴 كان <c>DownloadAsync</c> يقرأ الملف كلَّه في مصفوفة قبل أن يبدأ الردّ: **يتأخّر أوّلُ
    /// بايتٍ حتى يُقرأ الملف كاملاً** (فيقطعه Cloudflare بعد ~100 ثانية)، **ويفشل تماماً فوق
    /// 2 غيغابايت** (حدّ المصفوفة في .NET).
    /// </remarks>
    Task<(string path, string fileName)> GetFileAsync(int id, CancellationToken ct = default);

    /// <summary>يحذف نسخة احتياطية (السجلّ + الملف). Hint: يُمنع حذف آخر نسخة ناجحة.</summary>
    Task DeleteAsync(int id, CancellationToken ct = default);

    /// <summary>
    /// يستعيد قاعدة البيانات والملفات من نسخة احتياطية. عملية تدميرية — تتطلب تأكيداً صريحاً.
    /// Hint: تأخذ نسخة أمان أولاً، ثم تدخل وضع الصيانة، فتستبدل القاعدة والملفات بالكامل.
    /// </summary>
    /// <param name="secret">للنسخة المشفّرة وحدها: كلمة مرور النسخ أو رمز الاسترداد (ADR-072).</param>
    Task RestoreAsync(int backupRecordId, string confirmation, string? secret = null,
        CancellationToken ct = default, IJobProgress? progress = null);

    /// <summary>
    /// فحوصُ الاستعادة **وحدها** (التأكيد · السجلّ · الملف · سلامة الأرشيف) — بلا لمس شيء.
    /// </summary>
    /// <remarks>
    /// تُنادى **قبل** بدء العملية الخلفية فيعود الخطأ فوراً (كلمة تأكيد خاطئة ⇒ 400) بدل أن
    /// يظهر فشلاً في شاشة المتابعة. و<see cref="RestoreAsync"/> تُعيدها بنفسها.
    /// </remarks>
    Task EnsureRestorableAsync(int backupRecordId, string confirmation, string? secret = null, CancellationToken ct = default);

    /// <summary>يفحص سرَّ ملفٍّ مرفوع <b>قبل</b> بدء فحصه — والخاطئ 400 والملفّ باقٍ ليُعاد السرّ بلا رفعٍ ثانٍ.</summary>
    void EnsureUploadSecret(string partPath, string? secret);

    /// <summary>نسخةٌ جديدة <b>مشفّرة</b> إلى قرصٍ موصولٍ بالسيرفر، ثم قراءتها منه للتحقّق (ADR-072).</summary>
    Task<string> ToDriveAsync(string root, BackupScope scope, CancellationToken ct = default, IJobProgress? progress = null);

    /// <summary>فحوص الفلاش وحدها (التشفير · القرص · المساحة) — قبل بدء العملية.</summary>
    Task EnsureDriveReadyAsync(string root, BackupScope scope, CancellationToken ct = default);

    /// <summary>يتحقّق من مسار المرآة (يرمي <see cref="ValidationException"/>) — قبل بدء العملية.</summary>
    void ValidateMirrorTarget(string targetPath);

    /// <summary>فحوصُ الاستعادة من مرآة وحدها — قبل بدء العملية.</summary>
    void EnsureMirrorRestorable(string sourcePath, string confirmation);

    /// <summary>
    /// **مرآة كاملة** إلى مسار يحدّده المالك: قاعدة البيانات + كل ملفات التخزين.
    /// </summary>
    /// <remarks>
    /// تُضيف ولا تُكرّر: الملف الموجود بالحجم نفسه يُتخطّى، فالمرة الأولى تنسخ 80 غيغا
    /// والمرات التالية دقائق. وهي **يدوية بقرار المالك** ووجهتها قرص خارجي.
    /// </remarks>
    Task<MirrorResult> MirrorAsync(string targetPath, CancellationToken ct = default, IJobProgress? progress = null);

    /// <summary>استعادة من مرآة — عملية تدميرية تتطلب تأكيداً صريحاً.</summary>
    /// <summary>
    /// يفحص نسخةً **مرفوعة من جهاز المستخدم** ويسجّلها في القائمة (ADR-055) — ولا يستعيدها.
    /// </summary>
    /// <remarks>
    /// الفحص: أرشيفٌ سليم فيه <c>database.bak</c> · **ترويسةُ الـbak من SQL Server نفسه** (صالحةٌ وإصدارُها
    /// لا يفوق هذا الخادم) · **وإصدارُ البرنامج وآخرُ مهاجرة** لا يفوقان هذا الخادم. أيُّ رفضٍ يحذف الملف.
    /// </remarks>
    Task<BackupRecord> ImportUploadedAsync(string partPath, string originalName, string? secret = null,
        CancellationToken ct = default, IJobProgress? progress = null);

    Task<MirrorRestoreResult> RestoreFromMirrorAsync(string sourcePath, string confirmation,
        CancellationToken ct = default, IJobProgress? progress = null);

    /// <summary>ملفاتُ نسخٍ على القرص **لا يعرفها النظام** (ADR-059) — تُعرض ولا تُمسّ.</summary>
    Task<List<UnrecordedBackup>> ListUnrecordedAsync(CancellationToken ct = default);

    /// <summary>يُعيد ملفاً بلا سجلّ إلى القائمة (بعد فحص الأرشيف والتوافق) — فيُستعاد ويُنزَّل ويُحذف كأيّ نسخة.</summary>
    Task<BackupRecord> AdoptUnrecordedAsync(string fileName, CancellationToken ct = default);

    /// <summary>يحذف ملفاً بلا سجلّ — بقرار السوبر أدمن وحده، ولا يمسّ ملفاً مسجَّلاً.</summary>
    Task DeleteUnrecordedAsync(string fileName, CancellationToken ct = default);
}

/// <summary>ملفُّ نسخةٍ على القرص بلا سجلّ — ومعه ما تقوله النسخة عن نفسها إن وُجد (`backup-info.json`).</summary>
public sealed record UnrecordedBackup(
    string FileName, long SizeBytes, DateTime ModifiedAtUtc, bool HasFiles,
    string? AppVersion, string? LastMigration, DateTime? CreatedAtUtc, string? Problem);

/// <summary>حصيلة تشغيل المرآة.</summary>
/// <param name="Copied">ملفات نُسخت (جديدة أو تغيّر حجمها).</param>
/// <param name="Skipped">ملفات موجودة سلفاً بالحجم نفسه — لم تُنسخ.</param>
public sealed record MirrorResult(
    string TargetPath, int Copied, int Skipped, long CopiedBytes, long TotalBytes, bool DatabaseOk, string? Note);

/// <summary>حصيلة الاستعادة من مرآة.</summary>
public sealed record MirrorRestoreResult(string SourcePath, int FilesRestored, string Message);

/// <summary>
/// نسخ احتياطي واستعادة.
/// النسخة = BACKUP DATABASE (.bak) [+ ملفات التخزين عند النطاق الكامل] مضغوطة في أرشيف ZIP واحد.
/// يُدار من السوبر أدمن فقط (تُفرَض الصلاحية في الـ Controller).
/// Hint: نطاق «قاعدة فقط» يجعل الرفع اليومي خفيفاً؛ سياسة الاحتفاظ تمنع تراكم النسخ للأبد.
/// </summary>
public sealed class BackupService(
    AppDbContext db, AppPaths paths, IConfiguration config, ICurrentUser current,
    IAuditService audit, IMaintenanceState maintenance, BackupKeyStore keyStore, BackupDrives drives) : IBackupService
{
    /// <summary>كلمة التأكيد المطلوبة للاستعادة (Hint: حاجز ثانٍ فوق صلاحية السوبر أدمن).</summary>
    public const string RestoreConfirmation = "استعادة";

    // ─────────────────────────── أصل النسخة وتوافقها (ADR-055) ───────────────────────────

    private string ConnectionString => config.GetConnectionString("Default")!;

    /// <summary>الإصدار الرئيسيّ لـSQL Server هنا — ثابتٌ طوال عمر الخدمة فيُحفظ بعد أوّل سؤال.</summary>
    private static int? _serverSqlMajor;

    private async Task<int> ServerSqlMajorAsync(CancellationToken ct) =>
        _serverSqlMajor ??= await BackupOriginReader.ServerSqlMajorAsync(ConnectionString, ct);

    /// <summary>ما تحمله كلُّ نسخةٍ جديدة عن نفسها — الإصدار وآخر مهاجرة وإصدار SQL Server.</summary>
    private async Task<BackupOriginReader.BackupInfo> CurrentOriginAsync(CancellationToken ct)
    {
        int? sql = null;
        try { sql = await ServerSqlMajorAsync(ct); }
        catch { /* ⚠️ غيابُه لا يُفشل نسخة — يُفحص من ترويسة الـbak عند الرفع */ }
        return new BackupOriginReader.BackupInfo(
            BackupOriginReader.CurrentAppVersion.Display,
            db.Database.GetMigrations().LastOrDefault(), sql, DateTime.UtcNow);
    }

    /// <summary>
    /// 🔴 **لا تُستعاد نسخةٌ أحدث من الخادم** — قاعدةٌ واحدة (`BackupCompatibility`) عند الرفع وقبل كل استعادة.
    /// </summary>
    /// <returns>الحكم مع رسالته (للتنبيه حين تُقبل نسخةٌ قديمة بلا إصدار).</returns>
    internal async Task<(BackupVerdict Verdict, string Message)> EnsureCompatibleAsync(BackupOrigin origin, CancellationToken ct)
    {
        var result = BackupCompatibility.Check(origin, BackupOriginReader.CurrentAppVersion,
            db.Database.GetMigrations().ToList(), await ServerSqlMajorAsync(ct));
        if (!BackupCompatibility.Allows(result.Verdict)) throw new ValidationException(result.Message);
        return result;
    }

    public async Task<BackupRecord> RunAsync(
        BackupType type, BackupScope scope, RetentionCategory category,
        CancellationToken ct = default, IJobProgress? progress = null)
    {
        var (zipName, size, status, note) = await CreateArchiveAsync(scope, ct, progress);

        var record = new BackupRecord
        {
            CreatedAt = DateTime.UtcNow,
            CreatedByUserId = current.UserId,
            FileName = zipName,
            SizeBytes = size,
            Type = type,
            Scope = scope,
            Category = category,
            Status = status,
            Note = note,
        };
        db.BackupRecords.Add(record);
        audit.Add("Backup", nameof(BackupRecord), null, $"نسخة {category}/{scope} ({status})", null);
        await db.SaveChangesAsync(ct);

        // Hint: نقلّم بعد النجاح فقط — لا نحذف نسخاً قديمة سليمة لإفساح المجال لنسخة فشلت.
        if (status == BackupStatus.Success)
            await PruneAsync(category, ct);

        return record;
    }

    // ─────────────────────────── إنشاء الأرشيف (بلا كتابة في القاعدة) ───────────────────────────

    /// <summary>
    /// ينشئ أرشيف ZIP على القرص ويعيد بياناته. لا يكتب في قاعدة البيانات.
    /// Hint: مفصول عن RunAsync ليستخدمه مسار الاستعادة أيضاً (نسخة الأمان قبل الاستبدال) —
    /// حيث لا يصحّ الاعتماد على سجلّ قاعدة سيُستبدَل بعد لحظات.
    /// </summary>
    /// <param name="stagePrefix">بادئةٌ لوصف المرحلة (مثل «نسخة الأمان: ») حين تكون النسخة جزءاً من عمليةٍ أكبر.</param>
    private async Task<(string zipName, long size, BackupStatus status, string? note)> CreateArchiveAsync(
        BackupScope scope, CancellationToken ct, IJobProgress? progress = null, string stagePrefix = "")
    {
        Directory.CreateDirectory(paths.BackupDir);
        var ts = FreeStamp(paths.BackupDir);
        BackupKeySet? keys;
        // 🔴 إعدادُ تشفيرٍ تالف: نسخةٌ **فاشلة صراحةً** لا مكشوفةٌ يظنّها المالك مقفلة (ADR-072).
        try { keys = keyStore.ActiveKeys; }
        catch (ConflictException e) { return ($"backup-{ts}{BackupCrypto.Extension}", 0, BackupStatus.Failed, e.Message); }

        var zipName = $"backup-{ts}{(keys is null ? ".zip" : BackupCrypto.Extension)}";
        var (size, status, note, _) = await WriteArchiveAsync(Path.Combine(paths.BackupDir, zipName), ts, keys, scope, ct, progress, stagePrefix);
        return (zipName, size, status, note);
    }

    /// <summary>ختمُ وقتٍ <b>لا يحمله ملفٌّ في المجلد</b>.</summary>
    /// <remarks>
    /// 🔴 الاسم بالثانية: نسخةُ الأمان أُخذت في ثانية النسخة نفسها <b>فكُتبت فوق النسخة التي تُستعاد</b> (كشفه
    /// <c>backup-encryption-e2e</c>). فالاسم يتقدّم ثانيةً حتى يخلو، والكتابة <c>CreateNew</c> لا <c>Create</c>.
    /// </remarks>
    public static string FreeStamp(string dir, DateTime? now = null)
    {
        for (var t = now ?? DateTime.Now; ; t = t.AddSeconds(1))
        {
            var ts = t.ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture);
            if (!Directory.Exists(dir) || !Directory.EnumerateFiles(dir, $"*-{ts}.*").Any()) return ts;
        }
    }

    /// <summary>يكتب الأرشيف في <paramref name="zipPath"/> — مشفّراً أثناء كتابته إن وُجدت المفاتيح، بلا أرشيفٍ مكشوف على القرص.</summary>
    private async Task<(long size, BackupStatus status, string? note, byte[]? dataKey)> WriteArchiveAsync(
        string zipPath, string ts, BackupKeySet? keys, BackupScope scope, CancellationToken ct, IJobProgress? progress, string stagePrefix)
    {
        byte[]? dataKey = null;
        var bakPath = Path.Combine(paths.BackupDir, $"db-{ts}.bak");

        var status = BackupStatus.Success;
        string? note = null;
        var origin = await CurrentOriginAsync(ct);

        // 1) نسخ قاعدة البيانات (على اتصال مستقل لتفادي استراتيجية إعادة المحاولة/المعاملات).
        progress?.Report(stagePrefix + "نسخ قاعدة البيانات");
        try
        {
            await BackupDatabaseAsync(bakPath, compression: true, ct);
        }
        catch (Exception)
        {
            // بعض إصدارات SQL Server (Express/LocalDB) لا تدعم COMPRESSION — أعد المحاولة بدونها.
            try
            {
                await BackupDatabaseAsync(bakPath, compression: false, ct);
            }
            catch (Exception ex2)
            {
                status = BackupStatus.Failed;
                note = "تعذّر نسخ قاعدة البيانات: " + ex2.Message;
            }
        }

        // 2) ضغط (نسخة القاعدة إن وُجدت + ملفات التخزين عند النطاق الكامل فقط) في أرشيف واحد.
        try
        {
            using var zip = keys is null
                ? ZipFile.Open(zipPath, ZipArchiveMode.Create)
                : new ZipArchive(BackupCrypto.OpenWrite(new FileStream(zipPath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20), keys,
                    new SealedBackupInfo(origin.AppVersion, origin.LastMigration, origin.SqlMajorVersion, origin.CreatedAtUtc, scope == BackupScope.Full),
                    out dataKey), ZipArchiveMode.Create);
            if (File.Exists(bakPath))
                zip.CreateEntryFromFile(bakPath, "database.bak", CompressionLevel.Optimal);

            // Hint: النطاق «قاعدة فقط» يتخطّى الملفات — الوثائق لا تتغيّر بعد إنشائها، فنسخها يومياً هدر.
            if (scope == BackupScope.Full && Directory.Exists(paths.StorageRoot))
            {
                // ⚠️ **القائمة تُجمع أوّلاً** لتُعرف النسبة — قراءةُ أسماءٍ لا محتوى، فكلفتها ضئيلة.
                var files = Directory.EnumerateFiles(paths.StorageRoot, "*", SearchOption.AllDirectories).ToList();
                for (var i = 0; i < files.Count; i++)
                {
                    // ⚠️ **الإلغاء يُفحص بين الملفات** (عند إيقاف الخدمة) — لا في منتصف ملف.
                    ct.ThrowIfCancellationRequested();
                    progress?.Report($"{stagePrefix}ضغط الملفات ({i + 1} من {files.Count})",
                        (int)((i + 1) * 100L / files.Count));
                    var rel = "files/" + Path.GetRelativePath(paths.StorageRoot, files[i]).Replace('\\', '/');
                    zip.CreateEntryFromFile(files[i], rel, CompressionLevel.Optimal);
                }
            }

            // ⚠️ **بيان الملفات — يُكتب في كل نسخة مهما كان نطاقها.**
            //
            // نسخةُ «قاعدة فقط» لا تحوي المرفقات، فاستعادتها تُنتج نظاماً سليم البيانات
            // **وكل زرّ مرفق فيه يقول «الملف غير موجود»** — عطلٌ صامت يُكتشف بعد أسابيع
            // ملفاً ملفاً. البيان يجعل النظام قادراً على قول: «استُعيدت القاعدة، و٦٤٣٢ ملفاً
            // مفقود — استعدها من نسختك الكاملة». **كشفُ حساب لا حماية**، وهذا دوره بالضبط.
            //
            // Hint: المسار والحجم يكفيان لكشف الفقد، ولا نحسب بصمة تجزئة — على 80 غيغا
            //       تستغرق دقائق طويلة في كل نسخة يومية مقابل فائدة لا نحتاجها هنا.
            WriteManifest(zip, paths.StorageRoot);
            // 🏷️ **أصلُ النسخة** (ADR-055) — به يُرفض استعادتها فوق برنامجٍ أقدم منها.
            BackupOriginReader.Write(zip, origin);
            // 🔑 مفاتيح ختم QR — في المشفّرة وحدها: بلاها لا يُتحقَّق من الكتب المطبوعة إن تلف السيرفر.
            if (keys is not null) WriteServerKeys(zip);
        }
        catch (Exception ex)
        {
            status = BackupStatus.Failed;
            note = (note is null ? "" : note + " | ") + "تعذّر ضغط الملفات: " + ex.Message;
        }
        finally
        {
            if (File.Exists(bakPath)) File.Delete(bakPath);
        }

        var size = File.Exists(zipPath) ? new FileInfo(zipPath).Length : 0;
        return (size, status, note, dataKey);
    }

    // ─────────────────────────── التشفير (ADR-072) ───────────────────────────

    private const string ServerKeysName = "server-keys.json";
    private static readonly string[] ServerKeyNames = ["PrivateKeyBase64", "PublicKeyBase64", "PublicBaseUrl"];

    private void WriteServerKeys(ZipArchive zip)
    {
        var qr = ServerKeyNames.ToDictionary(n => n, n => config[$"QrSigning:{n}"] ?? "");
        using var s = zip.CreateEntry(ServerKeysName, CompressionLevel.Optimal).Open();
        JsonSerializer.Serialize(s, new Dictionary<string, object> { ["QrSigning"] = qr }, new JsonSerializerOptions { WriteIndented = true });
    }

    /// <summary>تنبيهٌ حين يختلف مفتاح الختم في النسخة عن مفتاح هذا السيرفر — <b>ولا يُبدَّل تلقائياً</b>.</summary>
    private string ServerKeysWarning(string plainZip)
    {
        try
        {
            using var zip = ZipFile.OpenRead(plainZip);
            if (zip.GetEntry(ServerKeysName) is not { } entry) return "";
            using var s = entry.Open();
            using var doc = JsonDocument.Parse(s);
            var saved = doc.RootElement.GetProperty("QrSigning").GetProperty("PublicKeyBase64").GetString();
            return string.IsNullOrEmpty(saved) || saved == config["QrSigning:PublicKeyBase64"] ? ""
                : " ⚠️ مفتاح ختم الكتب في هذه النسخة يختلف عن مفتاح هذا السيرفر. إن كان هذا السيرفر بديلاً عن القديم فأخرج server-keys.json "
                  + "بأداة فكّ النسخ وضع ما فيه في إعداد السيرفر — وإلا لن يُتحقَّق من الكتب المطبوعة سابقاً.";
        }
        catch (Exception e) when (e is InvalidDataException or IOException or JsonException or KeyNotFoundException or InvalidOperationException) { return ""; }
    }

    private static bool IsSealed(string path)
    {
        try { return BackupCrypto.IsSealed(path); } catch (IOException) { return false; }
    }

    /// <summary>أصلُ النسخة — من الترويسة المكشوفة للمشفّرة، ومن داخل الأرشيف لغيرها.</summary>
    private static BackupOrigin OriginOf(string path) => IsSealed(path)
        ? BackupCrypto.ReadHeader(path).Info is var i ? new BackupOrigin(AppVersion.Parse(i.AppVersion), i.LastMigration, i.SqlMajorVersion) : null!
        : BackupOriginReader.FromZip(path);

    /// <summary>مفتاح الملفّ — <c>null</c> لغير المشفّر. ويرمي إن غاب السرّ أو أخطأ.</summary>
    private static byte[]? UnlockFile(string path, string? secret)
    {
        if (!IsSealed(path)) return null;
        if (string.IsNullOrWhiteSpace(secret))
            throw new ValidationException("هذه النسخة مشفّرة — اكتب كلمة مرور النسخ أو رمز الاسترداد.");
        try { return BackupCrypto.Unlock(BackupCrypto.ReadHeader(path), secret) ?? throw new ValidationException(BackupCrypto.WrongSecret); }
        catch (SealedBackupException e) { throw new ValidationException(e.Message); }
    }

    public void EnsureUploadSecret(string partPath, string? secret) => UnlockFile(partPath, secret);

    /// <summary>أرشيفٌ يُقرأ: المشفّر يُفكّ إلى ملفٍّ مؤقت <b>يحذفه المنادي</b>، وغيرُه هو نفسه.</summary>
    /// <remarks>🔑 الفكُّ كاملاً يتحقّق من كل بايت — فالتلف يظهر <b>قبل</b> أن يُلمس شيء.</remarks>
    private async Task<string> PlainArchiveAsync(string path, byte[]? dataKey, CancellationToken ct, IJobProgress? progress)
    {
        if (dataKey is null) return path;
        var plain = Path.Combine(paths.BackupDir, $"unsealed-{Guid.NewGuid():N}.tmp");
        try
        {
            var total = Math.Max(1, new FileInfo(path).Length);
            await Task.Run(() =>
            {
                using var i = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20);
                using var o = new FileStream(plain, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 20);
                BackupCrypto.Decrypt(i, o, dataKey, done => progress?.Report("فكّ تشفير النسخة", (int)(done * 100 / total)), ct);
            }, ct);
            return plain;
        }
        catch (Exception e)
        {
            TryDelete(plain);
            if (e is SealedBackupException) throw new ValidationException(e.Message);
            throw;
        }
    }

    private static void TryDelete(string? path)
    {
        try { if (path is not null && File.Exists(path)) File.Delete(path); } catch { /* أفضل جهد */ }
    }

    // ─────────────────────────── نسخةٌ إلى الفلاش (ADR-072) ───────────────────────────

    public async Task EnsureDriveReadyAsync(string root, BackupScope scope, CancellationToken ct = default)
    {
        // 🔴 الفلاش يضيع — فلا تُكتب عليه نسخةٌ مكشوفة إطلاقاً.
        if (keyStore.ActiveKeys is null)
            throw new ValidationException("فعّل تشفير النسخ أوّلاً — الفلاش يضيع بسهولة، والنسخة المكشوفة يفتحها مَن يجده.");
        var drive = drives.Require(root);
        long bytes = await db.Database.SqlQueryRaw<long>("SELECT ISNULL(SUM(CAST(FILEPROPERTY(name,'SpaceUsed') AS bigint)),0)*8192 AS Value FROM sys.database_files WHERE type=0").SingleAsync(ct);
        if (scope == BackupScope.Full && Directory.Exists(paths.StorageRoot))
            bytes += new DirectoryInfo(paths.StorageRoot).EnumerateFiles("*", SearchOption.AllDirectories).Sum(f => f.Length);
        BackupDrives.EnsureRoom(drive, bytes);
    }

    public async Task<string> ToDriveAsync(string root, BackupScope scope, CancellationToken ct = default, IJobProgress? progress = null)
    {
        await EnsureDriveReadyAsync(root, scope, ct);
        var drive = drives.Require(root);
        var dir = Path.Combine(drive.Root, BackupDrives.Folder);
        var ts = FreeStamp(dir);
        var final = Path.Combine(dir, $"backup-{ts}{BackupCrypto.Extension}");
        var partial = final + ".partial"; // نُزع الفلاش في منتصفها ⟵ لا يبقى ملفٌّ يبدو نسخةً سليمة
        try
        {
            Directory.CreateDirectory(dir);
            var (size, status, note, key) = await WriteArchiveAsync(partial, ts, keyStore.ActiveKeys, scope, ct, progress, "");
            if (status != BackupStatus.Success || key is null) throw new ConflictException("لم تكتمل النسخة على القرص: " + (note ?? "سببٌ غير معروف"));

            await Task.Run(() =>
            {
                using var i = UncachedFile.OpenRead(partial);
                BackupCrypto.Decrypt(i, Stream.Null, key, done => progress?.Report("التحقّق من النسخة على القرص", (int)(done * 100 / Math.Max(1, size))), ct);
            }, ct);
            File.Move(partial, final);
            CopyTool(dir);

            audit.Add("BackupFlash", nameof(BackupRecord), null,
                $"نسخةٌ مشفّرة إلى {drive.Root} ({drive.Label}) — {(scope == BackupScope.Full ? "كاملة" : "قاعدة فقط")} · {BackupUploadService.Size(size)}", null);
            await db.SaveChangesAsync(CancellationToken.None);
            return $"اكتملت النسخة على {drive.Root} ({BackupUploadService.Size(size)}) وقُرئت منه وتبيّنت سليمة. أخرج القرص بأمان من ويندوز قبل نزعه.";
        }
        catch (Exception e)
        {
            TryDelete(partial);
            if (e is SealedBackupException) throw new ConflictException("كُتبت النسخة لكن قراءتها من القرص فشلت — القرص تالفٌ غالباً، فلا تعتمد عليه.");
            if (e is IOException or UnauthorizedAccessException) throw new ConflictException("تعذّرت الكتابة على القرص: " + e.Message);
            throw;
        }
    }

    /// <summary>أداة الفكّ بجوار النسخة — فتُفتح على أيّ حاسبةٍ بلا النظام. وغيابُها لا يُفشل النسخة.</summary>
    private static void CopyTool(string dir)
    {
        try
        {
            var tool = new FileInfo(Path.Combine(AppContext.BaseDirectory, "tools", "DMS-Decrypt.exe"));
            var dest = new FileInfo(Path.Combine(dir, tool.Name));
            if (tool.Exists && (!dest.Exists || dest.Length != tool.Length)) tool.CopyTo(dest.FullName, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { /* النسخة أهمّ من الأداة */ }
    }

    private async Task BackupDatabaseAsync(string bakPath, bool compression, CancellationToken ct)
    {
        var connStr = config.GetConnectionString("Default")!;
        var dbName = new SqlConnectionStringBuilder(connStr).InitialCatalog;
        await using var conn = new SqlConnection(connStr);
        await conn.OpenAsync(ct);
        await using var cmd = conn.CreateCommand();
        var options = compression ? "WITH INIT, FORMAT, COMPRESSION" : "WITH INIT, FORMAT";
        cmd.CommandText = $"BACKUP DATABASE [{dbName}] TO DISK = @path {options}";
        cmd.Parameters.Add(new SqlParameter("@path", bakPath));
        cmd.CommandTimeout = 300;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    // ─────────────────────────── سياسة الاحتفاظ (التقليم) ───────────────────────────

    /// <summary>
    /// يحذف النسخ الناجحة الزائدة عن سقف التصنيف (الأقدم أولاً) — سجلّاً وملفّاً.
    /// Hint: يقتصر على تصنيف واحد حتى لا تؤثر النسخ اليومية على الشهرية. يحذف ملفات backup-*.zip فقط.
    /// </summary>
    private async Task PruneAsync(RetentionCategory category, CancellationToken ct)
    {
        var keep = BackupRetention.KeepFor(category);

        // النسخ الناجحة لهذا التصنيف، الأحدث أولاً. لا نحذف الفاشلة (لا ملفات لها غالباً) ولا نعدّها.
        var records = await db.BackupRecords
            .Where(r => r.Category == category && r.Status == BackupStatus.Success)
            .OrderByDescending(r => r.CreatedAt)
            .ToListAsync(ct);

        var toDelete = records.Skip(keep).ToList();
        if (toDelete.Count == 0) return;

        foreach (var rec in toDelete)
        {
            try
            {
                var path = Path.Combine(paths.BackupDir, rec.FileName);
                // حارس أمان: لا نحذف إلا ملفات النسخ بنمطها المعروف داخل مجلد النسخ (`backup-…` و`uploaded-…`).
                if (File.Exists(path) && BackupFiles.IsBackupFileName(Path.GetFileName(rec.FileName)))
                    File.Delete(path);
            }
            catch
            {
                // Hint: فشل حذف ملف لا يجب أن يُفشِل عملية النسخ — نُبقي السجلّ لإعادة المحاولة لاحقاً.
                continue;
            }
            db.BackupRecords.Remove(rec);
        }
        await db.SaveChangesAsync(ct);
    }

    // ─────────────────────────── الاستعادة ───────────────────────────

    public async Task EnsureRestorableAsync(int backupRecordId, string confirmation, string? secret = null, CancellationToken ct = default)
        => await ProbeRestoreAsync(backupRecordId, confirmation, secret, ct);

    /// <summary>فحوص الاستعادة — وتعيد ما تحتاجه الاستعادة نفسها (السجلّ ومسار الأرشيف ومحتواه).</summary>
    private async Task<(BackupRecord rec, string zipPath, bool hasFiles, byte[]? dataKey)> ProbeRestoreAsync(
        int backupRecordId, string confirmation, string? secret, CancellationToken ct)
    {
        if (!string.Equals(confirmation?.Trim(), RestoreConfirmation, StringComparison.Ordinal))
            throw new ValidationException($"للتأكيد، أرسل كلمة «{RestoreConfirmation}» في حقل التأكيد.");

        var rec = await db.BackupRecords.FirstOrDefaultAsync(r => r.BackupRecordId == backupRecordId, ct)
                  ?? throw new NotFoundException("سجلّ النسخة غير موجود.");
        if (rec.Status != BackupStatus.Success)
            throw new ValidationException("لا يمكن الاستعادة من نسخة فاشلة.");

        var zipPath = Path.Combine(paths.BackupDir, rec.FileName);
        if (!File.Exists(zipPath))
            throw new NotFoundException("ملف النسخة غير موجود على الخادم.");

        _ = keyStore.ActiveKeys; // إعدادُ تشفيرٍ تالف يُفشل نسخة الأمان — فيُقال هنا قبل أن يُلمس شيء

        // 🔒 المشفّرة (ADR-072): السرّ والتوافق هنا فوراً، وسلامةُ محتواها بفكّها كاملةً قبل نسخة الأمان.
        if (UnlockFile(zipPath, secret) is { } key)
        {
            await EnsureCompatibleAsync(OriginOf(zipPath), ct);
            return (rec, zipPath, BackupCrypto.ReadHeader(zipPath).Info.HasFiles, key);
        }

        // تحقّق مبكر من سلامة الأرشيف قبل لمس أي شيء.
        bool hasDb, hasFiles;
        try
        {
            using var probe = ZipFile.OpenRead(zipPath);
            hasDb = probe.GetEntry("database.bak") is not null;
            hasFiles = probe.Entries.Any(e => e.FullName.StartsWith("files/", StringComparison.Ordinal));
        }
        catch (Exception ex)
        {
            throw new ValidationException("أرشيف النسخة تالف أو غير قابل للقراءة: " + ex.Message);
        }
        if (!hasDb)
            throw new ValidationException("الأرشيف لا يحتوي نسخة قاعدة بيانات (database.bak).");

        // 🔴 **قبل أن يُلمس شيء** (ADR-055): نسخةٌ من إصدارٍ أحدث تُرفض هنا — فتعود رسالةً فوراً
        //    بدل قاعدةٍ متقدّمةٍ على الكود. (والنسخ المرفوعة فُحصت عند رفعها أيضاً، ومعها ترويسة الـbak.)
        await EnsureCompatibleAsync(BackupOriginReader.FromZip(zipPath), ct);

        return (rec, zipPath, hasFiles, null);
    }

    public async Task RestoreAsync(int backupRecordId, string confirmation, string? secret = null,
        CancellationToken ct = default, IJobProgress? progress = null)
    {
        progress?.Report("التحقّق من النسخة");
        var (rec, sealedPath, hasFiles, dataKey) = await ProbeRestoreAsync(backupRecordId, confirmation, secret, ct);
        var zipPath = await PlainArchiveAsync(sealedPath, dataKey, ct, progress);
        try { await RestoreArchiveAsync(rec, zipPath, hasFiles, ct, progress); }
        finally { if (zipPath != sealedPath) TryDelete(zipPath); }
    }

    private async Task RestoreArchiveAsync(BackupRecord rec, string zipPath, bool hasFiles, CancellationToken ct, IJobProgress? progress)
    {
        var backupRecordId = rec.BackupRecordId;
        var keysWarning = ServerKeysWarning(zipPath);

        // عدد الملفات التي تتوقّعها القاعدة المُستعادة ولا وجود لها على القرص (نسخة بلا ملفات).
        var missingFiles = 0;

        var userId = current.UserId;
        var restoreUserId = userId; // نحتفظ به لتسجيله بعد عودة القاعدة (الجلسة تنقطع أثناء الاستعادة).

        // Hint: نسخة أمان كاملة قبل أي استبدال — تجعل الاستعادة نفسها قابلة للتراجع. تُنشأ قبل وضع الصيانة
        //       لأنها تحتاج القاعدة متصلة، وسجلّها في القاعدة سيُستبدَل فنعيد تسجيله بعد الاستعادة.
        // ⚠️ **الإلغاء مسموحٌ هنا وحده** — قبل أن يُلمس شيء.
        var (safetyZip, safetySize, safetyStatus, safetyNote) =
            await CreateArchiveAsync(BackupScope.Full, ct, progress, "نسخة الأمان: ");

        // 🔴 **من هنا لا إلغاء إطلاقاً** (`CancellationToken.None`): استعادةٌ تنقطع بعد أن
        //    تبدأ تترك القاعدة **مستبدَلةً نصفَ استبدال** أو مقفلةً — وهو أسوأ من أيّ انتظار.
        var none = CancellationToken.None;
        var tempDir = Path.Combine(paths.BackupDir, $"restore-{DateTime.Now:yyyyMMdd-HHmmss}");
        maintenance.Enter("جارٍ استعادة نسخة احتياطية — النظام متوقّف مؤقتاً.");
        try
        {
            progress?.Report("فكّ أرشيف النسخة");
            Directory.CreateDirectory(tempDir);
            ZipFile.ExtractToDirectory(zipPath, tempDir);
            var bakPath = Path.Combine(tempDir, "database.bak");

            progress?.Report("استعادة قاعدة البيانات");
            await RestoreDatabaseAsync(bakPath, none);

            // استبدال ملفات التخزين — فقط إن كانت النسخة كاملة (تحوي مجلد files/).
            // Hint: نسخة «قاعدة فقط» لا تلمس الملفات إطلاقاً، فتبقى الملفات الحالية كما هي.
            if (hasFiles)
            {
                progress?.Report("استعادة الملفات");
                RestoreStorageFiles(Path.Combine(tempDir, "files"));
            }
            else
                // نسخة بلا ملفات: نقيس الفجوة بين ما تتوقّعه القاعدة المُستعادة وما هو موجود.
                missingFiles = CountMissingFromManifest(Path.Combine(tempDir, ManifestName));
        }
        finally
        {
            maintenance.Exit();
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true); } catch { /* تنظيف أفضل جهد */ }
        }

        // Hint: أمر SINGLE_USER WITH ROLLBACK IMMEDIATE قتل كل اتصالات القاعدة بما فيها المجمّعة (pool).
        //       نُفرّغ التجمّع حتى لا يعيد EF استخدام اتصال ميت في الكتابة التالية (وإلا رمى خطأ اتصال).
        SqlConnection.ClearAllPools();

        // Hint: النسخة قد تكون أقدم من إصدار التطبيق الحالي (مخطّط قديم بلا أعمدة أُضيفت لاحقاً).
        //       نرقّي المخطّط لأحدث migration بعد الاستعادة — عملية عديمة الأثر إن كانت النسخة محدّثة أصلاً،
        //       وتنقذ البيانات من نسخة قديمة إن كانت أقدم. بدونها تفشل أي كتابة تعتمد على عمود جديد.
        progress?.Report("ترقية المخطّط وتسجيل الاستعادة");
        await db.MigrateAndBackfillAsync(none);

        // Hint: بعد استبدال القاعدة بالكامل صار متتبّع التغييرات قديماً — يتعقّب كياناً (سجلّ النسخة المُحمَّل
        //       في البداية) لم يعُد يطابق الحالة الجديدة. نُفرّغه حتى لا يتعارض مع الكتابة التالية.
        db.ChangeTracker.Clear();

        // بعد عودة القاعدة إلى الحالة المُستعادة: أعِد تسجيل نسخة الأمان (سجلّها القديم اختفى بالاستبدال)
        // ودوّن حدث الاستعادة في سجلّ التدقيق — كلاهما يُكتب في القاعدة المُستعادة.
        db.BackupRecords.Add(new BackupRecord
        {
            CreatedAt = DateTime.UtcNow,
            CreatedByUserId = restoreUserId,
            FileName = safetyZip,
            SizeBytes = safetySize,
            Type = BackupType.Manual,
            Scope = BackupScope.Full,
            Category = RetentionCategory.Manual,
            Status = safetyStatus,
            Note = "نسخة أمان تلقائية قبل الاستعادة" + (safetyNote is null ? "" : " | " + safetyNote),
        });
        // ⚠️ الفجوة تُدوَّن في التدقيق **صراحةً**: استعادةٌ تُبلّغ «نجحت» بينما آلاف المرفقات
        //    مفقودة هي أخطر من فشلٍ صريح — لأنها تُطمئن المالك زوراً.
        var missingNote = missingFiles > 0
            ? $" | ⚠️ {missingFiles} ملف مرفق مفقود — استعِدها من النسخة الكاملة"
            : "";
        audit.Add("Restore", nameof(BackupRecord), backupRecordId.ToString(),
            $"تمت الاستعادة من {rec.FileName} (نسخة أمان: {safetyZip}){missingNote}", null);
        await db.SaveChangesAsync(none);

        // ⚠️ **والفجوة تُقال للمالك في رسالة النجاح نفسها** لا في سجلّ التدقيق وحده.
        progress?.Succeed($"تمت الاستعادة من {rec.FileName}، وأُنشئت نسخة أمان تلقائية قبل الاستبدال."
            + (missingFiles > 0 ? $" ⚠️ {missingFiles} ملفاً مرفقاً مفقود — استعِدها من نسخةٍ كاملة." : "") + keysWarning);
    }

    /// <summary>
    /// يستعيد قاعدة البيانات من ملف .bak عبر اتصال master، مع MOVE للمسارات الحالية.
    /// Hint: نأخذ القاعدة إلى SINGLE_USER (ROLLBACK IMMEDIATE يُنهي أي جلسات عالقة)، ثم RESTORE WITH REPLACE،
    ///       ثم نعيدها MULTI_USER دائماً في finally حتى لا تبقى مقفلة عند أي خطأ.
    ///       MOVE يجعل الاستعادة تعمل حتى على جهاز جديد (مسارات ملفات مختلفة) — لاختبار «الاستعادة على جهاز نظيف».
    /// </summary>
    private async Task RestoreDatabaseAsync(string bakPath, CancellationToken ct)
    {
        var connStr = config.GetConnectionString("Default")!;
        var builder = new SqlConnectionStringBuilder(connStr);
        var dbName = builder.InitialCatalog;
        builder.InitialCatalog = "master"; // لا نتصل بالقاعدة التي سنستبدلها.

        await using var conn = new SqlConnection(builder.ConnectionString);
        await conn.OpenAsync(ct);

        // 1) اقرأ الأسماء المنطقية للملفات داخل النسخة (بيانات + سجلّ).
        string? logicalData = null, logicalLog = null;
        await using (var list = conn.CreateCommand())
        {
            list.CommandText = "RESTORE FILELISTONLY FROM DISK = @bak";
            list.Parameters.Add(new SqlParameter("@bak", bakPath));
            list.CommandTimeout = 120;
            await using var r = await list.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
            {
                var name = r.GetString(r.GetOrdinal("LogicalName"));
                var typ = r.GetString(r.GetOrdinal("Type")); // 'D' بيانات، 'L' سجلّ
                if (typ.Equals("D", StringComparison.OrdinalIgnoreCase)) logicalData ??= name;
                else if (typ.Equals("L", StringComparison.OrdinalIgnoreCase)) logicalLog ??= name;
            }
        }
        if (logicalData is null || logicalLog is null)
            throw new ValidationException("تعذّر قراءة بنية ملفات النسخة.");

        // 2) مسارات الملفات الحالية للقاعدة الهدف (يجب أن تكون موجودة — يُنشئها النشر عبر ef database update).
        string? targetData = null, targetLog = null;
        await using (var files = conn.CreateCommand())
        {
            files.CommandText =
                "SELECT type_desc, physical_name FROM sys.master_files WHERE database_id = DB_ID(@db)";
            files.Parameters.Add(new SqlParameter("@db", dbName));
            files.CommandTimeout = 60;
            await using var r = await files.ExecuteReaderAsync(ct);
            while (await r.ReadAsync(ct))
            {
                var typeDesc = r.GetString(0);
                var physical = r.GetString(1);
                if (typeDesc == "ROWS") targetData ??= physical;
                else if (typeDesc == "LOG") targetLog ??= physical;
            }
        }
        if (targetData is null || targetLog is null)
            throw new ValidationException(
                $"القاعدة [{dbName}] غير موجودة على الخادم. أنشئها أولاً (dotnet ef database update) ثم استعِد.");

        // 3) إغلاق حصري ثم استعادة ثم إعادة الفتح.
        await ExecAsync(conn, $"ALTER DATABASE [{dbName}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE", 120, ct);
        try
        {
            await using var restore = conn.CreateCommand();
            restore.CommandText =
                $"RESTORE DATABASE [{dbName}] FROM DISK = @bak WITH REPLACE, " +
                "MOVE @ld TO @pd, MOVE @ll TO @pl, RECOVERY";
            restore.Parameters.Add(new SqlParameter("@bak", bakPath));
            restore.Parameters.Add(new SqlParameter("@ld", logicalData));
            restore.Parameters.Add(new SqlParameter("@pd", targetData));
            restore.Parameters.Add(new SqlParameter("@ll", logicalLog));
            restore.Parameters.Add(new SqlParameter("@pl", targetLog));
            restore.CommandTimeout = 600; // الاستعادة قد تستغرق وقتاً.
            await restore.ExecuteNonQueryAsync(ct);
        }
        finally
        {
            // Hint: إعادة الفتح إلزامية حتى عند فشل الاستعادة، وإلا بقيت القاعدة مقفلة على مستخدم واحد.
            //       نتجنّب تمرير ct هنا كي لا يُلغى أمر الفكّ الحيوي.
            await ExecAsync(conn, $"ALTER DATABASE [{dbName}] SET MULTI_USER", 120, CancellationToken.None);
        }
    }

    private static async Task ExecAsync(SqlConnection conn, string sql, int timeoutSec, CancellationToken ct)
    {
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = sql;
        cmd.CommandTimeout = timeoutSec;
        await cmd.ExecuteNonQueryAsync(ct);
    }

    // ─────────────────────────── المرآة ───────────────────────────

    /// <inheritdoc/>
    /// <remarks>
    /// **لماذا مرآة لا ZIP:** النسخة الكاملة تضمّ ~80 غيغا من الأرشيف الورقي **الذي لا يتغيّر
    /// أبداً**. ضغطها في أرشيف جديد كل مرة = ساعات وتكرارٌ محض. المرآة تنسخ **الجديد فقط**.
    ///
    /// ⚠️ **تُضيف ولا تحذف — وهذا مقصود:** الحذف في النظام **ناعم دائماً**، فملفات التخزين
    /// لا تُحذف قط. فلا حاجة لمزامنة الحذف، وتركها يُلغي أخطر ما في المرايا: مرآةٌ تحذف من
    /// الوجهة قد تمحو نسختك الوحيدة إن اختلّ المصدر.
    /// </remarks>
    public void ValidateMirrorTarget(string targetPath)
        => MirrorPathValidator.Validate(targetPath, paths.StorageRoot, paths.BackupDir);

    public async Task<MirrorResult> MirrorAsync(string targetPath,
        CancellationToken ct = default, IJobProgress? progress = null)
    {
        var target = MirrorPathValidator.Validate(targetPath, paths.StorageRoot, paths.BackupDir);
        Directory.CreateDirectory(target);
        progress?.Report("نسخ قاعدة البيانات");

        // 1) قاعدة البيانات — تُستبدل كل مرة (صغيرة، وهي الجزء المتغيّر فعلاً).
        //
        // ⚠️ **تُكتب أولاً في مجلد النسخ ثم تُنقل إلى المرآة — وهذا ليس التفافاً بل ضرورة.**
        //    أمر `BACKUP DATABASE TO DISK` ينفّذه **محرّك SQL Server بحسابه هو**
        //    (`NT Service\MSSQLSERVER` غالباً) لا عملية التطبيق. فالكتابة المباشرة على قرص
        //    خارجي تفشل بـ«Operating system error 5 (Access is denied)» لأن حساب الخدمة
        //    لا يملك صلاحية عليه — **حدث فعلاً في الاختبار الحيّ**، وكان سيضرب المالك عند
        //    أول مرآة على قرص SSD خارجي: الملفات تُنسخ بنجاح والقاعدة تفشل بصمت.
        //    الحلّ: SQL يكتب حيث يستطيع، والتطبيق ينقل — وهو يملك صلاحية القرص الخارجي.
        var stagedBak = Path.Combine(paths.BackupDir, $"mirror-{DateTime.Now:yyyyMMddHHmmss}.bak");
        var bakPath = Path.Combine(target, "database.bak");
        var dbOk = true;
        string? note = null;
        try
        {
            try
            {
                await BackupDatabaseAsync(stagedBak, compression: true, ct);
            }
            catch
            {
                // Hint: بعض إصدارات SQL Express لا تدعم COMPRESSION — نُعيد بلا ضغط.
                await BackupDatabaseAsync(stagedBak, compression: false, ct);
            }

            File.Copy(stagedBak, bakPath, overwrite: true);
            // 🏷️ أصلُ المرآة بجوار قاعدتها (ADR-055) — تُفحص به قبل استعادتها.
            BackupOriginReader.Write(target, await CurrentOriginAsync(ct));
        }
        catch (Exception ex)
        {
            dbOk = false;
            note = "تعذّر نسخ قاعدة البيانات: " + ex.Message;
        }
        finally
        {
            if (File.Exists(stagedBak)) { try { File.Delete(stagedBak); } catch { /* أفضل جهد */ } }
        }

        // 2) الملفات — الجديد أو ما تغيّر حجمه فقط.
        var filesTarget = Path.Combine(target, "files");
        Directory.CreateDirectory(filesTarget);

        int copied = 0, skipped = 0;
        long copiedBytes = 0, totalBytes = 0;

        if (Directory.Exists(paths.StorageRoot))
        {
            // ⚠️ القائمة أوّلاً لتُعرف النسبة — أسماءٌ لا محتوى.
            var sources = Directory.EnumerateFiles(paths.StorageRoot, "*", SearchOption.AllDirectories).ToList();
            var done = 0;
            foreach (var src in sources)
            {
                ct.ThrowIfCancellationRequested();
                done++;
                progress?.Report($"نسخ الملفات ({done} من {sources.Count})", (int)(done * 100L / sources.Count));

                var rel = Path.GetRelativePath(paths.StorageRoot, src);
                var dest = Path.Combine(filesTarget, rel);
                var srcInfo = new FileInfo(src);
                totalBytes += srcInfo.Length;

                // المقارنة بالحجم تكفي: أسماء الملفات هنا تحمل معرّفاً فريداً ولا يُعاد
                // استخدامها، فاختلاف الحجم يعني ملفاً مختلفاً فعلاً.
                var destInfo = new FileInfo(dest);
                if (destInfo.Exists && destInfo.Length == srcInfo.Length) { skipped++; continue; }

                Directory.CreateDirectory(Path.GetDirectoryName(dest)!);
                File.Copy(src, dest, overwrite: true);
                copied++;
                copiedBytes += srcInfo.Length;
            }
        }

        audit.Add("Mirror", nameof(BackupRecord), null,
            $"مرآة إلى {target} — نُسخ {copied}، تُخطّي {skipped}", null);
        await db.SaveChangesAsync(ct);

        return new MirrorResult(target, copied, skipped, copiedBytes, totalBytes, dbOk, note);
    }

    /// <inheritdoc/>
    public void EnsureMirrorRestorable(string sourcePath, string confirmation) => ProbeMirror(sourcePath, confirmation);

    private string ProbeMirror(string sourcePath, string confirmation)
    {
        if (!string.Equals(confirmation?.Trim(), RestoreConfirmation, StringComparison.Ordinal))
            throw new ValidationException($"للتأكيد، أرسل كلمة «{RestoreConfirmation}» في حقل التأكيد.");

        var source = MirrorPathValidator.Validate(sourcePath, paths.StorageRoot, paths.BackupDir);
        if (!File.Exists(Path.Combine(source, "database.bak")))
        {
            // 🐛 **بلاغ المالك (2026-09-24)**: وجّه «استعادة من مرآة» إلى مجلدٍ فيه نسخةٌ عادية (`.zip`)
            //    فقيل له «لم يُعثر على database.bak» — صحيحٌ ولا يدلّه على شيء. المرآةُ مجلدٌ فيه
            //    `database.bak` و`files/`، والنسخةُ العادية ملفٌّ مضغوط **يُستعاد من «استعادة نسخة من جهازي»**.
            var zips = Directory.Exists(source) ? Directory.EnumerateFiles(source).Count(f => Path.GetExtension(f).ToLowerInvariant() is ".zip" or BackupCrypto.Extension) : 0;
            throw zips > 0
                ? new ValidationException(
                    $"هذا المجلد فيه نسخةٌ عادية ({zips} ملف) لا مرآة. " +
                    "استعِدها من زرّ «استعادة نسخة من جهازي» في شاشة النسخ الاحتياطي.")
                : new NotFoundException(
                    $"لم يُعثر على مرآةٍ في المسار ({source}) — المرآة مجلدٌ فيه database.bak ومجلد files، " +
                    "يُنشئه زرّ «تشغيل المرآة».");
        }

        _ = keyStore.ActiveKeys;
        // 🔴 **وتوافقُ الإصدار قبل أن يُلمس شيء** (ADR-055).
        EnsureCompatibleAsync(BackupOriginReader.FromDirectory(source), CancellationToken.None).GetAwaiter().GetResult();
        return source;
    }

    public async Task<MirrorRestoreResult> RestoreFromMirrorAsync(
        string sourcePath, string confirmation, CancellationToken ct = default, IJobProgress? progress = null)
    {
        progress?.Report("التحقّق من المرآة");
        var source = ProbeMirror(sourcePath, confirmation);
        var bakPath = Path.Combine(source, "database.bak");
        var filesDir = Path.Combine(source, "files");

        // نسخة أمان قبل أي استبدال — نفس ضمانة الاستعادة العادية.
        // ⚠️ **الإلغاء مسموحٌ هنا وحده** — قبل أن يُلمس شيء.
        var (safetyZip, safetySize, safetyStatus, safetyNote) =
            await CreateArchiveAsync(BackupScope.Full, ct, progress, "نسخة الأمان: ");
        var restoreUserId = current.UserId;

        // ⚠️ نفس علّة الكتابة بالعكس: `RESTORE DATABASE FROM DISK` يقرأه **محرّك SQL بحسابه**،
        //    وقد لا يملك صلاحية القرص الخارجي. فينقله التطبيق إلى مجلد النسخ أولاً.
        var stagedBak = Path.Combine(paths.BackupDir, $"mirror-restore-{DateTime.Now:yyyyMMddHHmmss}.bak");
        progress?.Report("نقل نسخة القاعدة من المرآة");
        File.Copy(bakPath, stagedBak, overwrite: true);

        // 🔴 **من هنا لا إلغاء إطلاقاً** — استعادةٌ تنقطع بعد أن تبدأ أسوأ من أيّ انتظار.
        var none = CancellationToken.None;
        maintenance.Enter("جارٍ الاستعادة من المرآة — النظام متوقّف مؤقتاً.");
        var restored = 0;
        try
        {
            progress?.Report("استعادة قاعدة البيانات");
            await RestoreDatabaseAsync(stagedBak, none);
            if (Directory.Exists(filesDir))
            {
                progress?.Report("استعادة الملفات");
                RestoreStorageFiles(filesDir);
                restored = Directory.EnumerateFiles(filesDir, "*", SearchOption.AllDirectories).Count();
            }
        }
        finally
        {
            maintenance.Exit();
            if (File.Exists(stagedBak)) { try { File.Delete(stagedBak); } catch { /* أفضل جهد */ } }
        }

        // ⚠️ الخطوات الثلاث بعد أي استعادة — بترتيبها (درس مكلّف سابق):
        //    تفريغ تجمّع الاتصالات (قُتلت بـSINGLE_USER) ← ترقية المخطّط (النسخة قد تكون
        //    أقدم من الكود) ← تفريغ متتبّع التغييرات (صار يتعقّب كياناتٍ من قاعدة مستبدَلة).
        SqlConnection.ClearAllPools();
        progress?.Report("ترقية المخطّط وتسجيل الاستعادة");
        await db.MigrateAndBackfillAsync(none);
        db.ChangeTracker.Clear();

        db.BackupRecords.Add(new BackupRecord
        {
            CreatedAt = DateTime.UtcNow,
            CreatedByUserId = restoreUserId,
            FileName = safetyZip,
            SizeBytes = safetySize,
            Type = BackupType.Manual,
            Scope = BackupScope.Full,
            Category = RetentionCategory.Manual,
            Status = safetyStatus,
            Note = "نسخة أمان تلقائية قبل الاستعادة من المرآة" + (safetyNote is null ? "" : " | " + safetyNote),
        });
        audit.Add("RestoreMirror", nameof(BackupRecord), null,
            $"استعادة من مرآة {source} — أُعيد {restored} ملفاً (نسخة أمان: {safetyZip})", null);
        await db.SaveChangesAsync(none);

        return new MirrorRestoreResult(source, restored,
            $"تمت الاستعادة من المرآة. أُعيد {restored} ملفاً، وأُنشئت نسخة أمان قبل الاستبدال.");
    }

    // ─────────────────────────── نسخةٌ مرفوعة من جهاز المستخدم (ADR-055) ───────────────────────────

    public async Task<BackupRecord> ImportUploadedAsync(string partPath, string originalName, string? secret = null,
        CancellationToken ct = default, IJobProgress? progress = null)
    {
        var accepted = false;
        string? plain = null;
        var isSealed = IsSealed(partPath);
        var checkBak = Path.Combine(paths.BackupDir, $"upload-check-{DateTime.Now:yyyyMMddHHmmss}-{Guid.NewGuid():N}.bak");
        try
        {
            plain = await PlainArchiveAsync(partPath, UnlockFile(partPath, secret), ct, progress);
            progress?.Report("فحص الأرشيف");
            bool hasFiles;
            try
            {
                using var zip = ZipFile.OpenRead(plain);
                var db0 = zip.GetEntry("database.bak")
                          ?? throw new ValidationException(
                              "هذا الملف ليس نسخةً احتياطية من النظام — لا يحوي نسخة قاعدة البيانات (database.bak).");
                hasFiles = zip.Entries.Any(e => e.FullName.StartsWith("files/", StringComparison.Ordinal));

                // ⚠️ **تُفكّ قاعدةُ النسخة إلى مجلد النسخ** — محرّك SQL يقرؤها بحسابه، ويكتب هناك أصلاً.
                progress?.Report("فكّ نسخة قاعدة البيانات للفحص");
                db0.ExtractToFile(checkBak, overwrite: true);
            }
            catch (InvalidDataException)
            {
                throw new ValidationException("الملف ليس أرشيفاً مضغوطاً سليماً — ربما انقطع التنزيل أو الرفع.");
            }

            progress?.Report("فحص نسخة قاعدة البيانات");
            int? bakSql;
            try { bakSql = await BackupOriginReader.BakSqlMajorAsync(ConnectionString, checkBak, ct); }
            catch (Microsoft.Data.SqlClient.SqlException ex)
            {
                // 🔑 **الترويسة يقرؤها SQL Server نفسه** — فإن رفضها فهي ليست نسخةً يمكن استعادتها هنا.
                //    (ونسخةٌ من SQL Server أحدث تُرفض هنا بخطأ الإصدار نفسه.)
                throw new ValidationException("تعذّر على SQL Server قراءة نسخة قاعدة البيانات في الملف: " + ex.Message);
            }

            // 🔑 **إصدارُ SQL من الترويسة لا مما كتبناه** — الحَكَم الصادق، ويصلح للنسخ القديمة.
            var origin = BackupOriginReader.FromZip(plain);
            origin = origin with { SqlMajorVersion = bakSql ?? origin.SqlMajorVersion };
            progress?.Report("فحص توافق الإصدار");
            var (_, verdictMessage) = await EnsureCompatibleAsync(origin, ct);

            // ✅ مقبولة — تنتقل إلى مجلد النسخ وتُسجَّل.
            // ⚠️ المشفّرة تبقى مشفّرة على القرص — الفكُّ كان للفحص وحده.
            var fileName = $"uploaded-{FreeStamp(paths.BackupDir)}{(isSealed ? BackupCrypto.Extension : ".zip")}";
            var dest = Path.Combine(paths.BackupDir, fileName);
            File.Move(partPath, dest);
            accepted = true;

            var note = $"مرفوعة من جهاز: {originalName} · {verdictMessage}";
            var rec = new BackupRecord
            {
                CreatedAt = DateTime.UtcNow,
                CreatedByUserId = current.UserId,
                FileName = fileName,
                SizeBytes = new FileInfo(dest).Length,
                Type = BackupType.Uploaded,
                Scope = hasFiles ? BackupScope.Full : BackupScope.DbOnly,
                // ⚠️ **يدويةٌ في الاحتفاظ** — لا تُقلَّم مع اليومية؛ يحذفها المالك متى شاء (قراره).
                Category = RetentionCategory.Manual,
                Status = BackupStatus.Success,
                Note = note.Length > 1000 ? note[..1000] : note,
            };
            db.BackupRecords.Add(rec);
            audit.Add("BackupUpload", nameof(BackupRecord), null,
                $"رفع نسخة من جهاز: {originalName} ({BackupUploadService.Size(rec.SizeBytes)}) — {verdictMessage}", null);
            await db.SaveChangesAsync(ct);

            progress?.Succeed($"رُفعت النسخة وفُحصت ({BackupUploadService.Size(rec.SizeBytes)}) — " +
                              "تجدها في القائمة، واستعِدها من زرّ الاستعادة بجانبها.");
            return rec;
        }
        finally
        {
            TryDelete(checkBak);
            if (plain != partPath) TryDelete(plain);
            // 🔴 **الرفضُ يحذف الملف** — لا يبقى على القرص ما لن يُستعاد أبداً.
            if (!accepted && File.Exists(partPath)) { try { File.Delete(partPath); } catch { /* أفضل جهد */ } }
        }
    }

    // ─────────────────────────── ملفاتٌ بلا سجلّ (ADR-059) ───────────────────────────

    public async Task<List<UnrecordedBackup>> ListUnrecordedAsync(CancellationToken ct = default)
    {
        if (!Directory.Exists(paths.BackupDir)) return [];
        var recorded = (await db.BackupRecords.Select(r => r.FileName).ToListAsync(ct)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var now = DateTime.UtcNow;
        var list = new List<UnrecordedBackup>();
        foreach (var file in new DirectoryInfo(paths.BackupDir).EnumerateFiles("*", SearchOption.TopDirectoryOnly))
        {
            if (!BackupFiles.IsUnrecorded(file.Name, file.LastWriteTimeUtc, recorded, now)) continue;
            list.Add(Describe(file));
        }
        return [.. list.OrderByDescending(f => f.CreatedAtUtc ?? f.ModifiedAtUtc)];
    }

    /// <summary>ما في الأرشيف عن نفسه — وأرشيفٌ لا يُقرأ يُعرض بمشكلته لا يُخفى.</summary>
    private static UnrecordedBackup Describe(FileInfo file)
    {
        try
        {
            if (IsSealed(file.FullName))
            {
                var i = BackupCrypto.ReadHeader(file.FullName).Info;
                return new UnrecordedBackup(file.Name, file.Length, file.LastWriteTimeUtc, i.HasFiles, i.AppVersion, i.LastMigration, i.CreatedAtUtc, null);
            }
            using var zip = ZipFile.OpenRead(file.FullName);
            var hasDb = zip.GetEntry("database.bak") is not null;
            var hasFiles = zip.Entries.Any(e => e.FullName.StartsWith("files/", StringComparison.Ordinal));
            var info = BackupOriginReader.InfoFromZip(zip);
            return new UnrecordedBackup(file.Name, file.Length, file.LastWriteTimeUtc, hasFiles,
                info?.AppVersion, info?.LastMigration, info?.CreatedAtUtc,
                hasDb ? null : "لا يحوي نسخة قاعدة البيانات (database.bak) — لا يُستعاد.");
        }
        catch (Exception ex) when (ex is InvalidDataException or IOException or System.Text.Json.JsonException or SealedBackupException)
        {
            return new UnrecordedBackup(file.Name, file.Length, file.LastWriteTimeUtc, false, null, null, null,
                "أرشيفٌ تالف لا يُقرأ — لا يُستعاد.");
        }
    }

    /// <summary>
    /// الملف بلا سجلّ بعينه — وإلا خطأٌ بالعربية: اسمٌ بغير نمط النظام (400) · غير موجود (404) · مسجَّلٌ أو يُكتب الآن (409).
    /// </summary>
    private async Task<FileInfo> ResolveUnrecordedAsync(string fileName, CancellationToken ct)
    {
        // 🔐 الاسم يدخل في مسار ملف — نمط النظام وحده (لا مجلدات ولا `..`).
        if (!BackupFiles.IsBackupFileName(fileName))
            throw new ValidationException("اسم ملفٍّ غير صالح — يُقبل اسم نسخةٍ بنمط النظام وحده.");
        var file = new FileInfo(Path.Combine(paths.BackupDir, fileName));
        if (!file.Exists) throw new NotFoundException("الملف غير موجود في مجلد النسخ.");
        if (await db.BackupRecords.AnyAsync(r => r.FileName == fileName, ct))
            throw new ConflictException("هذه النسخة مسجَّلة في القائمة — تُدار من هناك.");
        if (DateTime.UtcNow - file.LastWriteTimeUtc < BackupFiles.MinAge)
            throw new ConflictException("الملف حديثٌ جداً وقد يكون نسخةً تُكتب الآن — أعِد المحاولة بعد دقائق.");
        return file;
    }

    public async Task<BackupRecord> AdoptUnrecordedAsync(string fileName, CancellationToken ct = default)
    {
        var file = await ResolveUnrecordedAsync(fileName, ct);
        var d = Describe(file);
        if (d.Problem is not null) throw new ValidationException(d.Problem);

        // 🔴 **لا تُعاد نسخةٌ أحدث من الخادم** — القاعدة نفسها التي تحرس الرفع والاستعادة (`BackupCompatibility`).
        var (_, verdict) = await EnsureCompatibleAsync(OriginOf(file.FullName), ct);

        var note = $"أُعيدت إلى القائمة — كانت على القرص بلا سجلّ · {verdict}";
        var rec = new BackupRecord
        {
            CreatedAt = d.CreatedAtUtc ?? file.LastWriteTimeUtc,
            CreatedByUserId = current.UserId,
            FileName = file.Name,
            SizeBytes = file.Length,
            Type = file.Name.StartsWith("uploaded-", StringComparison.Ordinal) ? BackupType.Uploaded : BackupType.Manual,
            Scope = d.HasFiles ? BackupScope.Full : BackupScope.DbOnly,
            // ⚠️ يدويةٌ في الاحتفاظ — لا تُقلَّم مع اليومية؛ يحذفها المالك متى شاء
            Category = RetentionCategory.Manual,
            Status = BackupStatus.Success,
            Note = note.Length > 1000 ? note[..1000] : note,
        };
        db.BackupRecords.Add(rec);
        audit.Add("BackupAdopt", nameof(BackupRecord), null, $"إعادة نسخةٍ بلا سجلّ إلى القائمة: {file.Name}", null);
        await db.SaveChangesAsync(ct);
        return rec;
    }

    public async Task DeleteUnrecordedAsync(string fileName, CancellationToken ct = default)
    {
        var file = await ResolveUnrecordedAsync(fileName, ct);
        var size = file.Length;   // ⚠️ يُقرأ قبل الحذف — `FileInfo` يتحدّث بعده فيرمي (كشفه الحارس: 500)
        try { file.Delete(); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            throw new ConflictException("تعذّر حذف الملف: " + ex.Message);
        }
        audit.Add("BackupDeleteUnrecorded", nameof(BackupRecord), null,
            $"حذف ملف نسخةٍ بلا سجلّ: {file.Name} ({BackupUploadService.Size(size)})", null);
        await db.SaveChangesAsync(ct);
    }

    // ─────────────────────────── بيان الملفات ───────────────────────────

    /// <summary>صفٌّ في بيان الملفات: المسار النسبي وحجمه.</summary>
    private sealed record ManifestEntry(string Path, long Size);

    private const string ManifestName = "manifest.json";

    /// <summary>يكتب بيان ملفات التخزين داخل أرشيف النسخة.</summary>
    private static void WriteManifest(ZipArchive zip, string storageRoot)
    {
        var entries = Directory.Exists(storageRoot)
            ? Directory.EnumerateFiles(storageRoot, "*", SearchOption.AllDirectories)
                .Select(f => new ManifestEntry(
                    System.IO.Path.GetRelativePath(storageRoot, f).Replace('\\', '/'),
                    new FileInfo(f).Length))
                .ToList()
            : [];

        var entry = zip.CreateEntry(ManifestName, CompressionLevel.Optimal);
        using var s = entry.Open();
        JsonSerializer.Serialize(s, entries);
    }

    /// <summary>
    /// يقارن بيان النسخة بملفات التخزين الفعلية ويردّ عدد المفقود.
    /// </summary>
    /// <remarks>
    /// يُستدعى بعد استعادة نسخة **لا تحوي ملفات**: القاعدة عادت وهي تشير إلى مرفقات قد لا
    /// تكون موجودة. الرقم يُبلَّغ للمالك فوراً بدل أن يكتشفه بعد أسابيع ملفاً ملفاً.
    /// </remarks>
    private int CountMissingFromManifest(string manifestPath)
    {
        try
        {
            if (!File.Exists(manifestPath)) return 0;
            using var s = File.OpenRead(manifestPath);
            var entries = JsonSerializer.Deserialize<List<ManifestEntry>>(s) ?? [];

            return entries.Count(e =>
            {
                var full = System.IO.Path.Combine(paths.StorageRoot, e.Path.Replace('/', System.IO.Path.DirectorySeparatorChar));
                return !File.Exists(full);
            });
        }
        catch
        {
            // بيانٌ تالف لا يجوز أن يُفشل استعادة ناجحة — نتجاهله ونُبلّغ بصفر.
            return 0;
        }
    }

    /// <summary>
    /// يستبدل ملفات التخزين بالكامل بمحتوى مجلد files/ من النسخة.
    /// Hint: نفرّغ مجلد التخزين أولاً حتى لا تبقى ملفات لا تعرفها القاعدة المُستعادة (تناسق تام مع النسخة).
    /// </summary>
    private void RestoreStorageFiles(string filesDir)
    {
        Directory.CreateDirectory(paths.StorageRoot);

        // تفريغ المحتوى الحالي (نُبقي المجلد الجذر نفسه).
        foreach (var f in Directory.EnumerateFiles(paths.StorageRoot, "*", SearchOption.AllDirectories))
        {
            try { File.Delete(f); } catch { /* أفضل جهد */ }
        }
        foreach (var d in Directory.EnumerateDirectories(paths.StorageRoot))
        {
            try { Directory.Delete(d, recursive: true); } catch { /* أفضل جهد */ }
        }

        if (!Directory.Exists(filesDir)) return;
        foreach (var src in Directory.EnumerateFiles(filesDir, "*", SearchOption.AllDirectories))
        {
            var rel = Path.GetRelativePath(filesDir, src);
            var dest = Path.Combine(paths.StorageRoot, rel);
            Directory.CreateDirectory(Path.GetDirectoryName(dest)!);
            File.Copy(src, dest, overwrite: true);
        }
    }

    // ─────────────────────────── القراءة والجدولة ───────────────────────────

    public async Task<List<BackupRecord>> ListAsync(CancellationToken ct = default)
        => await db.BackupRecords.OrderByDescending(r => r.CreatedAt).Take(100).ToListAsync(ct);

    public async Task<BackupSchedule> GetScheduleAsync(CancellationToken ct = default)
    {
        var s = await db.BackupSchedules.FirstOrDefaultAsync(ct);
        if (s is null)
        {
            s = new BackupSchedule { Frequency = BackupFrequency.Off, Enabled = false, Hour = 2 };
            db.BackupSchedules.Add(s);
            await db.SaveChangesAsync(ct);
        }
        return s;
    }

    public async Task<BackupSchedule> UpdateScheduleAsync(UpdateScheduleInput input, CancellationToken ct = default)
    {
        if (input.Hour is < 0 or > 23) throw new ValidationException("الساعة يجب أن تكون بين 0 و 23.");
        var s = await GetScheduleAsync(ct);
        s.Frequency = input.Frequency;
        s.Enabled = input.Enabled && input.Frequency != BackupFrequency.Off;
        s.Hour = input.Hour;
        s.NextRunAt = s.Enabled ? ComputeNext(s, DateTime.Now) : null;
        audit.Add("BackupSchedule", nameof(BackupSchedule), null, $"{s.Frequency} @ {s.Hour} (enabled={s.Enabled})", null);
        await db.SaveChangesAsync(ct);
        return s;
    }

    public bool FileExists(BackupRecord rec)
    {
        // ⚠️ الاسم يدخل في مسار ⇒ نمط النظام وحده، وإلا فالملف «مفقود» (لا نفحص مساراً خارج مجلد النسخ).
        var name = Path.GetFileName(rec.FileName);
        if (name != rec.FileName || !BackupFiles.IsBackupFileName(name)) return false;
        return File.Exists(Path.Combine(paths.BackupDir, name));
    }

    public async Task<(string path, string fileName)> GetFileAsync(int id, CancellationToken ct = default)
    {
        var rec = await db.BackupRecords.FirstOrDefaultAsync(r => r.BackupRecordId == id, ct)
                  ?? throw new NotFoundException("سجلّ النسخة غير موجود.");
        var path = Path.GetFullPath(Path.Combine(paths.BackupDir, rec.FileName));
        if (!File.Exists(path)) throw new NotFoundException("ملف النسخة غير موجود على الخادم.");
        return (path, rec.FileName);
    }

    public async Task DeleteAsync(int id, CancellationToken ct = default)
    {
        var rec = await db.BackupRecords.FirstOrDefaultAsync(r => r.BackupRecordId == id, ct)
                  ?? throw new NotFoundException("سجلّ النسخة غير موجود.");

        // Hint: حارس أساسي — لا نترك النظام بلا أي نسخة صالحة للاستعادة.
        //       (النسخ الفاشلة لا تُحسب لأنها غير قابلة للاستعادة أصلاً.)
        // 🐛 **ولا السجلّات التي اختفى ملفّها (ADR-062)**: كان العدّ يشملها، فيُسمح بحذف النسخة الوحيدة
        //    الحقيقية ما دام بجانبها سجلٌّ بلا ملف — **ويُمنع حذفُ سجلٍّ مفقود لأنه «الوحيد»**.
        //    الآن: المفقود ملفُّه يُحذف دائماً، والموجود لا يُحذف إن لم يبقَ غيرُه موجوداً.
        if (rec.Status == BackupStatus.Success && FileExists(rec))
        {
            var others = await db.BackupRecords
                .Where(r => r.Status == BackupStatus.Success && r.BackupRecordId != rec.BackupRecordId)
                .ToListAsync(ct);
            if (!others.Any(FileExists))
                throw new ConflictException("لا يمكن حذف النسخة الناجحة الوحيدة — خذ نسخة جديدة أولاً.");
        }

        try
        {
            var path = Path.Combine(paths.BackupDir, rec.FileName);
            // حارس أمان: لا نحذف إلا ملفات النسخ بنمطها المعروف داخل مجلد النسخ (`backup-…` و`uploaded-…`).
            // 🐛 كان يقبل `backup-` وحده — فحذفُ نسخةٍ «مرفوعة» يمحو سجلّها ويترك ملفها على القرص بلا سجلّ (ADR-059).
            if (File.Exists(path) && BackupFiles.IsBackupFileName(Path.GetFileName(rec.FileName)))
                File.Delete(path);
        }
        catch (Exception ex)
        {
            throw new ConflictException("تعذّر حذف ملف النسخة: " + ex.Message);
        }

        db.BackupRecords.Remove(rec);
        audit.Add("DeleteBackup", nameof(BackupRecord), id.ToString(), rec.FileName, null);
        await db.SaveChangesAsync(ct);
    }

    /// <summary>يحسب موعد التشغيل التالي حسب التكرار وساعة التشغيل.</summary>
    public static DateTime ComputeNext(BackupSchedule s, DateTime now)
    {
        var today = new DateTime(now.Year, now.Month, now.Day, s.Hour, 0, 0);
        return s.Frequency switch
        {
            BackupFrequency.Daily => now < today ? today : today.AddDays(1),
            BackupFrequency.Weekly => now < today ? today : today.AddDays(7),
            _ => today.AddYears(100),
        };
    }
}
