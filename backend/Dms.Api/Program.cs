using System.Threading.RateLimiting;
using Microsoft.AspNetCore.RateLimiting;
using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.Text;
using System.Text.Json.Serialization;
using Dms.Api.Auth;
using Dms.Api.Lan;
using Dms.Api.Middleware;
using Dms.Api.Ops;
using Dms.Api.Seeding;
using Dms.Documents.Storage;
using Dms.Infrastructure.Backup;
using Dms.Infrastructure;
using Dms.Infrastructure.Auth;
using Dms.Infrastructure.Lan;
using Dms.Infrastructure.Services;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.AspNetCore.HttpOverrides;
using System.Net;
using Microsoft.IdentityModel.Tokens;
using Microsoft.OpenApi.Models;

// وضع أدوات التشغيل: توليد أسرار الإنتاج ثم الخروج (لا يُقلع الخادم).
// Hint: يُستدعى مرة واحدة على السيرفر — Dms.Api.exe generate-secrets --out <مسار>
if (args.Length > 0 && args[0].Equals("generate-secrets", StringComparison.OrdinalIgnoreCase))
    return SecretsGenerator.Run(args);

// أمر الطوارئ: إيقاف النظام عن المستخدمين أو تشغيله بلا واجهة (ADR-050) — ثم الخروج.
if (args.Length > 0 && args[0].Equals("maintenance", StringComparison.OrdinalIgnoreCase))
    return MaintenanceCommand.Run(args);

// وأمر الطوارئ للقائمة البيضاء (ADR-071): مَن أُقفل خارج النظام يوقفها من السيرفر.
if (args.Length > 0 && args[0].Equals("network", StringComparison.OrdinalIgnoreCase))
    return NetworkCommand.Run(args);

var builder = WebApplication.CreateBuilder(args);

// تشغيل كخدمة ويندوز على السيرفر (تبدأ مع الإقلاع وتتعافى من التعطّل تلقائياً).
// Hint: عديم الأثر عند التشغيل العادي بـ dotnet run — يُفعَّل فقط حين يستضيف مدير خدمات ويندوز العملية.
//       التسجيل: sc.exe create DmsApi binPath= "<مسار>\Dms.Api.exe" start= auto
builder.Host.UseWindowsService(o => o.ServiceName = "DMS API");

// حدود حجم الطلب: المرفق الأقصى 50 ميغابايت (AttachmentService) + هامش لترويسات multipart.
// Hint: بدون هذا يقطع Kestrel الطلب عند ~28 ميغابايت بـ 413 غامض قبل وصوله للخدمة،
// فيتعذّر تحقيق حد الـ 50 ميغابايت. الهامش يجعل الرفض يأتي من الخدمة برسالة عربية واضحة.
const long MaxUploadBytes = 55 * 1024 * 1024;
builder.WebHost.ConfigureKestrel(o => o.Limits.MaxRequestBodySize = MaxUploadBytes);
builder.Services.Configure<FormOptions>(o => o.MultipartBodyLengthLimit = MaxUploadBytes);

// ----- الخدمات -----
builder.Services.AddControllers().AddJsonOptions(o =>
    o.JsonSerializerOptions.Converters.Add(new JsonStringEnumConverter()));

builder.Services.AddInfrastructure(builder.Configuration);
builder.Services.AddHttpContextAccessor();
// ⚠️ **العملية الخلفية تضع لقطةً من مستخدمها قبل حلّ أيّ خدمة** (`CurrentUserOverride`)؛
//    وفي الطلب العاديّ يبقى المستخدم من الـJWT كما كان تماماً.
builder.Services.AddScoped<ICurrentUser>(sp =>
    sp.GetRequiredService<CurrentUserOverride>().User
    ?? new HttpCurrentUser(sp.GetRequiredService<IHttpContextAccessor>()));

// تخزين الملفات: محلي للتطوير (يُستبدَل بـ Azure Blob في الإنتاج)
var storageRoot = builder.Configuration["Storage:LocalRoot"];
if (string.IsNullOrWhiteSpace(storageRoot))
    storageRoot = Path.Combine(builder.Environment.ContentRootPath, "App_Data", "storage");
builder.Services.AddSingleton<IFileStorage>(new LocalFileStorage(storageRoot));

// مسارات النظام (تخزين + نسخ احتياطي)
var backupDir = builder.Configuration["Backup:Dir"];
if (string.IsNullOrWhiteSpace(backupDir))
    backupDir = Path.Combine(builder.Environment.ContentRootPath, "App_Data", "Backups");
builder.Services.AddSingleton(new AppPaths(storageRoot, backupDir));

// ⏸️ إيقاف النظام وشريط الإعلان (ADR-050) — حالةٌ في ملفّ **بجوار مجلد التخزين** تبقى بعد
//    إعادة التشغيل ولا تمسحها الاستعادة. والمسار بقاعدةٍ واحدة مع أمر الطوارئ (`SystemControlPath`).
var systemControlFile = SystemControlPath.Resolve(builder.Configuration[SystemControlPath.ConfigKey], storageRoot);
// 🔒 إعداد تشفير النسخ (ADR-072) بجواره — للسبب نفسه: الاستعادة تستبدل القاعدة.
builder.Services.AddSingleton(new BackupKeyStore(Path.Combine(Path.GetDirectoryName(Path.GetFullPath(systemControlFile))!, "backup-encryption.json")));
builder.Services.AddSingleton<BackupDrives>();
builder.Services.AddSingleton<ISystemControl>(sp =>
    new SystemControl(systemControlFile, sp.GetRequiredService<ILogger<SystemControl>>()));

// 🏢 الدخول المباشر من شبكة المكتب (ADR-073) — متوقّفٌ ما لم يُضبط قسم `Lan`.
var lanOptions = builder.Configuration.GetSection(LanOptions.Section).Get<LanOptions>() ?? new LanOptions();
var lanHost = Uri.TryCreate(builder.Configuration["QrSigning:PublicBaseUrl"], UriKind.Absolute, out var publicUri) ? publicUri.Host : "";
lanOptions.Enabled = lanHost.Length > 0 && LanEndpoint.Configure(builder, lanOptions);
builder.Services.AddSingleton(sp =>
{
    var cert = new LanCertificate(lanOptions, lanHost, sp.GetRequiredService<ILogger<LanCertificate>>());
    if (lanOptions.Enabled) cert.Load();
    return cert;
});
builder.Services.AddHostedService<LanCertificateRenewer>();

// ----- المصادقة JWT -----
var jwt = builder.Configuration.GetSection(JwtSettings.Section).Get<JwtSettings>() ?? new JwtSettings();

// فشل سريع: في الإنتاج يجب أن تكون الأسرار مُهيّأة صحيحةً (بيئة/Key Vault) قبل التشغيل.
if (!builder.Environment.IsDevelopment())
{
    var missing = new List<string>();
    if (string.IsNullOrWhiteSpace(jwt.SigningKey) || Encoding.UTF8.GetByteCount(jwt.SigningKey) < 32)
        missing.Add("Jwt:SigningKey (≥ 32 بايت لـ HMAC-SHA256)");
    if (string.IsNullOrWhiteSpace(builder.Configuration["QrSigning:PrivateKeyBase64"]))
        missing.Add("QrSigning:PrivateKeyBase64");
    if (string.IsNullOrWhiteSpace(builder.Configuration["QrSigning:PublicKeyBase64"]))
        missing.Add("QrSigning:PublicKeyBase64");
    if (string.IsNullOrWhiteSpace(builder.Configuration.GetConnectionString("Default")))
        missing.Add("ConnectionStrings:Default");
    if (missing.Count > 0)
        throw new InvalidOperationException(
            "أسرار الإنتاج ناقصة أو غير صالحة: " + string.Join("، ", missing) +
            ". هيّئها عبر متغيّرات البيئة أو Azure Key Vault قبل التشغيل.");
}

JwtSecurityTokenHandler.DefaultMapInboundClaims = false;
builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
    .AddJwtBearer(o =>
    {
        o.TokenValidationParameters = new TokenValidationParameters
        {
            ValidateIssuer = true,
            ValidIssuer = jwt.Issuer,
            ValidateAudience = true,
            ValidAudience = jwt.Audience,
            ValidateIssuerSigningKey = true,
            IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwt.SigningKey)),
            ValidateLifetime = true,
            ClockSkew = TimeSpan.FromSeconds(30),
            RoleClaimType = ClaimTypes.Role,
            NameClaimType = ClaimTypes.Name,
        };
    });
builder.Services.AddAuthorization();

// 🔴 **خلف نفق Cloudflare كلُّ الزوّار يصلون من 127.0.0.1** — فبلا هذا يرى التطبيق عنوان
//    `cloudflared` لا عنوان المتحقِّق: **حدُّ الطلبات «لكل IP» يصير حدّاً عامّاً واحداً**
//    (متحقّقٌ واحد يحجب العالم)، و**سجلّ التدقيق يدوّن عنواناً بلا معنى** في كل سطر فحصٍ وتنزيل.
// ⚠️ **ولا يُوثَق إلا بالعنوان المحليّ**: `cloudflared` يعمل على الجهاز نفسه، فحصرُ الثقة
//    باللوبباك يمنع أيّ طرفٍ آخر من انتحال عنوانٍ بترويسة `X-Forwarded-For` ملفَّقة.
//    (`KnownIPNetworks/KnownProxies` تُفرَّغ أولاً لأن الافتراضيّ يثق باللوبباك ضمناً وقد يتوسّع.)
builder.Services.Configure<ForwardedHeadersOptions>(o =>
{
    o.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    o.KnownIPNetworks.Clear();
    o.KnownProxies.Clear();
    o.KnownProxies.Add(IPAddress.Loopback);
    o.KnownProxies.Add(IPAddress.IPv6Loopback);
});

// 🔴 **حدُّ الطلبات على النقاط العامّة وحدها** (ADR-043): صفحةُ التحقق وتنزيلُ الـPDF
//    مفتوحتان للعالم **وتضربان قاعدة البيانات في كل طلب**. وبلا حدٍّ يكفي سكربتٌ واحد
//    ليُثقل السيرفر الداخلي — وهو جهازٌ صغير يخدم ثمانية مستخدمين.
// ⚠️ **والحدُّ لكل عنوانٍ لا لكل التطبيق** — فمتحقّقٌ بطيء لا يحجب غيره.
// ⚠️ **والتنزيل أضيق من العرض**: صفحةٌ خفيفة ≠ ملفٌّ من القرص.
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;

    o.AddPolicy(RateLimitPolicies.PublicVerify, http =>
        RateLimitPartition.GetFixedWindowLimiter(
            partitionKey: http.Connection.RemoteIpAddress?.ToString() ?? "unknown",
            factory: _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = 30,
                Window = TimeSpan.FromMinutes(1),
                QueueLimit = 0,
            }));

    o.AddPolicy(RateLimitPolicies.PublicDownload, http =>
        RateLimitPartition.GetFixedWindowLimiter(
            partitionKey: http.Connection.RemoteIpAddress?.ToString() ?? "unknown",
            factory: _ => new FixedWindowRateLimiterOptions
            {
                PermitLimit = 10,
                Window = TimeSpan.FromMinutes(1),
                QueueLimit = 0,
            }));
});

builder.Services.AddCors(o => o.AddPolicy("all", p =>
{
    if (builder.Environment.IsDevelopment())
    {
        p.AllowAnyOrigin().AllowAnyHeader().AllowAnyMethod();
    }
    else
    {
        // الإنتاج: يُسمح فقط بالأصول المُهيّأة صراحةً في `AllowedOrigins` (مفصولة بـ ;).
        // بلا تهيئة ⇒ لا أصل مسموح (fail-closed) — لا نعود لـ AllowAnyOrigin.
        var allowedOrigins = builder.Configuration["AllowedOrigins"]?.Split(';', StringSplitOptions.RemoveEmptyEntries) ?? [];
        p.WithOrigins(allowedOrigins).AllowAnyHeader().AllowAnyMethod();
    }
}));

// ----- Swagger مع دعم Bearer -----
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(c =>
{
    c.SwaggerDoc("v1", new OpenApiInfo { Title = "DMS API", Version = "v1" });
    var scheme = new OpenApiSecurityScheme
    {
        Name = "Authorization",
        Type = SecuritySchemeType.Http,
        Scheme = "bearer",
        BearerFormat = "JWT",
        In = ParameterLocation.Header,
        Reference = new OpenApiReference { Type = ReferenceType.SecurityScheme, Id = "Bearer" }
    };
    c.AddSecurityDefinition("Bearer", scheme);
    c.AddSecurityRequirement(new OpenApiSecurityRequirement { [scheme] = Array.Empty<string>() });
});

var app = builder.Build();

// ----- الـ Pipeline -----
// ⚠️ **أوّل الأنابيب لا وسطه**: كل ما بعده (حدُّ الطلبات · التدقيق · إعادة توجيه HTTPS)
//    يقرأ العنوان والمخطَّط، فقراءتُهما بعد أن استُهلكا لا تُصلح شيئاً.
app.UseForwardedHeaders();
// 🔐 ترويسات الأمان على كل ردّ (ADR-065): المتصفّح لا يخمّن نوع الملف، ولا يُضمَّن الردّ في موقعٍ آخر،
//    ولا يتسرّب رابط صفحة التحقق `/v/…` (وهو مفتاحٌ بنفسه) إلى موقعٍ يُنقر منها.
app.Use((ctx, next) =>
{
    ctx.Response.Headers.XContentTypeOptions = "nosniff";
    ctx.Response.Headers.XFrameOptions = "SAMEORIGIN";
    ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
    return next(ctx);
});
if (lanOptions.Enabled) LanEndpoint.UseWebFiles(app, lanOptions);
app.UseMiddleware<ExceptionMiddleware>();
// يجب أن يسبق المصادقة: يرفض الطلبات بـ 503 أثناء الصيانة (الاستعادة) قبل لمس قاعدة البيانات.
app.UseMiddleware<MaintenanceMiddleware>();
if (app.Environment.IsDevelopment())
{
    app.UseSwagger();
    app.UseSwaggerUI();
}
else if (!lanOptions.Enabled)
{
    // ⚠️ مع منفذ HTTPS الداخليّ كان هذا سيحوّل فحص السيرفر لنفسه (http://localhost:5080) إلى شهادةٍ لا تخصّ localhost.
    app.UseHttpsRedirection();
}
app.UseCors("all");
app.UseRateLimiter();
app.UseAuthentication();
// 🔐 القائمة البيضاء (ADR-071) — تعمل للجميع حتى السوبر أدمن، والسيرفر نفسه مسموحٌ دائماً.
app.UseMiddleware<NetworkAccessMiddleware>();
// ⏸️ **بعد المصادقة** ليعرف مَن الطالب — السوبر أدمن وحده يمرّ أثناء الإيقاف (ADR-050).
//    و**بعد CORS** ليقرأ المتصفّح ردَّ 503 برسالته لا خطأ شبكةٍ غامضاً.
app.UseMiddleware<LockdownMiddleware>();
// 🔐 كلمةٌ مؤقتة لم تُغيَّر ⇒ لا شيء غير تغييرها — يفرضه الخادم لا الواجهة وحدها (G19).
app.UseMiddleware<PasswordChangeMiddleware>();
app.UseAuthorization();
app.MapControllers();

// ----- تهيئة قاعدة البيانات + Seed -----
await DbSeeder.MigrateAndSeedAsync(app.Services, app.Configuration,
    app.Services.GetRequiredService<ILogger<Program>>());

app.Run();
return 0; // لازم لأن وضع أدوات التشغيل أعلاه يُرجع رمز خروج

public partial class Program; // لإتاحة اختبارات التكامل لاحقاً
