param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_Net;Integrated Security=true;TrustServerCertificate=True',
      [string]$ApiDll='', [int]$Port=5099, [int]$LanPort=8499)
# عنوان المكتب المتغيّر والدخول المباشر من شبكته (ADR-073). يشغّل خادماً ثانياً **ببيئة الإنتاج** على القاعدة نفسها:
# إعادة التوجيه إلى HTTPS والمنفذ المشغول لا يظهران في بيئة التطوير. وله ملفّ حالةٍ خاصّ فلا يمسّ خادم التشغيل الجامع.
$ErrorActionPreference='Stop'; $pass=0; $fail=0
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
if(-not $ApiDll){ $ApiDll="$PSScriptRoot\..\Dms.Api\bin\Debug\net10.0\Dms.Api.dll" }
$openssl=@('C:\Program Files\Git\usr\bin\openssl.exe','C:\Program Files\Git\mingw64\bin\openssl.exe','C:\Program Files\Git\ucrt64\bin\openssl.exe',"$env:OPENSSL_EXE") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if(-not $openssl){ $openssl=(Get-Command openssl -ErrorAction SilentlyContinue).Source }
$hostName='dms.example.test'; $w=Join-Path $env:TEMP "dms-lan-$([guid]::NewGuid().ToString('N').Substring(0,8))"
$null=New-Item -ItemType Directory -Force "$w\web\canvaskit","$w\cert","$w\data\storage","$w\backups"
$B2="http://localhost:$Port/api"; $curl="$env:SystemRoot\System32\curl.exe"
function Api($m,$u,$b,$t,$c,$ip){ $h=@{}; if($ip){$h."X-Forwarded-For"="$ip"}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}
  $p=@{Uri="$B2$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8";MaximumRedirection=0}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; if($r.Content){try{$j=$r.Content|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}} }
# طلبٌ كما يرسله متصفّحٌ في المكتب: الدومين نفسه، وعنوانه من الراوتر، والشهادة تُفحص.
$myIp=@([Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq 'InterNetwork' })[0].ToString()
function Lan($path,$extra=@(),$via='127.0.0.1'){ $ErrorActionPreference='Continue'
  $o=& $curl -s -i --max-time 10 --ssl-no-revoke --cacert "$w\ca.pem" --resolve "${hostName}:${LanPort}:$via" @extra "https://${hostName}:$LanPort$path" 2>$null
  $txt=$o -join "`n"; @{S=if($txt -match '^HTTP/\S+ (\d+)'){[int]$Matches[1]}else{0};T=$txt;X=$LASTEXITCODE} }
$script:srv=$null; $script:trace=$null
function Stop-Srv { if($script:srv -and -not $script:srv.HasExited){ $script:srv.Kill(); $script:srv.WaitForExit() } }
function Start-Srv { Stop-Srv; $script:srv=Start-Process dotnet -ArgumentList "`"$ApiDll`"" -WindowStyle Hidden -PassThru -RedirectStandardError "$w\err.log" -RedirectStandardOutput "$w\out.log"
  for($i=0;$i -lt 40;$i++){ if($script:srv.HasExited){ return $false }; try{ $null=Invoke-WebRequest "$B2/system/status" -UseBasicParsing -TimeoutSec 2 -MaximumRedirection 0; return $true }catch{ if($_.Exception.Response){ return $true }; Start-Sleep -Milliseconds 500 } }; $false }
# «الإنترنت» الذي يجيب عن العنوان — يقرؤه من ملفّ فيتغيّر أثناء العمل. وملفٌّ فارغ = انقطاع.
$tracePort=$Port+1
$traceJob={ param($p,$f) $l=New-Object Net.HttpListener; $l.Prefixes.Add("http://localhost:$p/"); $l.Start()
  while($true){ $c=$l.GetContext(); if($c.Request.Url.AbsolutePath -eq '/quit'){ $c.Response.Close(); $l.Stop(); return }; $ip=[IO.File]::ReadAllText($f).Trim(); if(-not $ip){ $c.Response.StatusCode=500 } else { $b=[Text.Encoding]::ASCII.GetBytes("fl=1`nip=$ip`nts=1`n"); $c.Response.OutputStream.Write($b,0,$b.Length) }; $c.Response.Close() } }
$saved=@{}; $vars=@{}
try{
  Write-Host "`n=== إعداد ===" -ForegroundColor Cyan
  Push-Location $w; $ErrorActionPreference='Continue'
  & $openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30 -subj "//CN=DMS Test CA" 2>$null
  if(-not (Test-Path ca.pem)){ & $openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=DMS Test CA" 2>$null }
  & $openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout cert\lan-key.pem -out s.csr -subj "/CN=$hostName" 2>$null
  [IO.File]::WriteAllText("$w\ext.txt","subjectAltName=DNS:$hostName")
  & $openssl x509 -req -in s.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out leaf.pem -days 80 -extfile ext.txt 2>$null
  $ErrorActionPreference='Stop'; Pop-Location
  [IO.File]::WriteAllText("$w\cert\lan-cert.pem",[IO.File]::ReadAllText("$w\leaf.pem")+[IO.File]::ReadAllText("$w\ca.pem"))
  [IO.File]::WriteAllText("$w\web\index.html",'<html>DMS-WEB</html>'); [IO.File]::WriteAllText("$w\web\main.dart.js",'//js'); [IO.File]::WriteAllText("$w\web\web.config",'<secret/>'); [IO.File]::WriteAllText("$w\web\canvaskit\canvaskit.wasm",'x')
  $ipFile="$w\ip.txt"; [IO.File]::WriteAllText($ipFile,'5.6.7.8')
  $script:trace=[powershell]::Create().AddScript($traceJob).AddArgument($tracePort).AddArgument($ipFile); $null=$script:trace.BeginInvoke()
  $null=& dotnet $ApiDll generate-secrets --out "$w\p.json" --origins "https://$hostName"; $sec=Get-Content "$w\p.json" -Raw|ConvertFrom-Json
  $vars=@{ ASPNETCORE_ENVIRONMENT='Production'; ASPNETCORE_URLS=$null; Urls="http://localhost:$Port"; ConnectionStrings__Default="$Db;MultipleActiveResultSets=true"
    Jwt__SigningKey=$sec.Jwt.SigningKey; QrSigning__PrivateKeyBase64=$sec.QrSigning.PrivateKeyBase64; QrSigning__PublicKeyBase64=$sec.QrSigning.PublicKeyBase64; QrSigning__PublicBaseUrl="https://$hostName"
    AllowedOrigins="https://$hostName"; Storage__LocalRoot="$w\data\storage"; Backup__Dir="$w\backups"; SystemControl__StateFile="$w\state.json"
    Network__AddressProbeUrls="http://localhost:$tracePort/"; Network__OfficeCheckSeconds='1'
    Lan__Enabled='true'; Lan__Port="$LanPort"; Lan__WebRoot="$w\web"; Lan__CertDir="$w\cert"; Lan__AcmeDirectory="http://localhost:1/none" }
  foreach($k in $vars.Keys){ $saved[$k]=[Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k,$vars[$k]) }
  if(-not (Start-Srv)){ Bad "الخادم لم يقلع: $(Get-Content "$w\err.log" -Tail 5)"; throw 'لا خادم' }
  Ok 'الخادم يقلع ببيئة الإنتاج مع المنفذ المباشر'

  Write-Host "`n=== ١) الدخول المباشر: كالدومين تماماً ===" -ForegroundColor Cyan
  Expect "🔴 فحص السيرفر لنفسه لا يُحوَّل إلى HTTPS" (Api GET '/system/status').S 200
  $r=Lan '/'; Expect "الواجهة بشهادةٍ مقبولة" "$($r.S)/$($r.T -like '*DMS-WEB*')" '200/True'
  Expect "   ولا تُحفظ في المتصفّح" ($r.T -match '(?i)cache-control: no-cache') 'True'
  Expect "   وبترويسات الأمان" ($r.T -match '(?i)x-content-type-options: nosniff') 'True'
  Expect "main.dart.js لا يُحفظ" ((Lan '/main.dart.js?v=1').T -match '(?i)cache-control: no-cache') 'True'
  Expect "wasm بنوعه — وإلا صفحةٌ بيضاء" ((Lan '/canvaskit/canvaskit.wasm').T -match '(?i)content-type: application/wasm') 'True'
  Expect "🔐 web.config لا يُقرأ" (Lan '/web.config').S 404
  Expect "🔐 ولا خروجَ من المجلد" (Lan '/..%2fcert%2flan-key.pem' @('--path-as-is')).S 404
  Expect "الـAPI على العنوان نفسه" (Lan '/api/system/status').S 200
  Expect "صفحة الختم" ((Lan '/v/AAAAAAAAAAAAAAAAAAAAAA').T -like '*<html*') 'True'
  Expect "نقطةٌ محميّة بلا دخول" (Lan '/api/outgoing').S 401
  Expect "منفذ النفق لا يخدم الواجهة" (Api GET '/../').S 404
  $listen=@(Get-NetTCPConnection -State Listen -LocalPort $Port).LocalAddress | Sort-Object -Unique
  Expect "🔐 ومنفذ النفق يبقى لهذا الجهاز وحده" (@($listen | Where-Object { $_ -notin '127.0.0.1','::1' }).Count) 0

  Write-Host "`n=== ٢) عنوان المكتب يتغيّر ===" -ForegroundColor Cyan
  $login=Api POST '/auth/login' @{username='admin';password=$AdminPwd}; $t=$login.B.accessToken; if(-not $t){ Bad "دخول admin ($($login.S))"; throw 'لا دخول' }
  $cid=@((Api GET '/companies' $null $t).B)[0].companyId
  function SetNet($b,$ip){ Api PUT '/system/network' $b $t $null $ip }
  [IO.File]::WriteAllText($ipFile,''); $r=SetNet @{mode='Watch';entries=@();remoteUsers=@();autoOffice=$true}
  Expect "🔴 لا تفعيلَ بلا عنوانٍ معروف" "$($r.S)/$((Api GET '/system/network' $null $t).B.autoOffice)" '400/False'
  [IO.File]::WriteAllText($ipFile,'5.6.7.8'); $r=SetNet @{mode='Enforce';entries=@();remoteUsers=@();autoOffice=$true} '5.6.7.8'
  Expect "التفعيل مع «منع» من المكتب" "$($r.S)/$($r.B.officeAddresses)" '200/5.6.7.8'
  Expect "المكتب يدخل" (Api GET '/outgoing' $null $t $cid '5.6.7.8').S 200
  Expect "والخارج يُمنع" (Api GET '/outgoing' $null $t $cid '9.9.9.9').S 403
  $q=SetNet @{mode='Enforce';entries=@();remoteUsers=@()} '5.6.7.8'; Expect "عميلٌ أقدم لا يرسل الحقل ⟵ يبقى كما هو" $q.B.autoOffice 'True'
  [IO.File]::WriteAllText($ipFile,'9.9.9.9'); Start-Sleep 4
  Expect "🔴 تغيّر العنوان ⟵ المكتب يدخل بالجديد وحده" "$((Api GET '/outgoing' $null $t $cid '9.9.9.9').S)/$((Api GET '/outgoing' $null $t $cid '5.6.7.8').S)" '200/403'
  $n=@((Api GET '/notifications' $null $t $cid '9.9.9.9').B.items); if(-not $n){ $n=@((Api GET '/notifications' $null $t $cid '9.9.9.9').B) }
  Expect "ووصل الإشعار" (@($n | Where-Object { $_.title -like '*عنوان إنترنت المكتب*' }).Count -ge 1) 'True'
  [IO.File]::WriteAllText($ipFile,''); Start-Sleep 3
  Expect "🔴 انقطاع الفحص لا يُخرج المكتب" (Api GET '/outgoing' $null $t $cid '9.9.9.9').S 200
  [IO.File]::WriteAllText($ipFile,'9.9.9.9')
  $r=Lan '/api/outgoing' @('-H',"Authorization: Bearer $t",'-H',"X-Company-Id: $cid") $myIp; Expect "مَن في شبكة المكتب يدخل مباشرةً بعنوانه الداخليّ" $r.S 200
  Expect "   وبلا «المكتب» تُكتب العناوين بالاسم" (SetNet @{mode='Enforce';entries=@(@{value='7.7.7.7'},@{value='9.9.9.9'});remoteUsers=@();autoOffice=$false} '9.9.9.9').S 200
  $r=Lan '/api/outgoing' @('-H',"Authorization: Bearer $t",'-H',"X-Company-Id: $cid",'-H','X-Forwarded-For: 7.7.7.7') $myIp
  Expect "🔐 وترويسةٌ مزوَّرة من الشبكة الداخلية لا تُصدَّق" "$($r.S)/$($r.T -like "*$myIp*")" '403/True'
  $r=SetNet @{mode='Off';entries=@();remoteUsers=@();autoOffice=$false} '9.9.9.9'; Expect "الإيقاف يمحو العنوان" "$($r.B.autoOffice)/$(@($r.B.officeAddresses).Count)" 'False/0'
  $lan=(Api GET '/system/network' $null $t).B.lan; Expect "حالة الدخول المباشر في الشاشة" "$($lan.port)/$($lan.host)/$([bool]$lan.expiresAt)" "$LanPort/$hostName/True"

  Write-Host "`n=== ٣) ما يتعطّل هنا لا يُسقط النظام ===" -ForegroundColor Cyan
  Remove-Item "$w\cert\*"; $up=Start-Srv
  Expect "🔴 بلا شهادة: النظام يعمل، والمنفذ المباشر وحده يُرفض" "$up/$((Api GET '/system/status').S)/$((Lan '/').S)" 'True/200/0'
  $lg=(Api POST '/auth/login' @{username='admin';password=$AdminPwd}).B.accessToken; for($i=0;$i -lt 10 -and -not (Api GET '/system/network' $null $lg).B.lan.lastError;$i++){ Start-Sleep 1 }
  Expect "   والسبب معروضٌ للمالك" ([bool](Api GET '/system/network' $null $lg).B.lan.lastError) 'True'
  Stop-Srv; $busy=New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Any),$LanPort; $busy.ExclusiveAddressUse=$true; $busy.Start()
  try{ $up=Start-Srv; Expect "🔴 المنفذ مشغول ⟵ يقلع بدونه" "$up/$((Api GET '/system/status').S)" 'True/200' } finally { $busy.Stop() }
}
catch { Bad "توقّف: $($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" }
finally {
  Stop-Srv; if($script:trace){ try{ $null=Invoke-WebRequest "http://localhost:$tracePort/quit" -UseBasicParsing -TimeoutSec 3 }catch{} }
  foreach($k in $saved.Keys){ [Environment]::SetEnvironmentVariable($k,$saved[$k]) }
  Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
exit 0
