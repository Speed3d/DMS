<#
.SYNOPSIS
    setup-rehearsal.ps1 - بروفة دورة الحياة عبر Setup.exe نفسه على حاسبة التطوير (ADR-073): تثبيت · تحديثٌ يفشل · تحديث · إزالة · إعادة تثبيت.
.DESCRIPTION
    السكربتات هي الحقيقية بتبديل المسار C:\DMS وحده. ويُستبدل ما يحتاج صلاحية مدير أو يمسّ الجهاز: «الخدمة» عمليةٌ عادية، وIIS خادمُ
    ملفاتٍ صغير، والصلاحيات والجدار الناريّ بلا أثر. وSQL Server والبرنامج والقاعدة والحزم حقيقيةٌ كلُّها.
    🔴 لا تُمسّ عمليةٌ ولا قاعدةٌ ولا خدمةٌ غير ما تصنعه البروفة (قاعدة DmsSetup_Rehearsal ومجلد C:\temp\dms-rehearsal).
#>
param([Parameter(Mandatory)][string]$NewPackage, [Parameter(Mandatory)][string]$OldPackage, [string]$OldE2E = '', [string]$KeepExe = '')
[Console]::OutputEncoding = [Text.Encoding]::UTF8; $ErrorActionPreference = 'Stop'
$top = 'C:\temp\dms-rehearsal'; $R = "$top\DMS"; $db = 'DmsSetup_Rehearsal'; $scripts = "$PSScriptRoot\..\scripts"
$iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
$cs = "Server=.;Database=$db;Integrated Security=true;TrustServerCertificate=True"; $master = 'Server=.;Database=master;Integrated Security=true;TrustServerCertificate=True'
function Q($sql, $c = $cs) { [Data.SqlClient.SqlConnection]::ClearAllPools(); $n = New-Object Data.SqlClient.SqlConnection $c; $n.Open(); try { $m = $n.CreateCommand(); $m.CommandTimeout = 60; $m.CommandText = $sql; $m.ExecuteScalar() } finally { $n.Close() } }
$script:fail = 0; $script:pass = 0
function T($l, $c) { if ($c) { $script:pass++; Write-Host "  [نجح] $l" -ForegroundColor Green } else { $script:fail++; Write-Host "  [فشل] $l" -ForegroundColor Red } }
function Kill-One($f) { if (Test-Path $f) { $i = [int](Get-Content $f); if ($i) { Stop-Process -Id $i -Force -ErrorAction SilentlyContinue }; Remove-Item $f } }
function Clear-All {
    Kill-One "$top\api.pid"; Kill-One "$top\web.pid"; Start-Sleep 1
    $null = Q "IF DB_ID('$db') IS NOT NULL BEGIN ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$db] END" $master
    if (Test-Path $top) { Remove-Item -LiteralPath $top -Recurse -Force }
}
if (Test-Path 'C:\DMS\api') { throw 'على هذا الجهاز تثبيتٌ حقيقيّ — البروفة لحاسبة التطوير وحدها.' }

$stubs = @'
$__t = 'TOP'; $__r = 'ROOT'
function Stop-One($f) { if (Test-Path $f) { $i = [int](Get-Content $f); if ($i) { Microsoft.PowerShell.Management\Stop-Process -Id $i -Force -ErrorAction SilentlyContinue; Start-Sleep 1 }; Remove-Item $f } }
function Get-Service { [CmdletBinding()] param([string[]]$Name)
    if (-not $Name) { return Microsoft.PowerShell.Management\Get-Service }
    foreach ($n in $Name) { if ($n -eq 'DmsApi') { if (Test-Path "$__t\svc") { [pscustomobject]@{ Name = 'DmsApi'; Status = 'Running'; StartType = 'Automatic' } } } elseif ($n -eq 'W3SVC') { [pscustomobject]@{ Name = 'W3SVC'; Status = 'Running'; StartType = 'Automatic' } } } }
function Stop-Service { [CmdletBinding()] param($Name, [switch]$Force) Stop-One "$__t\api.pid" }
function Start-Service { [CmdletBinding()] param($Name) if ($Name -ne 'DmsApi') { throw "خدمة غير متوقّعة: $Name" }
    $env:ASPNETCORE_ENVIRONMENT = 'Production'
    $p = Start-Process "$__r\api\Dms.Api.exe" -WorkingDirectory "$__r\api" -WindowStyle Hidden -PassThru; Set-Content "$__t\api.pid" $p.Id
    if (Test-Path "$__r\api\die-after-migrating.txt") { for ($i = 0; $i -lt 60 -and (Get-DmsSchema 'MASTER' 'DB') -notlike 'WANT/*'; $i++) { Start-Sleep -Milliseconds 300 }; Stop-One "$__t\api.pid" } }
function Restart-Service { [CmdletBinding()] param($Name, [switch]$Force) Stop-Service $Name; Start-Service $Name }
function sc.exe { if ($args[0] -eq 'create') { Set-Content "$__t\svc" 1 } elseif ($args[0] -eq 'delete') { Remove-Item "$__t\svc" -ErrorAction SilentlyContinue }; $global:LASTEXITCODE = 0 }
function Set-ItemProperty { }
function Get-Process { }
function Import-Module { }
function Get-Website { param($Name) if ($Name -eq 'DmsApp' -and (Test-Path "$__t\web.port")) { [pscustomobject]@{ Name = 'DmsApp'; State = 'Started'; serverAutoStart = $true } } }
function New-Website { param($Name, $Port, $PhysicalPath, [switch]$Force) Set-Content "$__t\web.port" $Port; $p = Start-Process python -ArgumentList '-m', 'http.server', $Port, '--bind', '127.0.0.1', '--directory', $PhysicalPath -WindowStyle Hidden -PassThru; Set-Content "$__t\web.pid" $p.Id; Start-Sleep 2 }
function Remove-Website { param($Name) Stop-One "$__t\web.pid"; Remove-Item "$__t\web.port" -ErrorAction SilentlyContinue }
function Start-Website { }
function Stop-Website { }
function Get-WebBinding { if (Test-Path "$__t\web.port") { [pscustomobject]@{ bindingInformation = "*:$(Get-Content "$__t\web.port"):" } } }
function Get-NetFirewallRule { if (Test-Path "$__t\fw") { Set-Content "$__t\fw.found" 1; [pscustomobject]@{ Name = 'x' } } }
function Remove-NetFirewallRule { param([Parameter(ValueFromPipeline)]$InputObject) process { Remove-Item "$__t\fw" -ErrorAction SilentlyContinue } }
function New-NetFirewallRule { param($Name, $DisplayName, $Direction, $Protocol, $LocalPort, $RemoteAddress, $Action) Set-Content "$__t\fw" "$LocalPort/$RemoteAddress/$Action" }
function Get-EventLog { }
function icacls { $global:LASTEXITCODE = 0 }
function icacls.exe { $global:LASTEXITCODE = 0 }
function sqlcmd { $q = "$args"; $global:LASTEXITCODE = 0; if ($q -match 'CREATE LOGIN') { } elseif ($q -match 'IS_SRVROLEMEMBER') { '1' } else { & (Get-Command sqlcmd -CommandType Application | Select-Object -First 1) @args } }
'@.Replace('TOP', $top).Replace('ROOT', $R).Replace('MASTER', $master).Replace("'DB'", "'$db'")

function Build-Setup($Package, $Version) {
    $s = "$top\scripts-$Version"; New-Item -ItemType Directory -Force $s, "$top\out" | Out-Null
    foreach ($f in Get-ChildItem $scripts -Filter *.ps1) {
        $x = [IO.File]::ReadAllText($f.FullName).Replace('C:\DMS', $R).Replace('if (-not $isAdmin) {', 'if ($false) {').Replace('Wait-Api 180', 'Wait-Api 25')
        # البدائل بعد المعاملات مباشرةً، وبعد الملف المشترك (تستعمل دوالّه).
        if ($f.Name -notlike '_*') { $m = [regex]::Match($x, '(?m)^\[Console\]::OutputEncoding.*$'); if ($m.Success) { $x = $x.Insert($m.Index + $m.Length - 1, "`r`n. `"`$PSScriptRoot\_dms-common.ps1`"`r`n. `"`$PSScriptRoot\_stubs.ps1`"") } }
        # 🔴 لا تُطلب شهادةٌ حقيقية لدومين المالك من حاسبة التطوير أبداً.
        if ($f.Name -like '15-*') { $n = $x.Length; $x = $x.Replace('CertDir = $certDir }', "CertDir = `$certDir; AcmeDirectory = 'http://localhost:1/none' }").Replace('1..60', '1..3'); if ($x.Length -eq $n -or $x -notmatch 'localhost:1/none') { throw 'لم يُعزل طلب الشهادة' } }
        if ($f.Name -like '11-*') { $x = "Write-Output 'ACL=secured'; exit 0" }
        [IO.File]::WriteAllText("$s\$($f.Name)", $x, (New-Object Text.UTF8Encoding $true))
    }
    [IO.File]::WriteAllText("$s\_stubs.ps1", $stubs.Replace('WANT', "$want"), (New-Object Text.UTF8Encoding $true))
    # الملف المشترك الذي يُستخرج للفحص يحمل البدائل معه.
    $iss = [IO.File]::ReadAllText("$PSScriptRoot\..\setup\dms-setup.iss").Replace("ExtractTemporaryFile('dms-setup.ps1');", "ExtractTemporaryFile('dms-setup.ps1'); ExtractTemporaryFile('_stubs.ps1');").Replace('[Files]', "[Files]`r`nSource: `"{#ScriptsDir}\_stubs.ps1`"; DestDir: `"{app}`"; Flags: ignoreversion`r`nSource: `"{#ScriptsDir}\_stubs.ps1`"; Flags: dontcopy").Replace('DmsDb', $db)
    [IO.File]::WriteAllText("$s\t.iss", $iss, (New-Object Text.UTF8Encoding $true))
    & $iscc /Q "/DAppVersion=$Version" "/DPackageDir=$Package" "/DScriptsDir=$s" "/DOutDir=$top\out" "/DPrivileges=lowest" "/DSetupRoot=$R\setup" "$s\t.iss" | Out-Host
    if ($LASTEXITCODE) { throw 'فشل بناء المثبّت' }
    "$top\out\DMS-Setup-$Version.exe"
}
function Run($Exe) { $p = Start-Process $Exe -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru; $null = $p.Handle; $p.WaitForExit(); $p.ExitCode }   # لا -Wait: ينتظر الأحفاد ومنهم «الخدمة»
function LastLog { $f = Get-ChildItem "$R\setup\logs" -Filter *.log | Sort-Object LastWriteTime | Select-Object -Last 1; if ($f) { [IO.File]::ReadAllText($f.FullName) } }
function Cfg { [IO.File]::ReadAllText("$R\api\appsettings.Production.json") | ConvertFrom-Json }
function Ver { (Get-Item "$R\api\Dms.Api.dll").VersionInfo.ProductVersion.Split('+')[0] }
function Login($p) { try { (Invoke-RestMethod "$base/auth/login" -Method Post -ContentType 'application/json' -Body (@{ username = 'admin'; password = $p } | ConvertTo-Json) -TimeoutSec 20).accessToken } catch { $null } }
function Schema { Q 'SELECT COUNT(*) FROM __EFMigrationsHistory' }

try {
    Clear-All; New-Item -ItemType Directory -Force $top, "$top\bad" | Out-Null
    $want = 999
    Write-Host "`n=== ١) تثبيتٌ من الصفر (الإصدار القديم) ===" -ForegroundColor Cyan
    $old = Build-Setup $OldPackage '0.18.1'
    $code = Run $old; T "انتهى بنجاح ($code)" ($code -eq 0)
    if ($code) { Write-Host (LastLog); throw 'لم يُثبَّت' }
    $c = Cfg; $base = "$($c.Urls)/api"; $web = Get-Content "$top\web.port"; $seed = $c.Seed.AdminPassword
    T "منفذٌ مشغول (80) ⟵ اقترح غيره: $web" ([int]$web -ne 80 -and (Invoke-WebRequest "http://127.0.0.1:$web/index.html" -UseBasicParsing).StatusCode -eq 200)
    T 'القاعدة أُنشئت بالاسم المطلوب' ((Schema) -eq 35)
    T 'الدخول بالكلمة الأولى' ([bool](Login $seed))
    T '🔐 والكلمة ليست في السجلّ' (-not (LastLog).Contains($seed))
    if ($OldE2E) {
        & "$OldE2E\bootstrap-e2e.ps1" -AdminPwd $seed -Base $base *>&1 | Out-Null
        $e = & "$OldE2E\numbering-e2e.ps1" -AdminPwd $seed -Base $base -Db $cs *>&1 | Select-Object -Last 1; T "بياناتٌ حقيقية بالنسخة القديمة ($("$e".Trim('= ')))" ("$e" -match 'فشل 0')
    }
    $books = Q 'SELECT COUNT(*) FROM OutgoingBooks'

    Write-Host "`n=== ٢) تحديثٌ يفشل بعد أن غيّر القاعدة ===" -ForegroundColor Cyan
    Copy-Item "$NewPackage\dms-app.zip", "$NewPackage\dms-api.zip" "$top\bad"
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $z = [IO.Compression.ZipFile]::Open("$top\bad\dms-api.zip", 'Update'); $null = $z.CreateEntry('die-after-migrating.txt').Open().Close(); $z.Dispose()
    $z = [IO.Compression.ZipFile]::OpenRead("$NewPackage\dms-api.zip"); $z.Dispose(); $want = 37
    $bad = Build-Setup "$top\bad" '9.9.9'
    $code = Run $bad; $log = LastLog
    T "🔴 أعلن الفشل ($code)" ($code -eq 10)
    T 'النسخة الجديدة كانت قد غيّرت القاعدة فعلاً — والقاعدة رجعت' (($log -match 'رجعت قاعدة البيانات أيضاً') -and (Schema) -eq 35)
    if (-not ($log -match 'رجعت قاعدة')) { Write-Host $log }
    T 'والملفات رجعت' ((Ver) -eq '0.18.1')
    T 'والنظام يعمل ببياناته' ([bool](Login $seed) -and (Q 'SELECT COUNT(*) FROM OutgoingBooks') -eq $books)

    Write-Host "`n=== ٣) التحديث الحقيقيّ ===" -ForegroundColor Cyan
    Remove-Item "$R\api\die-after-migrating.txt" -ErrorAction SilentlyContinue
    $ver = ([IO.File]::ReadAllText("$PSScriptRoot\..\..\VERSION")).Trim()
    $new = Build-Setup $NewPackage $ver
    if ($KeepExe) { Copy-Item $new $KeepExe -Force }
    $before = [IO.File]::ReadAllText("$R\api\appsettings.Production.json")
    $sw = [Diagnostics.Stopwatch]::StartNew(); $code = Run $new; T "انتهى بنجاح ($code) في $([int]$sw.Elapsed.TotalSeconds) ث" ($code -eq 0)
    if ($code) { Write-Host (LastLog) }
    T "الإصدار $ver" ((Ver) -eq $ver); T '37 مهاجرة' ((Schema) -eq 37)
    T 'الأسرار كما هي حرفياً' ([IO.File]::ReadAllText("$R\api\appsettings.Production.json") -eq $before)
    T 'والبيانات' ((Q 'SELECT COUNT(*) FROM OutgoingBooks') -eq $books -and [bool](Login $seed))
    T 'الواجهة الجديدة برقم بنائها' ((Invoke-WebRequest "http://127.0.0.1:$web/index.html" -UseBasicParsing).Content -match 'flutter_bootstrap\.js\?v=\d+')

    Write-Host "`n=== ٤) الإزالة تُبقي البيانات ===" -ForegroundColor Cyan
    $null = New-Item -ItemType Directory -Force "$R\data\storage"; Set-Content "$R\data\storage\مرفق.txt" 'x'
    $u = Get-ChildItem "$R\setup" -Filter 'unins*.exe' | Select-Object -First 1; $p = Start-Process $u.FullName -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES' -PassThru; $p.WaitForExit(); for ($i = 0; $i -lt 30 -and (Get-Process -Name '_unins*' -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }; Start-Sleep 2
    T 'البرنامج أُزيل' (-not (Test-Path "$R\api\Dms.Api.exe") -and -not (Test-Path "$top\svc") -and -not (Test-Path "$top\web.port"))
    T '🔴 والأسرار والمرفقات والقاعدة باقية' ((Test-Path "$R\data\appsettings.Production.json.kept") -and (Test-Path "$R\data\storage\مرفق.txt") -and (Q 'SELECT COUNT(*) FROM OutgoingBooks') -eq $books)

    Write-Host "`n=== ٥) إعادة التثبيت ===" -ForegroundColor Cyan
    $code = Run $new; T "انتهى بنجاح ($code)" ($code -eq 0)
    if ($code) { Write-Host (LastLog) }
    T '🔴 مفاتيح الختم نفسها — فالكتب المطبوعة تبقى صحيحة' ((Cfg).QrSigning.PrivateKeyBase64 -eq $c.QrSigning.PrivateKeyBase64)
    T 'والمستخدمون والكتب' ([bool](Login $seed) -and (Q 'SELECT COUNT(*) FROM OutgoingBooks') -eq $books)

    Write-Host "`n=== الدخول من شبكة المكتب ===" -ForegroundColor Cyan
    $lan = "$top\scripts-$ver\15-lan-access.ps1"; $clean = Cfg
    function Lan15 { $script:o15 = powershell -NoProfile -ExecutionPolicy Bypass -File $lan @args 2>&1 | Out-String; $LASTEXITCODE }
    T 'الحالة: متوقّف' ((Lan15 -Action Status) -eq 0 -and $o15 -match 'متوقّف')
    T 'منفذٌ مشغول ⟵ لا يتغيّر شيء' ((Lan15 -Action On -Port ([int]$web) -AcceptTerms) -eq 1 -and $o15 -match 'مشغول' -and -not (Cfg).Lan)
    $code = Lan15 -Action On -Port 8499 -AcceptTerms
    T "🔴 لم تصدر الشهادة ⟵ يقول ذلك، والنظام يعمل ($code)" ($code -eq 1 -and $o15 -match 'لا تغيّر الراوتر' -and [bool](Login $seed))
    T '🔐 الجدار الناريّ لشبكة المكتب وحدها' ((Get-Content "$top\fw") -eq '8499/LocalSubnet/Allow')
    $c2 = Cfg; T 'وبقيّة الإعداد كما هي' ($c2.Lan.Enabled -and $c2.Jwt.SigningKey -eq $clean.Jwt.SigningKey -and $c2.QrSigning.PrivateKeyBase64 -eq $clean.QrSigning.PrivateKeyBase64 -and $c2.ConnectionStrings.Default -eq $clean.ConnectionStrings.Default)
    T 'الإيقاف يزيلها' ((Lan15 -Action Off) -eq 0 -and -not (Cfg).Lan -and -not (Test-Path "$top\fw") -and [bool](Login $seed))

    Write-Host "`n=== ٦) ما يُرفض قبل أن يُلمس شيء ===" -ForegroundColor Cyan
    $eng = "$top\scripts-$ver\dms-setup.ps1"
    $o = powershell -NoProfile -ExecutionPolicy Bypass -File $eng -Mode Install -PackageDir $NewPackage 2>&1 | Out-String; T 'تثبيتٌ فوق نظامٍ قائم' ($LASTEXITCODE -eq 1 -and $o -match 'استعمل التحديث')
    Kill-One "$top\api.pid"; Start-Sleep 3; Rename-Item "$R\api" 'api-x'
    $o = powershell -NoProfile -ExecutionPolicy Bypass -File $eng -Mode Install -PackageDir $NewPackage -DbName $db -SkipTunnel 2>&1 | Out-String; T '🔴 قاعدةٌ قائمة بلا أسرارها' ($LASTEXITCODE -eq 1 -and $o -match 'لن تُمسّ' -and -not (Test-Path "$R\api"))
    $o = powershell -NoProfile -ExecutionPolicy Bypass -File $eng -Mode Install -PackageDir $NewPackage -DbName 'DmsSetup_Other' -WebPort 80 -ApiPort ([int]$web) -SkipTunnel 2>&1 | Out-String; T 'منفذٌ مشغول' ($LASTEXITCODE -eq 1 -and $o -match 'مشغول' -and -not (Test-Path "$R\api"))
}
catch { T "توقّف: $($_.Exception.Message) @ $($_.InvocationInfo.ScriptLineNumber)" $false; "القاعدة في الإعداد: $((Cfg).ConnectionStrings.Default)"; LastLog }
finally { Clear-All; Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like '{7E0B6E51*' } | Remove-Item -ErrorAction SilentlyContinue
    Remove-Item "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\DMS" -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "`n══════ النتيجة: $($script:pass) نجح · $($script:fail) فشل ══════"
if ($script:fail) { exit 1 }
