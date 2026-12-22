<#
.SYNOPSIS
    01-dev-build-and-pack.ps1 - يُشغَّل على [ 💻 جهاز التطوير ] حصراً.
.DESCRIPTION
    يقوم ببناء الباك-إند (Dms.Api) والواجهة (Flutter Web) مع ربط الدومين المخبوز داخل JS،
    والتحقق الصارم من الحراس الثلاثة، ثم ضغط الحزمتين والتحقق من حجمهما.
#>

param(
    [string]$Domain = "dms.denland.net",
    [string]$OutputDir = "D:\DMS-نشر",
    [string]$TempPublish = "C:\temp\dms-publish"
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Host.UI.RawUI.WindowTitle = "DMS Toolkit - 01 بناء وحزم جهاز التطوير"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  💻 [جهاز التطوير] بدء بناء وحزم نظام DMS" -ForegroundColor Cyan
Write-Host "  الدومين المخبوز: https://$Domain" -ForegroundColor Yellow
Write-Host "  مجلد الإخراج: $OutputDir" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Cyan

# المستودع الذي فيه هذا السكربت — لا مسارٌ مكتوب: فيُبنى ما تنظر إليه.
$Repo = (Resolve-Path "$PSScriptRoot\..\..").Path

# التحقق من أننا في جهاز التطوير
if (-not (Test-Path "$Repo\backend") -or -not (Test-Path "$Repo\app")) {
    Write-Host "🔴 خطأ فادح: مسارات كود المصدر $Repo\backend أو $Repo\app غير موجودة!" -ForegroundColor Red
    Write-Host "تأكد من تشغيل هذا السكربت على جهاز التطوير وليس حاسبة التجربة." -ForegroundColor Red
    exit 1
}

# 1. بناء الباك-إند
Write-Host "`n[1/5] بناء الباك-إند (.NET Core API)..." -ForegroundColor Green
Set-Location "$Repo\backend"
# بقايا بناءٍ سابق كانت تدخل الحزمة الجديدة (ملفاتٌ حُذفت من المشروع منذ ذلك).
if (Test-Path "$TempPublish\Dms.Api.dll") { Remove-Item -LiteralPath $TempPublish -Recurse -Force }
dotnet publish Dms.Api -c Release -r win-x64 --self-contained false -o "$TempPublish"
if ($LASTEXITCODE -ne 0) {
    Write-Host "🔴 فشل بناء الباك-إند! توقف العمل." -ForegroundColor Red
    exit 1
}
Write-Host "✔ تم بناء الباك-إند بنجاح إلى: $TempPublish" -ForegroundColor Green

# 2. بناء الواجهة مع الدومين المخبوز
Write-Host "`n[2/5] بناء واجهة الويب (Flutter Web) مع الدومين المخبوز..." -ForegroundColor Green
Set-Location "$Repo\app"
$apiBase = "https://$Domain/api"
# 🏷️ **الإصدار من ملف VERSION وحده** (ADR-054) — الخادم يقرأ الملف نفسه عند البناء، فيتطابقان.
#    و**`APP_BUILD` جديدٌ في كل بناء** (ADR-050) — به تعيد صفحاتُ الموظفين المفتوحة تحميلَ نفسها
#    بعد التحديث. (كان هذا السكربت يبني بلاه فلا تُحدَّث الصفحات المفتوحة.)
$version = (Get-Content "$Repo\VERSION" -Raw).Trim()
$commit  = (git -C $Repo rev-parse --short HEAD).Trim()
$build   = Get-Date -Format 'yyyyMMddHHmm'
Write-Host "  الإصدار $version · commit $commit · بناء $build" -ForegroundColor Yellow
# 🔴 --no-web-resources-cdn: بلاه يُحمَّل محرّك الرسم من خوادم Google ⟵ بلا إنترنت لا تفتح الواجهة ولو كان السيرفر بجوارك (ADR-073).
flutter build web --release --no-web-resources-cdn "--dart-define=API_BASE_URL=$apiBase" `
    "--dart-define=APP_VERSION=$version" "--dart-define=APP_COMMIT=$commit" `
    "--dart-define=APP_BUILD=$build" "--build-name=$version" "--build-number=$build"
if ($LASTEXITCODE -ne 0) {
    Write-Host "🔴 فشل بناء واجهة فلاتر! توقف العمل." -ForegroundColor Red
    exit 1
}
Write-Host "✔ تم بناء الواجهة بنجاح." -ForegroundColor Green
& "$PSScriptRoot\14-stamp-web-build.ps1" -WebDir "$Repo\app\build\web" -Build $build

# أداة فكّ النسخ المشفّرة (ADR-072) داخل الحزمة — ينسخها النظام بجوار كل نسخة فلاش
& "$PSScriptRoot\13-build-decrypt-tool.ps1" -OutputDir "$TempPublish\tools"

# 3. فحص الحراس الصارمة
Write-Host "`n[3/5] فحص الحراس الصارمة لمنع التسريب والخلل المعماري..." -ForegroundColor Yellow

# حارس 1: التحقق من وجود الدومين داخل main.dart.js
$jsPath = "$Repo\app\build\web\main.dart.js"
$pattern = [regex]::Escape($Domain)
$hasDomain = Select-String -Path $jsPath -Pattern $pattern -Quiet
if (-not $hasDomain) {
    Write-Host "🔴 الحارس 1 فشل: الدومين ($Domain) غير مخبوز داخل main.dart.js!" -ForegroundColor Red
    Write-Host "لا تنشر هذه النسخة، لأن تصحيح العنوان على السيرفر لاحقاً لا يجدي نفعاً." -ForegroundColor Red
    exit 1
} else {
    Write-Host "  ✔ الحارس 1 سليم: الدومين مخبوز بنجاح داخل الكود المترجم." -ForegroundColor Green
}

# حارس 2: التحقق من وجود سكربت التحديث
$hasUpdateScript = Test-Path "$TempPublish\ops\update-dms.ps1"
if (-not $hasUpdateScript) {
    Write-Host "🔴 الحارس 2 فشل: سكربت التحديث update-dms.ps1 مفقود من الحزمة!" -ForegroundColor Red
    exit 1
} else {
    Write-Host "  ✔ الحارس 2 سليم: سكربت التحديث موجود داخل الحزمة." -ForegroundColor Green
}

# حارس 3: التحقق من عدم تسريب إعدادات التطوير
$hasDevSettings = Test-Path "$TempPublish\appsettings.Development.json"
if ($hasDevSettings) {
    Write-Host "🔴 الحارس 3 فشل خطير: ملف appsettings.Development.json تسرب إلى حزمة النشر!" -ForegroundColor Red
    Write-Host "وجود هذا الملف يسرّب مفاتيح JWT ويفتح الـ Swagger ونقطة تصفير القاعدة في الإنتاج!" -ForegroundColor Red
    exit 1
} else {
    Write-Host "  ✔ الحارس 3 سليم (False): لم يتسرب ملف التطوير." -ForegroundColor Green
}

# حارس 6: رقم البناء في عنوان الواجهة — بلاه تبقى النسخة القديمة عند الموظفين ساعات (ADR-073)
if (-not (Select-String -Path "$Repo\app\build\web\flutter_bootstrap.js" -SimpleMatch "main.dart.js?v=$build" -Quiet) -or
    -not (Select-String -Path "$Repo\app\build\web\index.html" -SimpleMatch "flutter_bootstrap.js?v=$build" -Quiet)) {
    Write-Host "🔴 الحارس 6 فشل: عنوان الواجهة بلا رقم البناء!" -ForegroundColor Red
    exit 1
} else { Write-Host "  ✔ الحارس 6 سليم: رقم البناء في عنوان الواجهة." -ForegroundColor Green }

# حارس 7: الواجهة تفتح بلا إنترنت
if (-not (Select-String -Path "$Repo\app\build\web\flutter_bootstrap.js" -Pattern '"useLocalCanvasKit":\s*true' -Quiet)) {
    Write-Host "🔴 الحارس 7 فشل: محرّك الرسم من الإنترنت لا من السيرفر!" -ForegroundColor Red
    exit 1
} else { Write-Host "  ✔ الحارس 7 سليم: الواجهة لا تحتاج الإنترنت لتفتح." -ForegroundColor Green }

# حارس 5: لا بيانات تشغيلٍ من حاسبة التطوير (حالة النظام · إعداد التشفير)
if (Test-Path "$TempPublish\App_Data") { Remove-Item -LiteralPath "$TempPublish\App_Data" -Recurse -Force }
Write-Host "  ✔ الحارس 5 سليم: لا بيانات تطويرٍ في الحزمة." -ForegroundColor Green

# حارس 4: أداة فكّ النسخ (ADR-072) — بلاها تخرج نسخة الفلاش بلا ما يفتحها
if (-not (Test-Path "$TempPublish\tools\DMS-Decrypt.exe")) {
    Write-Host "🔴 الحارس 4 فشل: أداة DMS-Decrypt.exe ليست في الحزمة!" -ForegroundColor Red
    exit 1
} else { Write-Host "  ✔ الحارس 4 سليم: أداة فكّ النسخ داخل الحزمة." -ForegroundColor Green }

# 4. ضغط الحزم
Write-Host "`n[4/5] ضغط الحزم إلى مجلد النشر..." -ForegroundColor Green
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$apiZip = "$OutputDir\dms-api.zip"
$appZip = "$OutputDir\dms-app.zip"

# أرشفة الحزم السابقة إن وجدت لمنع ضياع الإصدار السابق
if ((Test-Path $apiZip) -or (Test-Path $appZip)) {
    $oldStamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $oldArchiveDir = "$OutputDir\Old\backup-$oldStamp"
    New-Item -ItemType Directory -Force -Path $oldArchiveDir | Out-Null
    if (Test-Path $apiZip) { Move-Item $apiZip "$oldArchiveDir\dms-api.zip" -Force }
    if (Test-Path $appZip) { Move-Item $appZip "$oldArchiveDir\dms-app.zip" -Force }
    Write-Host "  - تم أرشفة الحزم السابقة تلقائياً في: $oldArchiveDir" -ForegroundColor Gray
}

Write-Host "  - ضغط الباك إند إلى $apiZip..."
Compress-Archive -Path "$TempPublish\*" -DestinationPath $apiZip -Force

Write-Host "  - ضغط الواجهة إلى $appZip..."
Compress-Archive -Path "$Repo\app\build\web\*" -DestinationPath $appZip -Force

# نسخ سكربتات التجربة والتحديث المساعدة إلى مجلد النشر
foreach ($n in '_dms-common', '03-trial-preflight', '09-trial-update-release', '10-trial-cloudflared-update', '11-trial-secure-folders', '12-check-cloudflare-access') {
    Copy-Item "$PSScriptRoot\$n.ps1" "$OutputDir\" -Force
}

# 5. التحقق من أحجام الملفات
Write-Host "`n[5/5] فحص أحجام الحزم الناتجة..." -ForegroundColor Green
$apiItem = Get-Item $apiZip
$appItem = Get-Item $appZip

$apiMb = [math]::Round($apiItem.Length / 1MB, 1)
$appMb = [math]::Round($appItem.Length / 1MB, 1)

Write-Host "  - حجم dms-api.zip: $apiMb ميغابايت" -ForegroundColor Cyan
Write-Host "  - حجم dms-app.zip: $appMb ميغابايت" -ForegroundColor Cyan

if ($apiMb -lt 5.0 -or $appMb -lt 5.0) {
    Write-Host "🔴 خطأ في الحجم: أحد الملفات أقل من 5 ميغابايت! المجلد المصدر قد يكون فارغاً أو حدث انقطاع." -ForegroundColor Red
    exit 1
}

Write-Host "`n==========================================================" -ForegroundColor Green
Write-Host "  ✅ تم البناء والحزم بنجاح تام!" -ForegroundColor Green
Write-Host "  انقل الآن محتويات $OutputDir (الحزمتين والسكربتات، عدا مجلد Old) إلى الفلاشة." -ForegroundColor Green
Write-Host "==========================================================" -ForegroundColor Green
