<#
.SYNOPSIS
    dms-setup.ps1 - منسّق التثبيت والتحديث والإزالة (ADR-073). يناديه Setup.exe — ويعمل وحده من سطر الأوامر.
.DESCRIPTION
    لا يعيد كتابة المراحل: يختار ما يلزم منها، ويفحص قبل أن يلمس شيئاً، وبعد أن ينتهي.
      Check      يصف الجهاز (سطور KEY=VALUE يقرؤها المعالج) ولا يغيّر شيئاً.
      Install    تثبيتٌ من الصفر — أو **إعادة تثبيتٍ بالأسرار والبيانات المحفوظة** إن وُجدت.
      Update     المرحلة 09: نسخةٌ قبله، ورجوعُ الملفات والقاعدة إن فشل.
      Uninstall  يزيل الخدمة والموقع والبرنامج. 🔴 **ولا يحذف البيانات ولا القاعدة ولا مفاتيح الختم أبداً.**
#>
param(
    [Parameter(Mandatory)][ValidateSet('Check', 'Install', 'Update', 'Uninstall')][string]$Mode,
    [string]$PackageDir = '',
    [string]$SearchDir  = '',
    [string]$Domain     = 'dms.denland.net',
    [string]$DbName     = 'DmsDb',
    [int]$ApiPort       = 5080,
    [int]$WebPort       = 80,
    [switch]$SkipTunnel,
    [string]$LogDir     = 'C:\DMS\setup\logs'
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
. "$PSScriptRoot\_dms-common.ps1"
$Root = 'C:\DMS'
if (-not $PackageDir) { $PackageDir = $PSScriptRoot }
$kept = "$Root\data\appsettings.Production.json.kept"
$live = "$Root\api\appsettings.Production.json"
$apiZip = Join-Path $PackageDir 'dms-api.zip'; $appZip = Join-Path $PackageDir 'dms-app.zip'


# ───────────────────────── الفحص ─────────────────────────
if ($Mode -eq 'Check') {
    $installed = Test-Path $live
    $sql = Get-DmsSqlService
    "INSTALLED=$([int]$installed)"
    "KEPT=$([int](Test-Path $kept))"
    "CURRENT=$(if ($installed) { (Get-DmsVersion "$Root\api\Dms.Api.dll").Split(' ')[0] })"
    "SQL=$(if ($sql) { "$($sql.Name)|$($sql.Status)" })"
    # منافذ مقترحة: المطلوب إن كان حرّاً، وإلا ما بعده. وIIS على 80 نفسه لا يُعدّ منازعاً: موقعه الافتراضيّ يُوقف.
    $iis = [bool](Get-Service W3SVC -ErrorAction SilentlyContinue)
    $web80 = (Test-DmsPortFree 80) -or ($iis -and @(Get-NetTCPConnection -State Listen -LocalPort 80 -ErrorAction SilentlyContinue).OwningProcess -contains 4)
    "WEBPORT=$(if ($web80) { 80 } else { Get-DmsFreePort 8080 })"
    "APIPORT=$(Get-DmsFreePort 5080)"
    "TUNNEL=$([int][bool](Get-Service Cloudflared -ErrorAction SilentlyContinue))"
    exit 0
}

# ───────────────────────── السجلّ والتشغيل ─────────────────────────
New-Item -ItemType Directory -Force $LogDir | Out-Null
$log = Join-Path $LogDir "$($Mode.ToLower())-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
$secret = ''
function Say([string]$Text) {
    Write-Output $Text
    # 🔐 كلمة المرور الأولى تظهر على الشاشة ولا تُكتب في السجلّ. وتُعرف لحظةَ توليدها — المرحلة 04 نفسها تطبعها.
    if ($Mode -eq 'Install' -and -not $script:secret -and (Test-Path $live)) { try { $script:secret = "$(([IO.File]::ReadAllText($live) | ConvertFrom-Json).Seed.AdminPassword)" } catch { } }
    $line = if ($script:secret) { $Text.Replace($script:secret, '••••••') } else { $Text }
    [IO.File]::AppendAllText($log, "$line`r`n", (New-Object Text.UTF8Encoding $false))
}
function Stop-Setup([string]$Why) { Say "🔴 $Why"; Say "السجلّ: $log"; exit 1 }
function Step([string]$Script, [string[]]$With = @(), [switch]$Optional) {
    $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $Script) @With 2>&1 | ForEach-Object { Say "$_" }
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $Optional) { Stop-Setup "توقّفت المرحلة $Script (رمز $code)." }
    $script:stepOk = $code -eq 0
}
function Wait-Dms([int]$Port, [int]$Seconds = 120) {
    $until = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $until) { try { $null = Invoke-RestMethod "http://localhost:$Port/api/system/status" -TimeoutSec 5; return $true } catch { Start-Sleep 2 } }
    return $false
}
if ($Mode -ne 'Uninstall') { foreach ($z in $apiZip, $appZip) { if (-not (Test-Path $z)) { Stop-Setup "الحزمة ناقصة: $z" } } }

# ───────────────────────── التحديث ─────────────────────────
if ($Mode -eq 'Update') {
    $c = Get-DmsConfig $Root
    if (-not $c) { Stop-Setup 'لا تثبيت سابق على هذا الجهاز.' }
    Step '09-trial-update-release.ps1' @('-SourceDrive', $PackageDir, '-SearchDirs', $(if ($SearchDir) { $SearchDir } else { $PackageDir }), '-Domain', $(if ($c.Domain) { $c.Domain } else { $Domain }))
    Say "السجلّ: $log"
    exit 0
}

# ───────────────────────── الإزالة ─────────────────────────
if ($Mode -eq 'Uninstall') {
    if (Test-Path $live) {
        # 🔴 مفتاح الختم: ضياعُه يجعل كل كتابٍ مطبوع غير قابلٍ للتحقّق. يُحفظ **قبل** حذف أيّ شيء.
        [IO.File]::Copy($live, $kept, $true)
        if ((Get-FileHash $live).Hash -ne (Get-FileHash $kept).Hash) { Stop-Setup 'تعذّر حفظ ملفّ الأسرار — لم يُحذف شيء.' }
        # الأسرار نفسها في مكانٍ لا يقرؤه غير المدير — ولو لم تُقفل المجلدات بعد.
        & icacls.exe $kept /inheritance:r /grant:r '*S-1-5-18:(F)' '*S-1-5-32-544:(F)' | Out-Null
        Say "✔ حُفظت الأسرار ومفاتيح الختم في $kept"
    }
    if (Get-Service DmsApi -ErrorAction SilentlyContinue) { Stop-Service DmsApi -Force -ErrorAction SilentlyContinue; & sc.exe delete DmsApi | Out-Null; Start-Sleep 2; Say '✔ أُزيلت الخدمة.' }
    try { Import-Module WebAdministration -ErrorAction Stop; if (Get-Website -Name DmsApp -ErrorAction SilentlyContinue) { Remove-Website -Name DmsApp; Say '✔ أُزيل الموقع من IIS.' } } catch { }
    Get-NetFirewallRule -Name 'DMS-LAN-HTTPS' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    foreach ($d in 'api', 'app') { if (Test-Path "$Root\$d") { Remove-Item -LiteralPath "$Root\$d" -Recurse -Force -ErrorAction SilentlyContinue } }
    Say "✔ أُزيل البرنامج. وبقيت **بياناتك كلّها**: $Root\data وقاعدة البيانات والنسخ. وإعادة التثبيت تستعملها كما هي."
    Say 'ℹ بقي نفق Cloudflare كما هو — قد يخدم دوميناً آخر على هذا الجهاز.'
    exit 0
}

# ───────────────────────── التثبيت ─────────────────────────
# كلُّ الفحوص قبل أوّل تغيير.
if (Test-Path $live) { Stop-Setup 'النظام مثبَّتٌ على هذا الجهاز — استعمل التحديث لا التثبيت.' }
$reuse = Test-Path $kept
$sql = Get-DmsSqlService
if (-not $sql) { Stop-Setup 'لا SQL Server على هذا الجهاز. ثبّت «SQL Server 2022 Express» (خيار Basic) من https://www.microsoft.com/sql-server/sql-server-downloads ثم أعد التشغيل. لم يتغيّر شيء.' }
if ($sql.Status -ne 'Running') { Start-Service $sql.Name }
$server = Get-DmsSqlServer $sql
if ($reuse) {
    # الإعداد المحفوظ هو الحقيقة: قاعدته ومنفذه — لا ما كُتب في المعالج.
    $tmp = Join-Path $env:TEMP "dms-kept-$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory "$tmp\api" | Out-Null
    try { Copy-Item $kept "$tmp\api\appsettings.Production.json"; $c = Get-DmsConfig $tmp } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
    $DbName = $c.Database; $ApiPort = $c.ApiPort; $server = $c.Server
    Say "ℹ وُجد تثبيتٌ سابق أُزيل: يُعاد بأسراره وقاعدته ($DbName)."
} else {
    $exists = try { Invoke-DmsSql "Server=$server;Integrated Security=true;TrustServerCertificate=true" 'SELECT COUNT(*) FROM sys.databases WHERE name = @n' @{ n = $DbName } -Scalar } catch { Stop-Setup "تعذّر الاتصال بـSQL Server ($server): $($_.Exception.Message)" }
    if ($exists) { Stop-Setup "قاعدةٌ باسم «$DbName» موجودة على هذا الجهاز ولا أسرار محفوظة تخصّها. اختر اسماً آخر — لن تُمسّ قاعدةٌ لا نعرف صاحبها." }
}
if ($ApiPort -eq $WebPort) { Stop-Setup 'منفذ الموقع ومنفذ الخادم لا يكونان واحداً.' }
if (-not (Test-DmsPortFree $ApiPort)) { Stop-Setup "منفذ الخادم $ApiPort مشغول ببرنامجٍ آخر. لم يتغيّر شيء." }
if ($WebPort -ne 80 -and -not (Test-DmsPortFree $WebPort)) { Stop-Setup "منفذ الموقع $WebPort مشغول ببرنامجٍ آخر. لم يتغيّر شيء." }
$free = [math]::Round((Get-PSDrive C).Free / 1GB, 1)
if ($free -lt 5) { Stop-Setup "المساحة الحرّة على C: ‏$free غيغابايت — يلزم 5 على الأقل." }

Say '── [1/7] إطار ‎.NET'
if (-not (Install-DmsRuntime $apiZip @($PackageDir, $SearchDir, $PSScriptRoot) 6>&1 | ForEach-Object { if ($_ -is [bool]) { $_ } else { Say "$_" | Out-Host } } | Select-Object -Last 1)) { Stop-Setup 'إطار ‎.NET غير موجود — لم يتغيّر شيء.' }
Say '── [2/7] الملفات'
Step '02-trial-unpack.ps1' @('-SourceDrive', $PackageDir)
if ($reuse) { Copy-Item $kept $live -Force }
Say '── [3/7] الأسرار والقاعدة'
Step '04-trial-secrets-and-db.ps1' @('-Domain', $Domain, '-DbServer', $server, '-DbName', $DbName, '-ApiPort', "$ApiPort")
$cfg = Get-DmsConfig $Root
if (-not $cfg) { Stop-Setup 'لم يُكتب ملفّ الأسرار.' }
if (-not (Get-DmsSchema $cfg.Master $DbName)) { Stop-Setup 'لم تُنشأ جداول القاعدة — راجع السجلّ.' }
Say '── [4/7] خدمة ويندوز'
Step '05-trial-service-setup.ps1'
if (-not (Wait-Dms $ApiPort)) { Stop-Setup 'الخدمة لا تردّ بعد دقيقتين.' }
Say '── [5/7] الموقع (IIS)'
Step '06-trial-iis-setup.ps1' @('-WebPort', "$WebPort")
try { $null = Invoke-WebRequest "http://localhost:$WebPort/index.html" -UseBasicParsing -TimeoutSec 15 } catch { Stop-Setup "الموقع لا يفتح على المنفذ ${WebPort}: $($_.Exception.Message)" }
Say '── [6/7] قفل المجلدات'
Step '11-trial-secure-folders.ps1' @('-Action', 'Apply') -Optional
if (-not $stepOk) { Say '⚠️ لم يكتمل القفل وعادت الصلاحيات كما كانت — النظام يعمل. شغّل المرحلة 11 لاحقاً.' }
Say '── [7/7] نفق Cloudflare'
if ($SkipTunnel) { Say 'ℹ أُجّل. من قائمة «ابدأ»: «DMS — ربط الدومين».' }
else {
    Step '07-trial-tunnel-setup.ps1' @('-Domain', $Domain) -Optional
    if (-not $stepOk) { Say '⚠️ لم يكتمل ربط الدومين — النظام يعمل على هذا الجهاز. أعد المحاولة من «DMS — ربط الدومين» في قائمة «ابدأ».' }
}
if ($reuse) { Remove-Item $kept -Force; Say '✅ عاد النظام ببياناته ومستخدميه كما كان. الدخول بكلمات المرور السابقة.' }
else {
    Say ''
    Say '✅ اكتمل التثبيت.'
    Write-Output "ADMINUSER=$($cfg.Raw.Seed.AdminUsername)"
    Write-Output "ADMINPASS=$($cfg.Raw.Seed.AdminPassword)"
}
Say "السجلّ: $log"
exit 0
