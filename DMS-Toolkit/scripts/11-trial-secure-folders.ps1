<#
.SYNOPSIS
    11-trial-secure-folders.ps1 - يقفل مجلدات C:\DMS بصلاحيات ويندوز. يُشغَّل على [ 🧪 حاسبة التجربة ] (وعلى الـMini PC لاحقاً).
.DESCRIPTION
    🔴 لماذا؟ (ADR-065) خدمة DmsApi تعمل بحساب SYSTEM، وأيُّ مجلدٍ يُنشأ في جذر القرص يرث «تعديل» لكل حسابٍ على الجهاز:
       فمَن يبدّل ملفاً في C:\DMS\api ينفّذ كوده بأعلى صلاحية، ومَن يقرأ C:\DMS\releases يأخذ أسرار الإنتاج من نسخ التراجع.
    ما يصير:
      C:\DMS            النظام والمديرون · والمستخدمون يعبرون منه فقط
      C:\DMS\api        النظام والمديرون وحدهم
      C:\DMS\data       النظام والمديرون · وحساب محرّك SQL على data\backups
      C:\DMS\releases   النظام والمديرون وحدهم (فيها نسخ الأسرار)
      C:\DMS\app        النظام والمديرون · والبقية قراءة (ملفات الموقع العلنية — يقرؤها IIS)
    بعد القفل يفحص الخدمة والموقع وكتابة SQL، وإن تعطّل شيءٌ أعاد كل شيء كما كان وحده.
.PARAMETER Action
    Status (افتراضي: يفحص ولا يغيّر) · Apply (يقفل) · Undo (يعيد الوراثة كما كانت)
#>
param(
    [ValidateSet('Status', 'Apply', 'Undo')][string]$Action = 'Status',
    [string]$Root = 'C:\DMS',
    [switch]$SkipChecks   # للاختبار على مجلدٍ مؤقت: بلا خدمةٍ ولا IIS ولا SQL، وبلا تغيير المالك
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\_dms-common.ps1"

# بالمعرّفات لا بالأسماء: أسماء المجموعات تتغيّر بلغة ويندوز.
$sSystem = 'S-1-5-18'; $sAdmins = 'S-1-5-32-544'; $sUsers = 'S-1-5-32-545'; $sIis = 'S-1-5-32-568'
$trusted = @($sSystem, $sAdmins, 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')   # والأخير TrustedInstaller
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
if ($Root.Length -le 3 -or $Root -like "$env:SystemRoot*" -or $Root -like "$env:ProgramFiles*") { Write-Host "🔴 لا يُقفل جذر قرصٍ ولا مجلد نظام: $Root" -ForegroundColor Red; exit 1 }
if (-not $isAdmin -and -not $SkipChecks) { Write-Host "🔴 شغّل PowerShell بصلاحيات المسؤول (Run as Administrator)." -ForegroundColor Red; exit 1 }
# «ممنوع» هنا تعني مقفلاً لا غائباً — فلا يسقط الفحص والتراجع على مجلدٍ سبق قفله.
$isDms = try { Test-Path (Join-Path $Root 'api\Dms.Api.exe') -ErrorAction Stop } catch { $Action -ne 'Apply' }
if (-not $isDms) { Write-Host "🔴 $Root ليس مجلد تثبيت DMS (لا يوجد api\Dms.Api.exe) — لم يتغيّر شيء." -ForegroundColor Red; exit 1 }

$sqlSvc = Get-DmsSqlService
$sqlAccount = if ($sqlSvc) { "NT SERVICE\$($sqlSvc.Name)" } else { $null }
$sqlServer = if ($sqlSvc -and $sqlSvc.Name -ne 'MSSQLSERVER') { '.\' + $sqlSvc.Name.Split('$')[1] } else { '.' }

# لكل مجلد: مَن غير النظام والمديرين، وبأيّ حقّ.
$plan = @(
    @{ Path = $Root;                    Extra = @("*${sUsers}:(RX)") }                     # هذا المجلد وحده — لا يورَّث
    @{ Path = "$Root\api";              Extra = @() }
    @{ Path = "$Root\data";             Extra = @() }
    @{ Path = "$Root\releases";         Extra = @() }
    @{ Path = "$Root\setup";            Extra = @() }   # سكربتاتٌ تعمل بصلاحية مدير (Setup.exe)
    @{ Path = "$Root\app";              Extra = @("*${sUsers}:(OI)(CI)(RX)", "*${sIis}:(OI)(CI)(RX)") }
)

function Invoke-Icacls([string[]]$IcaclsArgs) {
    $out = & "$env:SystemRoot\System32\icacls.exe" @IcaclsArgs
    if ($LASTEXITCODE -ne 0) { throw "فشل icacls $($IcaclsArgs -join ' ') : $($out | Select-Object -Last 2)" }
}

# مَن يستطيع الكتابة (أو القراءة حيث لا يجوز) وهو ليس من الموثوقين؟
function Get-Exposure([string]$Path, [bool]$ReadAllowed) {
    $write = [Security.AccessControl.FileSystemRights]'WriteData,AppendData,Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
    $read  = [Security.AccessControl.FileSystemRights]'ReadData'
    foreach ($r in (Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        if ($r.AccessControlType -ne 'Allow' -or $trusted -contains $r.IdentityReference.Value) { continue }
        if ($r.IdentityReference.Value -like 'S-1-5-80-*') { continue }                     # حسابات الخدمات (محرّك SQL)
        $what = if ($r.FileSystemRights -band $write) { 'كتابة' } elseif (-not $ReadAllowed -and ($r.FileSystemRights -band $read)) { 'قراءة' } else { continue }
        $name = try { $r.IdentityReference.Translate([Security.Principal.NTAccount]).Value } catch { $r.IdentityReference.Value }
        "$name ($what)"
    }
}

function Show-Status {
    $open = 0
    foreach ($p in $plan) {
        if (-not (Test-Path -LiteralPath $p.Path)) { Write-Host "  - $($p.Path): غير موجود" -ForegroundColor DarkGray; continue }
        $bad = @(Get-Exposure $p.Path ($p.Extra.Count -gt 0) | Select-Object -Unique)
        if ($bad.Count) { $open++; Write-Host "  🔴 $($p.Path): مفتوح لـ $($bad -join ' · ')" -ForegroundColor Red }
        else { Write-Host "  ✔ $($p.Path): مقفل" -ForegroundColor Green }
    }
    # ملفُّ أسرارٍ في نسخة تراجع يُقرأ وحده يكفي — يُفحص الملف لا المجلد.
    foreach ($f in @(Get-ChildItem -LiteralPath "$Root\api", "$Root\releases" -Recurse -Filter 'appsettings.Production.json*' -File -ErrorAction SilentlyContinue)) {
        $bad = @(Get-Exposure $f.FullName $false | Select-Object -Unique)
        if ($bad.Count) { $open++; Write-Host "  🔴 ملف أسرار مكشوف: $($f.FullName) — $($bad -join ' · ')" -ForegroundColor Red }
    }
    return $open
}

function Undo-Lock {
    foreach ($p in $plan) { if (Test-Path -LiteralPath $p.Path) { Invoke-Icacls @($p.Path, '/reset', '/Q') } }
    # ما كانت مراحل التثبيت تمنحه (04 و06).
    if (Test-Path "$Root\app") { Invoke-Icacls @("$Root\app", '/grant', "*${sIis}:(OI)(CI)(RX)", '/Q') }
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  🔐 قفل مجلدات DMS — $Action   ($Root)" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

if ($Action -eq 'Status') {
    $n = Show-Status
    if ($n) { Write-Host "`n⚠️ $n موضعٌ مكشوف. للقفل:  .\11-trial-secure-folders.ps1 -Action Apply" -ForegroundColor Yellow; Write-Host 'ACL=open' }
    else { Write-Host "`n✅ كل المجلدات مقفلة." -ForegroundColor Green; Write-Host 'ACL=secured' }
    exit 0
}

if ($Action -eq 'Undo') {
    Undo-Lock
    Write-Host "✔ عادت الصلاحيات الموروثة كما كانت قبل القفل." -ForegroundColor Yellow; Write-Host 'ACL=open'; exit 0
}

# ───────── Apply ─────────
# الموقع والخادم كما هما قبل القفل: فلا يُتَّهم القفل بعطلٍ سابق.
function Test-Url([string]$u) { try { return (Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 15).StatusCode -eq 200 } catch { return $false } }
if (-not $SkipChecks) { $apiUrl = "http://localhost:$(Get-DmsApiPort $Root)/api/system/status"; $webUrl = "http://localhost:$(Get-DmsWebPort)/index.html"
    $apiBefore = Test-Url $apiUrl; $appBefore = Test-Url $webUrl }

try {
    New-Item -ItemType Directory -Force -Path "$Root\releases", "$Root\data\backups" | Out-Null
    Write-Host "`n[1/3] ضبط الصلاحيات..." -ForegroundColor Green
    foreach ($p in $plan) {
        if (-not (Test-Path -LiteralPath $p.Path)) { continue }
        # الجذر آخر الأمر لنفسه وحده؛ وكلُّ مجلدٍ تحته بقائمته الصريحة فلا يعتمد على وراثته.
        $a = @($p.Path, '/inheritance:r', '/grant:r', "*${sSystem}:(OI)(CI)(F)", "*${sAdmins}:(OI)(CI)(F)")
        foreach ($g in $p.Extra) { $a += $g }
        # يُزال ما مُنح صراحةً للجميع قبل ذلك (الموروث يزول بـ/inheritance:r).
        foreach ($wide in 'S-1-1-0', 'S-1-5-11') { Invoke-Icacls @($p.Path, '/remove:g', "*$wide", '/Q') }
        Invoke-Icacls ($a + '/Q')
        Write-Host "  ✔ $($p.Path)" -ForegroundColor Gray
    }
    if ($sqlAccount -and -not $SkipChecks) {
        Invoke-Icacls @("$Root\data\backups", '/grant', "${sqlAccount}:(OI)(CI)(M)", '/Q')
        Write-Host "  ✔ حساب محرّك SQL يكتب في data\backups ($sqlAccount)" -ForegroundColor Gray
    }
    # المالك يستطيع تغيير صلاحيات ملفّه ولو مُنع — فالملكية للمديرين.
    if (-not $SkipChecks) { Invoke-Icacls @($Root, '/setowner', "*$sAdmins", '/T', '/C', '/Q') }

    Write-Host "`n[2/3] الحالة بعد القفل:" -ForegroundColor Green
    if (Show-Status) { throw 'بقي موضعٌ مكشوف بعد القفل.' }

    if (-not $SkipChecks) {
        Write-Host "`n[3/3] التحقق أن النظام ما زال يعمل..." -ForegroundColor Green
        Restart-Service DmsApi -Force; $ok = $false
        foreach ($i in 1..20) { Start-Sleep 3; if (Test-Url $apiUrl) { $ok = $true; break } }
        if (-not $ok -and $apiBefore) { throw 'خادم الـAPI لا يردّ بعد القفل.' }
        Write-Host "  ✔ الـAPI يردّ: $ok" -ForegroundColor Green
        $appNow = Test-Url $webUrl
        if (-not $appNow -and $appBefore) { throw 'الموقع (IIS) لا يفتح بعد القفل.' }
        Write-Host "  ✔ الموقع يفتح: $appNow" -ForegroundColor Green
        if ($sqlSvc) {
            $probe = "$Root\data\backups\_acl_probe.bak"
            $wrote = try { Invoke-DmsSql "Server=$sqlServer;Integrated Security=true;TrustServerCertificate=true" "BACKUP DATABASE [model] TO DISK = @f WITH COPY_ONLY, INIT" @{ f = $probe }; Test-Path $probe } catch { $false }
            Remove-Item $probe -Force -ErrorAction SilentlyContinue
            if (-not $wrote) { throw 'محرّك SQL لا يستطيع الكتابة في data\backups — النسخ الاحتياطي كان سيفشل.' }
            Write-Host "  ✔ محرّك SQL يكتب نسخه" -ForegroundColor Green
        }
    }
} catch {
    Write-Host "`n🔴 $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "⏪ إعادة الصلاحيات كما كانت..." -ForegroundColor Yellow
    Undo-Lock
    if ($sqlAccount -and -not $SkipChecks) { Invoke-Icacls @("$Root\data\backups", '/grant', "${sqlAccount}:(OI)(CI)(M)", '/Q'); Restart-Service DmsApi -Force -ErrorAction SilentlyContinue }
    Write-Host 'ACL=open'; exit 1
}
Write-Host "`n✅ المجلدات مقفلة والنظام يعمل. للتراجع: -Action Undo" -ForegroundColor Green
Write-Host "   👉 وللاطمئنان: خذ نسخةً احتياطية واحدة من شاشة النسخ." -ForegroundColor Cyan
Write-Host 'ACL=secured'
exit 0
