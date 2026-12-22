<#
.SYNOPSIS
    15-lan-access.ps1 - الدخول المباشر من شبكة المكتب (ADR-073). يُشغَّل على السيرفر بصلاحية مدير.
.DESCRIPTION
    بعده يفتح موظفو المكتب العنوان نفسه (https://الدومين) من السيرفر مباشرةً: أسرع، ويعمل ولو انقطع الإنترنت.
    والشهادة موثوقةٌ مجانية من Let's Encrypt، تصدر وتُجدَّد وحدها. وما يفشل هنا لا يمسّ الدخول عبر الإنترنت.
.PARAMETER Action
    Status (افتراضي) · On · Off
#>
param(
    [ValidateSet('Status', 'On', 'Off')][string]$Action = 'Status',
    [ValidateRange(1, 65535)][int]$Port = 443,
    [switch]$AcceptTerms     # موافقة المالك على شروط Let's Encrypt بلا سؤال
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
. "$PSScriptRoot\_dms-common.ps1"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "🔴 شغّل PowerShell بصلاحيات المسؤول (Run as Administrator)." -ForegroundColor Red; exit 1 }
$file = 'C:\DMS\api\appsettings.Production.json'; $rule = 'DMS-LAN-HTTPS'; $certDir = 'C:\DMS\data\cert'
$dms = Get-DmsConfig
if (-not $dms) { Write-Host '🔴 النظام غير مثبَّت على هذا الجهاز.' -ForegroundColor Red; exit 1 }

function Get-LanIp { @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | ForEach-Object { $_.IPv4Address.IPAddress }) }
# يتّصل كما يتّصل متصفّح: بالعنوان الداخليّ وباسم الدومين، **والشهادة تُفحص فعلاً**.
function Test-Lan([int]$OnPort) {
    foreach ($ip in @(Get-LanIp) + '127.0.0.1') {
        $tcp = New-Object Net.Sockets.TcpClient
        try {
            $tcp.Connect($ip, $OnPort)
            $ssl = New-Object Net.Security.SslStream $tcp.GetStream()
            $ssl.AuthenticateAsClient($dms.Domain, $null, [Security.Authentication.SslProtocols]::Tls12, $false)
            return @{ Ok = $true; Until = [DateTime]::Parse($ssl.RemoteCertificate.GetExpirationDateString()) }
        } catch { $why = $_.Exception.GetBaseException().Message } finally { $tcp.Close() }
    }
    @{ Ok = $false; Why = $why }
}
function Save-Lan($Section) {
    $raw = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    if ($raw.PSObject.Properties['Lan']) { $raw.PSObject.Properties.Remove('Lan') }
    if ($Section) { $raw | Add-Member -NotePropertyName Lan -NotePropertyValue $Section }
    # يُكتب في الملفّ نفسه فتبقى صلاحياته، ونسخةٌ منه في الذاكرة للرجوع.
    [IO.File]::WriteAllText($file, ($raw | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
}
function Restart-Dms {
    Restart-Service DmsApi -Force
    foreach ($i in 1..40) { try { $null = Invoke-RestMethod "http://localhost:$($dms.ApiPort)/api/system/status" -TimeoutSec 5; return $true } catch { Start-Sleep 2 } }
    $false
}
$now = $dms.Raw.Lan

if ($Action -eq 'Status') {
    if (-not $now.Enabled) { Write-Host "الدخول المباشر متوقّف. للتشغيل:  .\15-lan-access.ps1 -Action On"; exit 0 }
    $t = Test-Lan $now.Port
    if ($t.Ok) { Write-Host "✔ يعمل على المنفذ $($now.Port) — الشهادة حتى $($t.Until.ToString('yyyy-MM-dd')) وتتجدّد وحدها." -ForegroundColor Green }
    else { Write-Host "🔴 لا يعمل: $($t.Why)`n   السبب بالتفصيل في النظام: «التحكم بالوصول» ⟵ «الدخول المباشر»." -ForegroundColor Red }
    exit 0
}
$before = [IO.File]::ReadAllText($file)
if ($Action -eq 'Off') {
    Save-Lan $null
    Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $null = Restart-Dms
    Write-Host "✔ أُوقف. احذف سطر $($dms.Domain) من الراوتر — وإلا بقي المكتب يطلب السيرفر مباشرةً فلا يجده." -ForegroundColor Yellow
    exit 0
}

# ───────── On ─────────
if ($now.Enabled -and $now.Port -eq $Port) { Write-Host 'ℹ يعمل من قبل — يُعاد فحصه.' }
elseif (-not (Test-DmsPortFree $Port)) {
    $who = (Get-Process -Id @(Get-NetTCPConnection -State Listen -LocalPort $Port)[0].OwningProcess -ErrorAction SilentlyContinue).ProcessName
    Write-Host "🔴 المنفذ $Port مشغول ($who). المتصفّح يطلب 443 وحده، فأوقف ما يشغله أوّلاً. لم يتغيّر شيء." -ForegroundColor Red; exit 1
}
if (-not $AcceptTerms) {
    Write-Host "الشهادة من Let's Encrypt (مجانية). شروطها: https://letsencrypt.org/repository/" -ForegroundColor Cyan
    Write-Host "⚠️ واسم الدومين يُنشر في سجلّ الشهادات العامّ (كأيّ موقع)." -ForegroundColor Yellow
    if ((Read-Host 'هل توافق على شروط Let''s Encrypt؟ (y/n)') -notmatch '^[yY]') { Write-Host 'أُلغي — لم يتغيّر شيء.'; exit 1 }
}
New-Item -ItemType Directory -Force $certDir | Out-Null
Save-Lan ([pscustomobject]@{ Enabled = $true; Port = $Port; WebRoot = 'C:\DMS\app'; CertDir = $certDir })
Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue | Remove-NetFirewallRule
# 🔐 شبكة المكتب وحدها — لا الإنترنت.
New-NetFirewallRule -Name $rule -DisplayName 'DMS — الدخول من شبكة المكتب' -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Action Allow | Out-Null
if (-not (Restart-Dms)) {
    [IO.File]::WriteAllText($file, $before, (New-Object Text.UTF8Encoding $false))
    Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $back = Restart-Dms
    Write-Host "🔴 لم يردّ النظام بعد التشغيل — أُعيد الإعداد كما كان. (يعمل الآن: $back)" -ForegroundColor Red; exit 1
}
Write-Host '✔ النظام يعمل. بانتظار صدور الشهادة (حتى 3 دقائق)...' -ForegroundColor Green
$t = $null
foreach ($i in 1..60) { $t = Test-Lan $Port; if ($t.Ok) { break }; Start-Sleep 3 }
if (-not $t.Ok) {
    Write-Host "🔴 لم تصدر الشهادة بعد: $($t.Why)" -ForegroundColor Red
    Write-Host "   السبب في النظام: «التحكم بالوصول» ⟵ «الدخول المباشر». والأشيع: بوابة Cloudflare Access تحجب /.well-known/acme-challenge" -ForegroundColor Yellow
    Write-Host "   يُعيد النظام المحاولة وحده كل 6 ساعات، والدخول عبر الإنترنت لم يتأثّر. 🔴 ولا تغيّر الراوتر قبل أن تصدر." -ForegroundColor Yellow
    exit 1
}
$ip = @(Get-LanIp)[0]
Write-Host "`n✅ السيرفر جاهز. الشهادة حتى $($t.Until.ToString('yyyy-MM-dd')) وتتجدّد وحدها." -ForegroundColor Green
Write-Host @"

الباقي في الراوتر (مرّةً واحدة):
  1) احجز العنوان $ip لهذا السيرفر   (DHCP Reservation / Address Reservation)
  2) اجعل الاسم $($dms.Domain) يشير إلى $ip   (Local DNS / Static DNS / Host mapping)
     ⚠️ ليست كلّ الراوترات تدعمه. والبديل لحاسبةٍ مكتبية ثابتة — سطرٌ في ملفّ hosts عليها:
        $ip  $($dms.Domain)
  3) على حاسبةٍ في المكتب:  nslookup $($dms.Domain)   ⟵ يجب أن يعيد $ip
"@ -ForegroundColor Cyan
exit 0
