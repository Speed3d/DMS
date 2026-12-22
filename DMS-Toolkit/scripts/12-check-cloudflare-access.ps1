<#
.SYNOPSIS
    12-check-cloudflare-access.ps1 - يفحص بوابة Cloudflare Access من الإنترنت (ADR-071). قراءةٌ فقط، ولا يحتاج صلاحية مدير.
.DESCRIPTION
    شغّله من أيّ حاسبةٍ **خارج شبكة المكتب** (أو على إنترنت الهاتف): إن استُثني عنوان المكتب من البوابة فلن تظهر من داخله.
    1. الصفحة الرئيسية و/api/system/status خلف البوابة (تحويلٌ إلى cloudflareaccess.com).
    2. 🔴 صفحة التحقق من الختم /v/* و/api/verify **مفتوحتان** — وإلا تعطّل مسح الباركود عند الجهات الخارجية.
    وبـ -ExpectOff يفحص العكس: أن البوابة متوقّفة وكلُّ شيءٍ يصل النظام.
#>
param([string]$Domain = "dms.denland.net", [switch]$ExpectOff, [string]$BaseUrl = "https://$Domain")   # BaseUrl للاختبار

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$fail = 0

# يعيد: Gate (بوابة Access) · App (وصل النظام أو صفحته) · Down
function Probe([string]$Path, [string]$Method = 'GET', [string]$Body = '') {
    $r = [Net.HttpWebRequest]::Create("$BaseUrl$Path")
    $r.Method = $Method; $r.AllowAutoRedirect = $false; $r.Timeout = 20000; $r.UserAgent = 'DMS-Toolkit'
    try {
        if ($Body) { $b = [Text.Encoding]::UTF8.GetBytes($Body); $r.ContentType = 'application/json'; $s = $r.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close() }
        $resp = $r.GetResponse()
    } catch [Net.WebException] { $resp = $_.Exception.Response; if (-not $resp) { return @{ Kind = 'Down'; Info = $_.Exception.Message } } }
    $code = [int]$resp.StatusCode; $loc = "$($resp.Headers['Location'])"; $resp.Close()
    if ($loc -match 'cloudflareaccess\.com' -or $loc -match '/cdn-cgi/access/') { return @{ Kind = 'Gate'; Info = "HTTP $code" } }
    if ($code -in 502, 521, 522, 523, 530) { return @{ Kind = 'Down'; Info = "HTTP $code — النفق أو الخادم متوقّف" } }
    if ($code -eq 403 -and "$($resp.Headers['Cf-Access-Domain'])$($resp.Headers['Www-Authenticate'])" -match 'access') { return @{ Kind = 'Gate'; Info = "HTTP $code" } }
    return @{ Kind = 'App'; Info = "HTTP $code" }
}
function Check([string]$Label, $Result, [string]$Expected, [string]$Hint) {
    if ($Result.Kind -eq $Expected) { Write-Host "  ✔ $Label ($($Result.Info))" -ForegroundColor Green }
    else { $script:fail++; Write-Host "  🔴 $Label — النتيجة $($Result.Kind) ($($Result.Info)) والمتوقّع $Expected" -ForegroundColor Red; Write-Host "     $Hint" -ForegroundColor Yellow }
}

$gate = if ($ExpectOff) { 'App' } else { 'Gate' }
Write-Host "فحص $BaseUrl — $(if ($ExpectOff) { 'البوابة متوقّفة' } else { 'البوابة تعمل' })" -ForegroundColor Cyan
Check 'الصفحة الرئيسية'        (Probe '/')                  $gate 'إن كنت داخل المكتب وعنوانه مستثنى فأعِد الفحص من إنترنت الهاتف.'
Check 'واجهة النظام /api'      (Probe '/api/system/status') $gate 'التطبيق يجب أن يشمل الدومين كلّه بلا مسار.'
Check 'صفحة التحقق /v/'        (Probe '/v/AAAAAAAAAAAAAAAAAAAAAA') 'App' '🔴 الباركود معطّل عند الجهات الخارجية! أضف تطبيق المسار v/* بسياسة Bypass — Everyone.'
Check 'فحص الختم /api/verify'  (Probe '/api/verify' 'POST' '{"qrContent":"DMS1|check"}') 'App' '🔴 أضف المسار api/verify إلى التطبيق المستثنى نفسه.'

if ($fail) { Write-Host "`n🔴 $fail فحصٌ فشل." -ForegroundColor Red; exit 1 }
Write-Host "`n✅ كلُّ شيءٍ كما يجب." -ForegroundColor Green
