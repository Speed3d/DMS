<#
.SYNOPSIS
    00-reset-trial.ps1 - 🔴 تصفير جهازٍ عليه DMS بالكامل: يحذف البرنامج والقاعدة والمرفقات والنسخ ومفاتيح الختم.
.DESCRIPTION
    ⛔ **لا تشغّله على سيرفرٍ فيه عملٌ حقيقيّ.** لإزالة البرنامج مع إبقاء البيانات: «إضافة أو إزالة البرامج» ⟵ DMS.
    ولمسح البيانات وحدها والنظام يعمل: الإعدادات ⟵ النظام ⟵ «تصفير قاعدة البيانات» (سوبر أدمن).
    قبل الحذف يأخذ نسخةً من القاعدة والأسرار إلى C:\DMS-قبل-التصفير-<التاريخ> — **بلا المرفقات** — ولا يكمل إن فشلت.
.PARAMETER ConfirmText
    اسم الدومين كما هو في الإعداد — يُسأل عنه إن لم يُمرَّر.
#>
param([string]$ConfirmText = '', [string]$DbName = '')
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
. "$PSScriptRoot\_dms-common.ps1"
$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "🔴 شغّل PowerShell بصلاحيات المسؤول (Run as Administrator)." -ForegroundColor Red; exit 1 }

$dms = Get-DmsConfig 'C:\DMS'
$master = if ($dms) { $dms.Master } else { "Server=$(Get-DmsSqlServer (Get-DmsSqlService));Database=master;Integrated Security=true;TrustServerCertificate=true" }
# 🔴 كان الاسم مكتوباً هنا «DmsTrial» — والقاعدة الحقيقية هي التي في الإعداد.
if ($dms) { $DbName = $dms.Database }
$phrase = if ($dms -and $dms.Domain) { $dms.Domain } else { 'RESET' }
$hasDb = $DbName -and [int](Invoke-DmsSql $master 'SELECT COUNT(*) FROM sys.databases WHERE name = @n' @{ n = $DbName } -Scalar)
$count = { param($t) try { Invoke-DmsSql $master "SELECT COUNT(*) FROM $(Format-DmsName $DbName).dbo.$t" -Scalar } catch { '؟' } }

Write-Host "==========================================================" -ForegroundColor Red
Write-Host "  🔴 تصفير هذا الجهاز — لا رجعة فيه" -ForegroundColor Red
Write-Host "==========================================================" -ForegroundColor Red
Write-Host "  سيُحذف نهائياً:"
if ($hasDb) { Write-Host "   • قاعدة البيانات «$DbName»: صادر $(& $count 'OutgoingBooks') · وارد $(& $count 'IncomingBooks') · مستخدمون $(& $count 'Users')" -ForegroundColor Yellow }
Write-Host "   • C:\DMS كلُّه: المرفقات والنسخ الاحتياطية ومفاتيح ختم الكتب" -ForegroundColor Yellow
Write-Host "   • الخدمة والموقع ونفق هذا الدومين" -ForegroundColor Yellow
Write-Host "  ⚠️ وبعده لا يُتحقّق من ختم أيّ كتابٍ مطبوع إلا بملفّ الأسرار المحفوظ." -ForegroundColor Yellow
if (-not $ConfirmText) { $ConfirmText = Read-Host "`nللمتابعة اكتب «$phrase» بالضبط (وأيُّ شيءٍ آخر يلغي)" }
if ($ConfirmText -cne $phrase) { Write-Host "أُلغي — لم يُحذف شيء." -ForegroundColor Green; exit 1 }

# 0. نسخة أمان خارج C:\DMS — وفشلُها يوقف كلَّ شيء.
$safe = "C:\DMS-قبل-التصفير-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
if ($hasDb -or $dms) {
    Write-Host "`n[0/5] نسخة أمان (القاعدة والأسرار — بلا المرفقات)..." -ForegroundColor Cyan
    try {
        New-Item -ItemType Directory $safe | Out-Null
        if ($dms) { Copy-Item 'C:\DMS\api\appsettings.Production.json' $safe }
        if ($hasDb) {
            $bak = "$safe\$DbName.bak"
            Invoke-DmsSql $master "BACKUP DATABASE $(Format-DmsName $DbName) TO DISK = @f WITH INIT, COPY_ONLY, CHECKSUM" @{ f = $bak }
            Invoke-DmsSql $master 'RESTORE VERIFYONLY FROM DISK = @f WITH CHECKSUM' @{ f = $bak }
        }
        icacls $safe /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)(F)' '*S-1-5-32-544:(OI)(CI)(F)' | Out-Null
        Write-Host "  ✔ $safe" -ForegroundColor Green
    } catch { Write-Host "🔴 تعذّرت نسخة الأمان: $($_.Exception.Message)`nلم يُحذف شيء." -ForegroundColor Red; exit 1 }
}
$ErrorActionPreference = 'Continue'

Write-Host "`n[1/5] الخدمة..." -ForegroundColor Cyan
if (Get-Service -Name 'DmsApi' -ErrorAction SilentlyContinue) {
    Stop-Service DmsApi -Force -ErrorAction SilentlyContinue; Start-Sleep 2; sc.exe delete DmsApi | Out-Null
    Write-Host '  ✔ أُزيلت DmsApi.' -ForegroundColor Green
}

Write-Host "`n[2/5] النفق..." -ForegroundColor Cyan
$sysCf = 'C:\Windows\System32\config\systemprofile\.cloudflared'; $yml = "$sysCf\config.yml"
$text = if (Test-Path $yml) { [IO.File]::ReadAllText($yml) } else { '' }
$others = @([regex]::Matches($text, 'hostname:\s*["'']?([^"''\s]+)') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -ne $phrase } | Select-Object -Unique)
if ($others.Count) {
    # خدمة النفق واحدةٌ لكل جهاز — حذفُها كان يُسقط أيَّ دومينٍ آخر عليه.
    Write-Host "  ℹ النفق يخدم أيضاً: $($others -join ' · ') — بقي كما هو." -ForegroundColor Yellow
} elseif (Get-Service -Name 'Cloudflared' -ErrorAction SilentlyContinue) {
    Stop-Service Cloudflared -Force -ErrorAction SilentlyContinue; Start-Sleep 2; sc.exe delete Cloudflared | Out-Null
    if (Test-Path $sysCf) { Remove-Item -LiteralPath $sysCf -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host '  ✔ أُزيل نفق هذا الدومين.' -ForegroundColor Green
}

Write-Host "`n[3/5] الموقع والجدار الناريّ..." -ForegroundColor Cyan
try {
    Import-Module WebAdministration -ErrorAction Stop
    if (Get-Website -Name 'DmsApp' -ErrorAction SilentlyContinue) { Remove-Website -Name 'DmsApp'; Write-Host '  ✔ أُزيل DmsApp.' -ForegroundColor Green }
} catch { Write-Host "  ⚠️ IIS: $($_.Exception.Message)" -ForegroundColor DarkYellow }
Get-NetFirewallRule -Name 'DMS-LAN-HTTPS' -ErrorAction SilentlyContinue | Remove-NetFirewallRule

Write-Host "`n[4/5] قاعدة البيانات..." -ForegroundColor Cyan
if ($hasDb) {
    try {
        $n = Format-DmsName $DbName; [System.Data.SqlClient.SqlConnection]::ClearAllPools()
        Invoke-DmsSql $master "ALTER DATABASE $n SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE $n"
        Write-Host "  ✔ حُذفت «$DbName»." -ForegroundColor Green
    } catch { Write-Host "  🔴 $($_.Exception.Message)" -ForegroundColor Red }
}

Write-Host "`n[5/5] المجلد C:\DMS..." -ForegroundColor Cyan
if (Test-Path 'C:\DMS') { Remove-Item -LiteralPath 'C:\DMS' -Recurse -Force -ErrorAction SilentlyContinue }
if (Test-Path 'C:\DMS') { Write-Host '  ⚠️ بقيت ملفاتٌ مستعملة — أعد تشغيل الجهاز واحذف C:\DMS.' -ForegroundColor DarkYellow } else { Write-Host '  ✔ حُذف.' -ForegroundColor Green }
# أثرُ Setup.exe في «البرامج» وقائمة «ابدأ»
Remove-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{7E0B6E51-5D0C-4E0C-9A55-0D4D5A1C0730}_is1' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\DMS" -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "`n✅ الجهاز نظيف. للتثبيت من جديد: DMS-Setup-<الإصدار>.exe" -ForegroundColor Green
if (Test-Path $safe) { Write-Host "📦 نسخة الأمان: $safe — انقلها خارج الجهاز أو احذفها حين تتأكّد." -ForegroundColor Cyan }
exit 0
