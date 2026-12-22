<#
.SYNOPSIS
    09-trial-update-release.ps1 - يُشغَّل على [ 🧪 حاسبة التجربة ] لتحديث نسخة مرفوعة (مثلاً من 0.16.1 إلى 0.17.0).
.DESCRIPTION
    يقوم بتحديث نظام DMS المرفوع على الدومين موضعياً (In-Place Update) بأمان تام:
    1. يكتشف محرك الفلاشة ويتحقق من سلامة حزمتي dms-api.zip و dms-app.zip.
    2. يتحقق من وجود التثبيت القائم وملف الأسرار appsettings.Production.json.
    3. يأخذ نسخة احتياطية فورية للكود الحالي (C:\DMS\releases) ولقاعدة البيانات (SQL Backup) للرجوع الفوري عند الحاجة.
    4. يوقف خدمة DmsApi مؤقتاً لتحرير ملفات الـ DLL.
    5. يحدث واجهة الويب (مع تنظيف الملفات القديمة) ويحدث الـ API مع الحفاظ التام على appsettings.Production.json و C:\DMS\data.
    6. يعيد تشغيل DmsApi و IIS ويتحقق من الإصدار الجديد محلياً وعبر الدومين العام.
#>

param(
    [string]$SourceDrive = "D:\",
    [string]$Domain      = "dms.denland.net",
    [string]$DbName      = ""          # فارغ = تُقرأ من appsettings.Production.json (الأصحّ)
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Host.UI.RawUI.WindowTitle = "DMS Toolkit - 09 تحديث نسخة مرفوعة على الحاسبة التجريبية"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  🚀 [حاسبة التجربة] تحديث نسخة نظام DMS المرفوعة على الدومين" -ForegroundColor Cyan
Write-Host "  الدومين المستهدف: https://$Domain" -ForegroundColor Yellow
Write-Host "==========================================================" -ForegroundColor Cyan

# التحقق من صلاحيات المسؤول (Administrator)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "🔴 خطأ: يجب تشغيل هذا السكربت بصلاحيات المسؤول (Run as Administrator)!" -ForegroundColor Red
    exit 1
}

# 1. البحث عن حزم التحديث على الفلاشة والتحقق من حجمها
Write-Host "`n[1/7] البحث عن حزم التحديث (dms-api.zip و dms-app.zip)..." -ForegroundColor Green
$apiZip = Join-Path $SourceDrive "dms-api.zip"
$appZip = Join-Path $SourceDrive "dms-app.zip"

if (-not (Test-Path $apiZip) -or -not (Test-Path $appZip)) {
    Write-Host "  لم يتم العثور على الحزم في $SourceDrive، جاري البحث في المحركات المتصلة..." -ForegroundColor Yellow
    $drives = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -ne 'C:\' }
    foreach ($d in $drives) {
        $candidateApi = Join-Path $d.Root "dms-api.zip"
        $candidateApp = Join-Path $d.Root "dms-app.zip"
        if ((Test-Path $candidateApi) -and (Test-Path $candidateApp)) {
            $SourceDrive = $d.Root
            $apiZip = $candidateApi
            $appZip = $candidateApp
            Write-Host "  ✔ تم العثور على الحزم في المحرك: $SourceDrive" -ForegroundColor Green
            break
        }
    }
}

if (-not (Test-Path $apiZip) -or -not (Test-Path $appZip)) {
    Write-Host "🔴 خطأ: تعذر العثور على dms-api.zip أو dms-app.zip!" -ForegroundColor Red
    Write-Host "تأكد من إدخال الفلاشة أو حدد المسار عبر: .\09-trial-update-release.ps1 -SourceDrive E:\" -ForegroundColor Red
    exit 1
}

$apiMb = [math]::Round((Get-Item $apiZip).Length / 1MB, 1)
$appMb = [math]::Round((Get-Item $appZip).Length / 1MB, 1)
Write-Host "  - حجم dms-api.zip: $apiMb ميغابايت   ·   حجم dms-app.zip: $appMb ميغابايت" -ForegroundColor Cyan

if ($apiMb -lt 5.0 -or $appMb -lt 5.0) {
    Write-Host "🔴 خطأ: أحد ملفات الحزم أقل من 5 ميغابايت! تأكد من اكتمال نسخ الملفات إلى الفلاشة." -ForegroundColor Red
    exit 1
}

# 2. التحقق من وجود التثبيت القائم وملف أسرار الإنتاج
Write-Host "`n[2/7] فحص التثبيت القائم وملف الأسرار appsettings.Production.json..." -ForegroundColor Green
$prodConfigPath = "C:\DMS\api\appsettings.Production.json"
if (-not (Test-Path $prodConfigPath)) {
    Write-Host "🔴 توقف آمن: الملف C:\DMS\api\appsettings.Production.json غير موجود!" -ForegroundColor Red
    Write-Host "هذه الحاسبة لا تحتوي على تثبيت مسبق، أو تم تصفيرها. للتثبيت من الصفر استخدم المراحل 02 إلى 08." -ForegroundColor Yellow
    exit 1
}

# 🔐 الخادم لا يكشف إصداره للطلب المجهول (ADR-054) ⟵ `/system/status` يعيد version فارغاً دائماً هنا.
#    فالإصدار يُقرأ من الملف نفسه: InformationalVersion = «0.18.1+<commit>» يُخبَز عند البناء من ملف VERSION.
function Get-DmsVersion([string]$dll) {
    if (-not (Test-Path $dll)) { return "غير معروف" }
    $v = (Get-Item $dll).VersionInfo.ProductVersion
    if ([string]::IsNullOrWhiteSpace($v)) { return "غير معروف" }
    $parts = $v.Split('+')
    if ($parts.Count -gt 1) { return "$($parts[0]) (commit $($parts[1].Substring(0, [Math]::Min(7, $parts[1].Length))))" }
    return $v
}

# 🔴 إطار ‎.NET الذي تحتاجه النسخة الجديدة — **قبل لمس أيّ شيء** (ADR-066): بلا الإطار لا تقلع الخدمة بعد استبدال الملفات.
#    الرقم يُقرأ من الحزمة نفسها (runtimeconfig) لا من هذا السكربت — فيصحّ مع أيّ ترقيةٍ قادمة.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipRead = [IO.Compression.ZipFile]::OpenRead($apiZip)
try {
    $rcEntry = $zipRead.Entries | Where-Object { $_.FullName -match '(^|[\\/])Dms\.Api\.runtimeconfig\.json$' } | Select-Object -First 1
    if (-not $rcEntry) { Write-Host "🔴 الحزمة بلا Dms.Api.runtimeconfig.json — ليست حزمة نشرٍ سليمة. لم يتغيّر شيء." -ForegroundColor Red; exit 1 }
    $rcReader = New-Object IO.StreamReader($rcEntry.Open())
    $rc = ($rcReader.ReadToEnd() | ConvertFrom-Json).runtimeOptions
    $rcReader.Dispose()
} finally { $zipRead.Dispose() }
$needFw = @(@($rc.frameworks) + @($rc.framework) | Where-Object { $_ })
$needVer = [version]($needFw | Where-Object { $_.name -eq 'Microsoft.AspNetCore.App' } | Select-Object -First 1).version
function Test-AspNetRuntime {
    # الإطاران معاً (‎.NET وASP.NET Core): مثبّتُ «ASP.NET Core Runtime» وحده لا يحمل ‎.NET Runtime.
    # وx64 وحده: Dms.Api.exe مبنيٌّ x64، وتثبيتُ 32-بت لا ينفعه.
    foreach ($fw in 'Microsoft.NETCore.App', 'Microsoft.AspNetCore.App') {
        $have = @(Get-ChildItem "C:\Program Files\dotnet\shared\$fw" -Directory -ErrorAction SilentlyContinue |
            Where-Object { $v = $null; [version]::TryParse($_.Name, [ref]$v) -and $v.Major -eq $needVer.Major -and $v -ge $needVer })
        if (-not $have.Count) { return $false }
    }
    return $true
}
if (-not (Test-AspNetRuntime)) {
    Write-Host "  ⚠️ النسخة الجديدة تحتاج ‎.NET $($needVer.Major) (x64) وهو غير مثبَّت كاملاً على هذا الجهاز." -ForegroundColor Yellow
    $rtExe = Get-ChildItem -Path $SourceDrive, $PSScriptRoot -Filter "dotnet-hosting-$($needVer.Major).*-win.exe" -File -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($rtExe) {
        $sig = Get-AuthenticodeSignature $rtExe.FullName
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            Write-Host "🔴 $($rtExe.Name) ليس موقّعاً من Microsoft — لن يُشغَّل. لم يتغيّر شيء." -ForegroundColor Red; exit 1
        }
        Write-Host "  - تثبيت $($rtExe.Name) (موقّع من Microsoft)..." -ForegroundColor Gray
        $rtProc = Start-Process $rtExe.FullName -ArgumentList '/install', '/quiet', '/norestart' -PassThru -Wait
        Write-Host "  - انتهى المثبّت برمز $($rtProc.ExitCode) (‎0 أو 3010 = نجح)." -ForegroundColor Gray
    }
    if (-not (Test-AspNetRuntime)) {
        Write-Host "🔴 توقف آمن — لم يتغيّر شيء والنظام الحالي يعمل كما هو." -ForegroundColor Red
        Write-Host "   1) نزّل «ASP.NET Core Runtime $($needVer.Major)» ← Windows ← **Hosting Bundle** (الاسم يبدأ بـ dotnet-hosting):" -ForegroundColor Yellow
        Write-Host "      https://dotnet.microsoft.com/download/dotnet/$($needVer.Major).0" -ForegroundColor Cyan
        Write-Host "   2) ثبّته، أو ضعه بجوار dms-api.zip، ثم أعد تشغيل هذه المرحلة. (لا «x64 Installer» وحده: بلا ‎.NET Runtime.)" -ForegroundColor Yellow
        exit 1
    }
}
Write-Host "  ✔ إطار ASP.NET Core $($needVer.Major) موجود (المطلوب $needVer فأحدث)." -ForegroundColor Green

# قراءة الإصدار الحالي قبل التحديث من الملف المثبَّت
$oldVersion = Get-DmsVersion "C:\DMS\api\Dms.Api.dll"
Write-Host "  ✔ التثبيت القائم سليم (الإصدار الحالي قبل التحديث: $oldVersion)." -ForegroundColor Green

# حفظ نسخة من ملف الأسرار في الذاكرة كحزام أمان إضافي
$prodConfigBytes = [System.IO.File]::ReadAllBytes($prodConfigPath)

# القاعدة التي يستعملها النظام فعلاً — من إعداده لا من تخمين: نسخةٌ من قاعدةٍ أخرى ليست نسخة أمان.
$connText = ([Text.Encoding]::UTF8.GetString($prodConfigBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json).ConnectionStrings.Default
$sqlBuilder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
# مكتبة PowerShell أقدم من مكتبة الخادم وترفض كلماتٍ يعرفها ⟵ نأخذ الاسم والخادم وبيانات الدخول وحدها.
foreach ($part in "$connText".Split(';')) {
    $k, $v = $part.Split('=', 2); if (-not $v) { continue }
    switch -Regex ($k.Trim()) {
        '^(Server|Data Source)$'            { $sqlBuilder['Data Source'] = $v.Trim() }
        '^(Database|Initial Catalog)$'      { if (-not $DbName) { $DbName = $v.Trim() } }
        '^(User Id|UID|User)$'              { $sqlBuilder['User ID'] = $v.Trim() }
        '^(Password|PWD)$'                  { $sqlBuilder['Password'] = $v }
    }
}
if (-not $DbName -or -not $sqlBuilder['Data Source']) { Write-Host "🔴 تعذّرت قراءة اسم القاعدة من الإعداد. لم يتغيّر شيء." -ForegroundColor Red; exit 1 }
if (-not $sqlBuilder['User ID']) { $sqlBuilder['Integrated Security'] = $true }
$sqlBuilder['Initial Catalog'] = 'master'; $sqlBuilder['TrustServerCertificate'] = $true
Write-Host "  ✔ قاعدة البيانات: $DbName" -ForegroundColor Green

# يردّ الخادم؟ — «الخدمة Running» لا تكفي: قد تقلع ثم تموت، أو تبقى في المهاجرات.
function Wait-Api([int]$Seconds) {
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) {
        try { return Invoke-RestMethod -Uri "http://localhost:5080/api/system/status" -TimeoutSec 5 } catch { Start-Sleep -Seconds 2 }
    }
    return $null
}
function Stop-Dms {
    if (Get-Service -Name "DmsApi" -ErrorAction SilentlyContinue) {
        Stop-Service -Name "DmsApi" -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
    Get-Process -Name "Dms.Api" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
# الرجوع إلى الملفات السابقة. القاعدة لا تُمسّ: المهاجرات إضافةٌ بحتة والنسخة السابقة تعمل معها.
function Restore-Previous([string]$Why) {
    Write-Host "`n🔴 $Why — رجوعٌ تلقائيّ إلى النسخة السابقة..." -ForegroundColor Red
    Stop-Dms
    Copy-Item -Path "$rollbackDir\api\*" -Destination "C:\DMS\api" -Recurse -Force
    Get-ChildItem -Path "C:\DMS\app" | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
    Copy-Item -Path "$rollbackDir\app\*" -Destination "C:\DMS\app" -Recurse -Force
    Start-Service -Name "DmsApi" -ErrorAction SilentlyContinue
    if (Wait-Api 120) { Write-Host "✔ النسخة السابقة ($oldVersion) تعمل من جديد." -ForegroundColor Green }
    else { Write-Host "🔴 النسخة السابقة لا تردّ بعد. ملفاتها في $rollbackDir ونسخة القاعدة: $bakFile" -ForegroundColor Red }
    Get-EventLog -LogName Application -Newest 30 -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -match 'Dms|\.NET Runtime|Application Error' } | Select-Object -First 5 |
        Select-Object TimeGenerated, Source, EntryType, Message | Format-List
    Write-Host "أرسل ما ظهر أعلاه للمراجعة قبل إعادة المحاولة." -ForegroundColor Yellow
    exit 1
}

# 3. أخذ نسخة احتياطية فورية للكود وقاعدة البيانات قبل التحديث
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$rollbackDir = "C:\DMS\releases\pre-update-$stamp"
Write-Host "`n[3/7] حفظ نسخة من الملفات الحالية في $rollbackDir..." -ForegroundColor Green

New-Item -ItemType Directory -Force -Path "$rollbackDir\api", "$rollbackDir\app", "C:\DMS\data\backups" | Out-Null
Copy-Item -Path "C:\DMS\api\*" -Destination "$rollbackDir\api" -Recurse -Force -ErrorAction SilentlyContinue
Copy-Item -Path "C:\DMS\app\*" -Destination "$rollbackDir\app" -Recurse -Force -ErrorAction SilentlyContinue
[System.IO.File]::WriteAllBytes("$rollbackDir\appsettings.Production.json.bak", $prodConfigBytes)
if (-not (Test-Path "$rollbackDir\api\Dms.Api.dll") -or -not (Test-Path "$rollbackDir\app\index.html")) {
    Write-Host "🔴 نسخة الملفات الحالية لم تكتمل (قرصٌ ممتلئ؟) — لا تحديث بلا طريق رجوع. لم يتغيّر شيء." -ForegroundColor Red; exit 1
}
Write-Host "  ✔ تم حفظ نسخة الكود والواجهة والأسرار في: $rollbackDir" -ForegroundColor Green

# الاحتفاظ بآخر 5 نسخ فقط في C:\DMS\releases لمنع امتلاء القرص
Get-ChildItem -Path "C:\DMS\releases" -Directory -ErrorAction SilentlyContinue |
    Sort-Object CreationTime -Descending |
    Select-Object -Skip 5 |
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

# 4. إيقاف الخدمة ثم نسخ القاعدة — بهذا الترتيب: ما يُكتب بين النسخة والإيقاف يضيع عند الرجوع.
Write-Host "`n[4/7] إيقاف الخدمة وأخذ نسخة من قاعدة البيانات..." -ForegroundColor Green
Stop-Dms
$bakFile = "C:\DMS\data\backups\${DbName}_pre_update_${stamp}.bak"
try {
    $cn = New-Object System.Data.SqlClient.SqlConnection $sqlBuilder.ConnectionString
    $cn.Open()
    foreach ($q in "BACKUP DATABASE [$($DbName.Replace(']', ']]'))] TO DISK = @f WITH INIT, COPY_ONLY, CHECKSUM", "RESTORE VERIFYONLY FROM DISK = @f WITH CHECKSUM") {
        $cm = $cn.CreateCommand(); $cm.CommandTimeout = 1800; $cm.CommandText = $q
        [void]$cm.Parameters.AddWithValue('@f', $bakFile); [void]$cm.ExecuteNonQuery()
    }
    $cn.Close()
    Write-Host "  ✔ نسخة القاعدة أُخذت وفُحصت: $bakFile" -ForegroundColor Green
} catch {
    # 🔴 كان «تنبيهاً غير حرج» ويكمل: مهاجراتٌ تُطبَّق على قاعدةٍ بلا نسخة.
    Write-Host "🔴 تعذّر نسخ قاعدة البيانات: $($_.Exception.Message)" -ForegroundColor Red
    Start-Service -Name "DmsApi" -ErrorAction SilentlyContinue
    if (Wait-Api 120) { Write-Host "✔ توقّف آمن — لم يتغيّر شيء والنظام الحالي عاد يعمل." -ForegroundColor Yellow }
    else { Write-Host "🔴 لم يتغيّر أيّ ملف، لكن الخدمة لا تردّ — شغّلها من services.msc" -ForegroundColor Red }
    exit 1
}

# 5. تحديث واجهة الويب (C:\DMS\app) والـ API (C:\DMS\api)
Write-Host "`n[5/7] فك حزم التحديث الجديد إلى C:\DMS\app و C:\DMS\api..." -ForegroundColor Green

try {
Write-Host "  - تنظيف ملفات الواجهة القديمة وفك dms-app.zip..." -ForegroundColor Gray
if (Test-Path "C:\DMS\app\*") {
    Get-ChildItem -Path "C:\DMS\app" -Recurse | Remove-Item -Force -Recurse -ErrorAction SilentlyContinue
}
Expand-Archive -Path $appZip -DestinationPath "C:\DMS\app" -Force -ErrorAction Stop
icacls "C:\DMS\app" /grant "IIS_IUSRS:(OI)(CI)(RX)" | Out-Null
Write-Host "  ✔ تم تحديث واجهة الويب (C:\DMS\app) بنجاح." -ForegroundColor Green

Write-Host "  - فك dms-api.zip فوق C:\DMS\api مع الحفاظ على الأسرار..." -ForegroundColor Gray
Expand-Archive -Path $apiZip -DestinationPath "C:\DMS\api" -Force -ErrorAction Stop

} catch { Restore-Previous "فشل فكّ الحزمة: $($_.Exception.Message)" }

# حارس الأمان: التأكد من بقاء appsettings.Production.json وعدم وجود appsettings.Development.json
if (-not (Test-Path $prodConfigPath)) {
    Write-Host "  ℹ استعادة ملف الأسرار appsettings.Production.json من النسخة المحفوظة..." -ForegroundColor Yellow
    [System.IO.File]::WriteAllBytes($prodConfigPath, $prodConfigBytes)
}
icacls $prodConfigPath /inheritance:r /grant:r "SYSTEM:(R)" /grant:r "Administrators:(F)" | Out-Null

if (Test-Path "C:\DMS\api\appsettings.Development.json") {
    Remove-Item "C:\DMS\api\appsettings.Development.json" -Force -ErrorAction SilentlyContinue
}
Write-Host "  ✔ تم تحديث الباك-إند (C:\DMS\api) وتأمين appsettings.Production.json بنجاح." -ForegroundColor Green

# 6. إعادة تشغيل خدمة DmsApi وتنشيط موقع IIS
Write-Host "`n[6/7] إعادة تشغيل خدمة DmsApi وتنشيط IIS..." -ForegroundColor Green
Start-Service -Name "DmsApi" -ErrorAction SilentlyContinue -ErrorVariable startError
Write-Host "  - بانتظار ردّ الخادم (يطبّق تحديثات القاعدة أوّل مرّة — حتى 3 دقائق)..." -ForegroundColor Gray
$localRes = Wait-Api 180
if (-not $localRes) { Restore-Previous "الخادم الجديد لم يردّ $startError" }

try {
    Import-Module WebAdministration -ErrorAction SilentlyContinue
    Stop-Website -Name "Default Web Site" -ErrorAction SilentlyContinue
    Start-Website -Name "DmsApp" -ErrorAction SilentlyContinue
} catch {}
Write-Host "  ✔ خدمة DmsApi وموقع DmsApp يعملان الآن." -ForegroundColor Green

# 7. الفحص النهائي للإصدار الجديد محلياً وعبر الدومين العام
Write-Host "`n[7/7] التحقق من الإصدار الجديد والخدمات الثلاث..." -ForegroundColor Green
$svcs = Get-Service -Name "Cloudflared", "DmsApi", "W3SVC" -ErrorAction SilentlyContinue
foreach ($s in $svcs) {
    $sColor = if ($s.Status -eq 'Running') { 'Green' } else { 'Red' }
    Write-Host "  - خدمة $($s.Name): $($s.Status)" -ForegroundColor $sColor
}

$newVersion = Get-DmsVersion "C:\DMS\api\Dms.Api.dll"
Write-Host "  ✔ الخادم يردّ محلياً (5080): الإصدار المثبَّت = $newVersion · الصيانة = $($localRes.maintenance)" -ForegroundColor Green

try {
    $domainRes = Invoke-RestMethod -Uri "https://$Domain/api/system/status" -TimeoutSec 10
    Write-Host "  ✔ استجابة الـ API عبر الدومين (https://$Domain): يردّ · الصيانة = $($domainRes.maintenance)" -ForegroundColor Green
} catch {
    Write-Host "  ⚠️ تعذر الوصول عبر الدومين الخارجي حالياً: $($_.Exception.Message)" -ForegroundColor Yellow
}

# 🔐 قفل مجلدات C:\DMS (ADR-065) — مرّةً واحدة: إن كانت مقفلة فلا شيء يتغيّر. وفشلُه لا يُفشل التحديث (يتراجع وحده).
$lockScript = Join-Path $PSScriptRoot "11-trial-secure-folders.ps1"
if (Test-Path $lockScript) {
    $lockState = powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Action Status | Select-Object -Last 1
    if ($lockState -match 'ACL=secured') { Write-Host "  ✔ مجلدات C:\DMS مقفلة." -ForegroundColor Green }
    else {
        Write-Host "`n🔐 مجلدات C:\DMS مكشوفة لحسابات هذا الجهاز — جاري قفلها..." -ForegroundColor Yellow
        powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Action Apply
        if ($LASTEXITCODE -ne 0) { Write-Host "  ⚠️ لم يكتمل القفل وعادت الصلاحيات كما كانت. التحديث نفسه سليم — أرسل الرسالة أعلاه للمراجعة." -ForegroundColor Yellow }
    }
} else { Write-Host "  ⚠️ 11-trial-secure-folders.ps1 غير موجود بجوار هذا السكربت — المجلدات لم تُفحص." -ForegroundColor Yellow }

Write-Host "`n==========================================================" -ForegroundColor Green
Write-Host "  ✅ اكتمل تحديث النظام بنجاح: ($oldVersion  --->  $newVersion)" -ForegroundColor Green
Write-Host "  📦 نسخة التراجع المحفوظة: $rollbackDir" -ForegroundColor Cyan
Write-Host "  🌐 افتح https://$Domain واضغط Ctrl+F5 (أو حدّث متصفح الهاتف)." -ForegroundColor Green
Write-Host "  🔎 وللتأكّد من الخادم نفسه: ادخل سوبر أدمن ⟵ «حول النظام» (الإصدار لا يظهر لغير المسجَّل عمداً)." -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Green
