# ════════════════════════════════════════════════════════════════════════════════════════
#  يشغّل كل سكربتات E2E بالترتيب الإلزاميّ على خادمٍ وقاعدةٍ جديدين، ثم يوقف الخادم (ADR-065).
#  الاستعمال:  dotnet build Dms.sln   ثم   .\e2e\run-all.ps1 -DbName DmsE2E_<اسم جديد> [-Only bootstrap,review-fixes,security]
#  🔴 لا يعمل على DmsDb. والنسخ والتخزين والسجلات في Dms.Api\App_Data\<اسم القاعدة> (ADR-059).
# ════════════════════════════════════════════════════════════════════════════════════════
param([string]$Dll='',[int]$Port=5091,[Parameter(Mandatory=$true)][ValidatePattern('^DmsE2E_\w+$')][string]$DbName,[string]$Only='')
[Console]::OutputEncoding=[Text.Encoding]::UTF8
Add-Type -Name P -Namespace W -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
$null=[W.P]::SetThreadExecutionState([Convert]::ToUInt32('80000001',16))
$root=Split-Path $PSScriptRoot -Parent; if(-not $Dll){ $Dll="$root\Dms.Api\bin\Debug\net10.0\Dms.Api.dll" }; $e="$root\e2e"; $work="$root\Dms.Api\App_Data\$DbName"
New-Item -ItemType Directory -Force "$work\Backups","$work\storage","$work\flash" | Out-Null
$env:ConnectionStrings__Default="Server=.;Database=$DbName;Integrated Security=true;MultipleActiveResultSets=true;TrustServerCertificate=True"
$env:ASPNETCORE_URLS="http://localhost:$Port"; $env:ASPNETCORE_ENVIRONMENT='Development'
$env:SystemControl__StateFile="$work\state.json"; $env:Backup__Dir="$work\Backups"; $env:Storage__LocalRoot="$work\storage"; $env:Backup__TestDrives="$work\flash"
$srv=Start-Process dotnet -ArgumentList "`"$Dll`"" -WorkingDirectory (Split-Path $Dll) -PassThru -WindowStyle Hidden -RedirectStandardOutput "$work\server.log" -RedirectStandardError "$work\server.err"
$up=$false; foreach($i in 1..60){ if($srv.HasExited){ break }; try{ $null=Invoke-RestMethod "http://localhost:$Port/api/system/status" -TimeoutSec 3; $up=$true; break }catch{ Start-Sleep 1 } }
if(-not $up){ 'SERVER DOWN'; Get-Content "$work\server.err","$work\server.log" -Tail 20; exit 1 }
$B="http://localhost:$Port/api"; $P='Admin@12345'; $D="Server=.;Database=$DbName;Integrated Security=true;TrustServerCertificate=True"
$x=@(
 @('bootstrap',"-AdminPwd $P -Base $B"),@('review-fixes',"-AdminPwd $P -Base $B -Db '$D'"),@('isolation',"-AdminPwd $P -Base $B"),@('multi-company',"-AdminPwd $P -Base $B"),
 @('departments',"-AdminPwd $P -Base $B"),@('incoming',"-AdminPwd $P -BaseUrl $B"),@('hr',"-AdminPwd $P -Base $B"),@('profile',"-AdminPwd $P -Base $B"),
 @('reports',"-AdminPwd $P -Base $B"),@('tasks',"-AdminPwd $P -Base $B"),@('case-files',"-AdminPwd $P -Base $B"),@('verify',"-AdminPwd $P -Base $B -Root http://localhost:$Port"),
 @('gaps',"-AdminPwd $P -Base $B -Db '$D'"),@('version',"-AdminPwd $P -Base $B -Db '$D'"),@('outgoing-log',"-AdminPwd $P -Base $B -Db '$D'"),@('outgoing-tables',"-AdminPwd $P -Base $B -Db '$D'"),
 @('numbering',"-AdminPwd $P -Base $B -Db '$D'"),@('numbering-report',"-AdminPwd $P -Base $B -Db '$D'"),@('search',"-AdminPwd $P -Base $B -Db '$D'"),@('recycle-bin',"-AdminPwd $P -Base $B -Db '$D'"),@('security',"-AdminPwd $P -Base $B -Db '$D'"),
 @('lockdown',"-AdminPwd $P -Base $B -Db '$D' -StateFile '$work\state.json' -ApiDll '$Dll'"),@('drafts',"-AdminPwd $P -Base $B -Db '$D'"),
 @('password-change',"-AdminPwd $P -Base $B -Db '$D'"),@('idle-lock',"-AdminPwd $P -Base $B -Db '$D'"),@('network',"-AdminPwd $P -Base $B -Root http://localhost:$Port -Db '$D' -StateFile '$work\state.json' -ApiDll '$Dll'"),@('office-lan',"-AdminPwd $P -Base $B -Db '$D' -ApiDll '$Dll'"),@('backup-upload',"-AdminPwd $P -Base $B -BackupDir '$work\Backups'"),@('backup-encryption',"-AdminPwd $P -Base $B -Db '$D' -Work '$work' -Tool '$root\Dms.BackupTool\bin\pub\DMS-Decrypt.exe'"),@('backup-restore',"-AdminPwd $P -BaseUrl $B"))
if($Only){ $k=$Only.Split(','); $x=@($x | ? { $k -contains $_[0] }) }
foreach($i in $x){ $sw=[Diagnostics.Stopwatch]::StartNew(); $log="$work\$($i[0]).log"
  powershell -NoProfile -ExecutionPolicy Bypass -Command "[Console]::OutputEncoding=[Text.Encoding]::UTF8; & '$e\$($i[0])-e2e.ps1' $($i[1]); exit `$LASTEXITCODE" *> $log; $c=$LASTEXITCODE
  $t=Get-Content $log -Encoding Unicode; $ok=@($t|?{$_ -match '\[نجح\]|\[OK\]|✅|✔'}).Count; $bad=@($t|?{$_ -match '\[فشل\]'})
  "{0,-16} exit={1} ok={2} fail={3} {4:n0}s | {5}" -f $i[0],$c,$ok,$bad.Count,$sw.Elapsed.TotalSeconds,(($t|?{$_ -match 'نجح *:|نجح ·|النتيجة|فشل *:'}|select -Last 2) -join ' / ')
  if(-not $ok -and -not $bad){ "  [فشل] $($i[0]) لم يفحص شيئاً — السجلّ: $log" }   # سكربتٌ لم يعمل أصلاً ليس نجاحاً
  if($c -ne 0 -and -not $bad){ "  [فشل] $($i[0]) توقّف قبل نهايته (رمز $c) — السجلّ: $log" }   # سقط في منتصفه بلا سطر فشل
  $bad | select -First 8 }
Stop-Process -Id $srv.Id -Force
'DONE'
