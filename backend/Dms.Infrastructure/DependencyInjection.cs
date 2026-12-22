using Dms.Infrastructure.Archive;
using Dms.Infrastructure.Attachments;
using Dms.Infrastructure.Auth;
using Dms.Infrastructure.Backup;
using Dms.Infrastructure.Documents;
using Dms.Infrastructure.Hr;
using Dms.Infrastructure.CaseFiles;
using Dms.Infrastructure.Companies;
using Dms.Infrastructure.Incoming;
using Dms.Infrastructure.Jobs;
using Dms.Infrastructure.Notifications;
using Dms.Infrastructure.Outgoing;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Reports;
using Dms.Infrastructure.Services;
using Dms.Infrastructure.Tasks;
using Dms.Infrastructure.Users;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace Dms.Infrastructure;

public static class DependencyInjection
{
    public static IServiceCollection AddInfrastructure(this IServiceCollection services, IConfiguration config)
    {
        services.AddDbContext<AppDbContext>(o =>
            o.UseSqlServer(config.GetConnectionString("Default"),
                    sql => sql.EnableRetryOnFailure())
                // العلاقة User↔UserCompany تُقرأ دائماً عبر User المفلتَر؛ التحذير غير مؤثّر.
                .ConfigureWarnings(w =>
                    w.Ignore(CoreEventId.PossibleIncorrectRequiredNavigationWithQueryFilterInteractionWarning)));

        services.Configure<JwtSettings>(config.GetSection(JwtSettings.Section));
        services.Configure<QrSigningOptions>(config.GetSection(QrSigningOptions.Section));

        services.AddScoped<IPasswordHasher, BCryptPasswordHasher>();
        services.AddScoped<IJwtTokenService, JwtTokenService>();
        services.AddScoped<IAuditService, AuditService>();
        services.AddScoped<IPublicBookVerifier, PublicBookVerifier>();   // صفحة الهاتف العامّة وشاشة التحقق داخل النظام (ADR-061)
        services.AddScoped<INumberingService, NumberingService>();
        services.AddScoped<IAuthService, AuthService>();
        // 🔐 singleton: عدّادُ المحاولات يعيش بين الطلبات (ADR-065).
        services.AddSingleton(_ => new LoginGuard(
            int.TryParse(config["Security:LoginFailuresPerAddress"], out var n) && n > 0 ? n : LoginGuard.DefaultMaxFailures));
        services.AddScoped<IUserService, UserService>();
        services.AddScoped<IDelegationService, DelegationService>();
        services.AddScoped<IOutgoingService, OutgoingService>();
        services.AddScoped<IIncomingService, IncomingService>();
        services.AddScoped<ICaseFileService, CaseFileService>();
        services.AddScoped<IArchiveService, ArchiveService>();
        services.AddScoped<RecycleBin.IRecycleBinService, RecycleBin.RecycleBinService>();   // ADR-068
        services.AddScoped<IAttachmentService, AttachmentService>();
        services.AddScoped<IReportService, ReportService>();
        services.AddScoped<INumberingReportService, NumberingReportService>();
        services.AddScoped<IEmployeeService, EmployeeService>();
        services.AddScoped<IPayrollService, PayrollService>();
        services.AddScoped<ILeaveService, LeaveService>();
        services.AddScoped<IProfileService, ProfileService>();
        services.AddScoped<ITaskService, TaskService>();
        services.AddScoped<INotificationService, NotificationService>();
        services.AddScoped<ITaskJobRunner, TaskJobRunner>();

        // ⚠️ **خدمةٌ واحدة لا اثنتان** (ADR-039): التصعيد والتذكير والتوليد على الجدول نفسه
        //    بالإيقاع نفسه — وثانيةٌ تعني حلقتين وحارسَي صيانة و**نقطتَي فشل** بلا مقابل.
        services.AddHostedService<TaskBackgroundService>();
        // حالة الصيانة singleton — تُشارَك بين خدمة الاستعادة والـ middleware والمجدول.
        services.AddSingleton<IMaintenanceState, MaintenanceState>();
        // ⏸️ إيقاف النظام وشريط الإعلان (ADR-050) — `ISystemControl` نفسه يُسجَّل في `Program.cs`
        //    لأن مسار ملفّه يُشتقّ من إعداد التخزين؛ والمراقب هنا يلتقط أمر الطوارئ على السيرفر.
        services.AddHostedService<SystemControlWatcher>();
        services.AddSingleton<NetworkWatch>();   // ADR-071
        services.AddSingleton<OfficeAddressProbe>();   // عنوان المكتب المتغيّر (ADR-073)
        services.AddSingleton<OfficeAddressWatcher>();
        services.AddHostedService(sp => sp.GetRequiredService<OfficeAddressWatcher>());
        // 🛡️ منع إنشاء الكتاب نفسه مرّتين بعد انقطاع (ADR-051).
        services.AddScoped<IIdempotencyService, IdempotencyService>();
        services.AddScoped<IBackupService, BackupService>();
        services.AddScoped<IBackupUploadService, BackupUploadService>();

        // ⚙️ العمليات الطويلة خارج الطلب (حدّ Cloudflare ~100 ثانية) — singleton لأن سجلّها
        //    وقفلها الحصريّ يجب أن يعيشا بين الطلبات. والحاملُ scoped: لكلّ نطاقٍ مستخدمُه.
        services.AddSingleton<IBackgroundJobs, BackgroundJobs>();
        services.AddScoped<ICompanyDeletionService, CompanyDeletionService>();
        services.AddScoped<CurrentUserOverride>();
        services.AddHostedService<BackupScheduler>();
        // singleton: صور القوالب ثابتة، والتخزين المؤقت لا يُفيد إن ضاع مع كل طلب.
        services.AddSingleton<TemplateAssetCache>();
        services.AddScoped<BookRenderer>();

        return services;
    }
}
