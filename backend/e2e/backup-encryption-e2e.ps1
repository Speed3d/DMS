param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api', [string]$Work=$(throw 'مرّر -Work'),
      [string]$Db='Server=.;Database=DmsE2E_Enc;Integrated Security=true;TrustServerCertificate=True', [string]$Tool='')
# تشفير النسخ والفلاش (ADR-072): الإعداد بمفتاحين · النسخ والاستعادة بكلٍّ منهما · الرفع · الفلاش · التلف · الإعداد التالف يفشل مغلقاً.
# ⚠️ تدميريّ (يستعيد القاعدة) — على قاعدةٍ منفصلة. ويوقف التشفير في آخره دائماً. $Work = مجلد عمل run-all (فيه Backups وflash).
$ErrorActionPreference='Stop'; $pass=0; $fail=0
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t){ $h=@{}; if($t){$h.Authorization="Bearer $t"}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; if($r.Content){try{$j=$r.Content|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}}
}
function Chunk($id,$index,[byte[]]$bytes,$t){
  try{ $r=Invoke-WebRequest -Uri "$Base/backup/uploads/$id/chunks/$index" -Method Put -Body $bytes `
        -ContentType 'application/octet-stream' -Headers @{Authorization="Bearer $t"} -UseBasicParsing
       return @{S=[int]$r.StatusCode;B=($r.Content|ConvertFrom-Json)} }
  catch{ $resp=$_.Exception.Response; return @{S=$(if($resp){[int]$resp.StatusCode}else{0});B=$null} }
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function WaitJob($start,$tok){
  if($start.S -ne 202 -or -not $start.B.id){ return [pscustomobject]@{state="NotStarted";message="HTTP $($start.S)"} }
  for($i=0;$i -lt 900;$i++){
    $j=Api GET "/system/jobs/$($start.B.id)" $null $tok
    if($j.S -eq 503){ Start-Sleep -Milliseconds 700; continue }   # صيانة الاستعادة — انتظار
    if($j.S -ne 200){ return [pscustomobject]@{state="Lost";message="HTTP $($j.S)"} }
    if($j.B.state -ne 'Running'){ return $j.B }
    Start-Sleep -Milliseconds 400
  }
  return [pscustomobject]@{state="Timeout";message="لم تنتهِ"}
}
# يرفع ملفاً بقطعٍ بحجمٍ نختاره (أصغر من حدّ الخادم ليُختبر التعدّد) ثم «اكتمل» ويعيد العملية.
function UploadParts($path,$name,$tok,[int]$piece=200000){
  $bytes=[IO.File]::ReadAllBytes($path)
  $st=Api POST "/backup/uploads" @{fileName=$name;sizeBytes=$bytes.Length} $tok
  if($st.S -ne 200){ return @{Start=$st} }
  $id=$st.B.uploadId; $i=0
  for($off=0;$off -lt $bytes.Length;$off+=$piece){
    $len=[Math]::Min($piece,$bytes.Length-$off); $part=New-Object byte[] $len
    [Array]::Copy($bytes,$off,$part,0,$len)
    $r=Chunk $id $i $part $tok; if($r.S -ne 200){ return @{Start=$st;Chunk=$r} }; $i++
  }
  return @{Start=$st;Id=$id;Chunks=$i}
}

function SqlScalar($sql){ $cn=New-Object System.Data.SqlClient.SqlConnection($Db); $cn.Open(); try{ $q=$cn.CreateCommand(); $q.CommandText=$sql; return $q.ExecuteScalar() } finally { $cn.Close() } }
function Admin(){ (Api POST "/auth/login" @{username='admin';password=$AdminPwd} $null).B.accessToken }
function Head8($f){ $s=[IO.File]::OpenRead($f); try{ $b=New-Object byte[] 8; $null=$s.Read($b,0,8); [Text.Encoding]::ASCII.GetString($b) } finally { $s.Dispose() } }
function Temps(){ @(Get-ChildItem "$bk" -Force | ? { $_.Name -like 'unsealed-*' -or $_.Name -like '*.bak' -or $_.Name -like 'restore-*' }).Count }
$bk="$Work\Backups"; $flash="$Work\flash"; $keyFile="$Work\backup-encryption.json"; $pw='كلمة نسخ طويلة 2026'; $pw2='كلمة ثانية طويلة 2027'
$t=Admin; if(-not $t){ Bad "فشل دخول admin"; exit 1 }
$tmp=Join-Path $env:TEMP "dms-enc-$([guid]::NewGuid().ToString('N').Substring(0,6))"; New-Item -ItemType Directory -Force $tmp | Out-Null
try{
Write-Host "`n=== ١) الإعداد بمفتاحين ===" -ForegroundColor Cyan
Expect "متوقّفٌ عند التثبيت" (Api GET "/backup/encryption" $null $t).B.active 'False'
$root=(@((Api GET "/backup/drives" $null $t).B) | ? { $_.root -like '*flash*' }).root
Expect "🔴 لا فلاش بلا تشفير" (Api POST "/backup/drives/copy" @{root=$root;full=$false} $t).S 400
Expect "كلمة حسابٍ خاطئة ⟵ 400" (Api POST "/backup/encryption/prepare" @{accountPassword='x';password=$pw} $t).S 400
Expect "كلمة نسخٍ قصيرة ⟵ 400" (Api POST "/backup/encryption/prepare" @{accountPassword=$AdminPwd;password='قصيرة'} $t).S 400
$code=(Api POST "/backup/encryption/prepare" @{accountPassword=$AdminPwd;password=$pw} $t).B.recoveryCode
Expect "رمز الاسترداد 8×4" ($code -match '^([0-9A-Z]{4}-){7}[0-9A-Z]{4}$') 'True'
Expect "🔴 ولا يعمل قبل تأكيد حفظه" (Api GET "/backup/encryption" $null $t).B.active 'False'
Expect "تأكيدٌ خاطئ ⟵ 400" (Api POST "/backup/encryption/confirm" @{codeTail='ABCD-EFGH'} $t).S 400
Expect "آخر ثمانية أحرف (بأحرفٍ صغيرة) ⟵ يعمل" (Api POST "/backup/encryption/confirm" @{codeTail=$code.Substring($code.Length-9).ToLower()} $t).B.active 'True'
$kf=Get-Content $keyFile -Raw -Encoding UTF8
Expect "🔐 ملفّ السيرفر بلا كلمةٍ ولا رمز" ($kf.Contains($pw) -or $kf.Contains($code) -or $kf.Contains($code.Replace('-',''))) 'False'
Expect "أيُّهما هذا؟ الكلمة" (Api POST "/backup/encryption/test" @{secret=$pw} $t).B.kind 'password'
Expect "   والرمز" (Api POST "/backup/encryption/test" @{secret=$code} $t).B.kind 'recovery'
Expect "   والخاطئ 400" (Api POST "/backup/encryption/test" @{secret='خطأ خطأ خطأ'} $t).S 400

Write-Host "`n=== ٢) النسخة ===" -ForegroundColor Cyan
$j=WaitJob (Api POST "/backup/run" $null $t) $t; Expect "تنجح" $j.state 'Succeeded'
$rec=@((Api GET "/backup" $null $t).B)[0]; $path="$bk\$($rec.fileName)"
Expect "مشفّرة بامتدادها ومحتواها" "$($rec.encrypted)/$($rec.fileName -like '*.dmsb')/$(Head8 $path)" 'True/True/DMSBACK1'
Expect "🔐 ولا بقايا مكشوفة" (Temps) 0
$ent=[int](SqlScalar "SELECT TOP 1 CompanyId FROM Companies"); $mark="بعد النسخة $(Get-Random)"
$null=SqlScalar "INSERT INTO Entities(CompanyId,Name,Kind) SELECT $ent,N'$mark',0"
function Marked(){ [int](SqlScalar "SELECT COUNT(*) FROM Entities WHERE Name=N'$mark'") }
Expect "   (علامةٌ بعد النسخة)" (Marked) 1

Write-Host "`n=== ٣) الاستعادة ===" -ForegroundColor Cyan
$u="/backup/$($rec.backupRecordId)/restore"
$r=Api POST $u @{confirmation='استعادة'} $t; Expect "بلا سرّ ⟵ 400 يقول إنها مشفّرة" "$($r.S)/$($r.B.error -like '*مشفّرة*')" '400/True'
Expect "سرٌّ خاطئ ⟵ 400 فوراً" (Api POST $u @{confirmation='استعادة';secret='خطأ خطأ خطأ'} $t).S 400
$j=WaitJob (Api POST $u @{confirmation='استعادة';secret=$pw} $t) $t; Expect "🔴 بكلمة المرور" "$($j.state)/$(Marked)" 'Succeeded/0'
$t=Admin; Expect "   والتشفير باقٍ بعدها (الإعداد ليس في القاعدة)" (Api GET "/backup/encryption" $null $t).B.active 'True'
Expect "   ونسخة الأمان مشفّرة" (@((Api GET "/backup" $null $t).B)[0].encrypted) 'True'
Expect "   ولا بقايا مكشوفة" (Temps) 0
$null=SqlScalar "INSERT INTO Entities(CompanyId,Name,Kind) SELECT $ent,N'$mark',0"
$id=[int](SqlScalar "SELECT ISNULL((SELECT TOP 1 BackupRecordId FROM BackupRecords WHERE FileName='$($rec.fileName)'),0)")
if(-not $id){ (Get-Item $path).LastWriteTime=(Get-Date).AddHours(-1); $a=Api POST "/backup/unrecorded/$($rec.fileName)/adopt" $null $t; Expect "نسخةٌ مشفّرة بلا سجلّ تعود إلى القائمة بلا سرّ" $a.S 200; $id=$a.B.backupRecordId }
$j=WaitJob (Api POST "/backup/$id/restore" @{confirmation='استعادة';secret=$code.ToLower().Replace('-',' ')} $t) $t; Expect "🔴 وبرمز الاسترداد وحده (كما يُكتب باليد)" "$($j.state)/$(Marked)" 'Succeeded/0'
$t=Admin

Write-Host "`n=== ٤) الرفع من جهازٍ آخر ===" -ForegroundColor Cyan
$up=UploadParts $path 'mine.dmsb' $t; $c="/backup/uploads/$($up.Id)/complete"
Expect "بلا سرّ ⟵ 400" (Api POST $c $null $t).S 400
Expect "خاطئ ⟵ 400" (Api POST $c @{secret='خطأ خطأ خطأ'} $t).S 400
$j=WaitJob (Api POST $c @{secret=$pw} $t) $t; Expect "🔴 والصحيح بعده بلا رفعٍ ثانٍ" $j.state 'Succeeded'
$q=@((Api GET "/backup" $null $t).B) | ? { $_.type -eq 'Uploaded' } | select -First 1; Expect "   وتبقى مشفّرة على القرص" (Head8 "$bk\$($q.fileName)") 'DMSBACK1'
$bytes=[IO.File]::ReadAllBytes($path); $bytes[$bytes.Length-5000]=$bytes[$bytes.Length-5000] -bxor 1; [IO.File]::WriteAllBytes("$tmp\bad.dmsb",$bytes)
$up=UploadParts "$tmp\bad.dmsb" 'bad.dmsb' $t; $j=WaitJob (Api POST "/backup/uploads/$($up.Id)/complete" @{secret=$pw} $t) $t
Expect "🔴 بايتٌ واحد تالف ⟵ رفضٌ صريح" "$($j.state)/$($j.message -like '*تالفة*')" 'Failed/True'
Expect "   ولا بقايا" "$(Temps)/$(@(Get-ChildItem "$bk\uploads" -Filter "$($up.Id).part" -ErrorAction SilentlyContinue).Count)" '0/0'

Write-Host "`n=== ٥) الفلاش ===" -ForegroundColor Cyan
Expect "قرصٌ ليس في القائمة ⟵ 404" (Api POST "/backup/drives/copy" @{root='C:\';full=$false} $t).S 404
$j=WaitJob (Api POST "/backup/drives/copy" @{root=$root;full=$true} $t) $t; Expect "نسخةٌ كاملة" $j.state 'Succeeded'
$f=@(Get-ChildItem "$flash\DMS-Backups" -Filter *.dmsb); Expect "   ملفٌّ واحد مشفّر بلا بقايا" "$($f.Count)/$(Head8 $f[0].FullName)/$(@(Get-ChildItem "$flash\DMS-Backups" -Filter *.partial).Count)" '1/DMSBACK1/0'
$d=@((Api GET "/backup/drives" $null $t).B) | ? { $_.root -eq $root }; Expect "   والقائمة تعرض تاريخها" "$($d.backups)/$($d.lastIsFull)/$([math]::Abs(([datetime]$d.lastBackupAtUtc).ToUniversalTime().Subtract((Get-Date).ToUniversalTime()).TotalMinutes) -lt 3)" '1/True/True'
Expect "   ومدوَّنة" (SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Action='BackupFlash'") 1
if($Tool){
  [IO.File]::WriteAllText("$tmp\s.txt",$code); $p=Start-Process $Tool -ArgumentList "`"$($f[0].FullName)`"","`"$tmp\out`"","`"$tmp\s.txt`"" -Wait -PassThru
  $o=Get-ChildItem "$tmp\out" -Directory | select -First 1; $k=Get-Content "$($o.FullName)\server-keys.json" -Raw | ConvertFrom-Json
  Expect "🔴 أداة الفكّ المستقلّة تفتحها بالرمز" "$($p.ExitCode)/$(Test-Path "$($o.FullName)\database.bak")/$($k.QrSigning.PrivateKeyBase64.Length -gt 50)" '0/True/True'
}

Write-Host "`n=== ٦) تغيير الكلمة · والإعداد التالف ===" -ForegroundColor Cyan
Expect "بالكلمة القديمة خاطئة ⟵ 400" (Api POST "/backup/encryption/password" @{currentSecret='خطأ خطأ خطأ';newPassword=$pw2} $t).S 400
Expect "بالرمز (نُسيت الكلمة)" (Api POST "/backup/encryption/password" @{currentSecret=$code;newPassword=$pw2} $t).S 204
Expect "   الجديدة تعمل والقديمة لا والرمز باقٍ" "$((Api POST "/backup/encryption/test" @{secret=$pw2} $t).S)/$((Api POST "/backup/encryption/test" @{secret=$pw} $t).S)/$((Api POST "/backup/encryption/test" @{secret=$code} $t).S)" '200/400/200'
$good=[IO.File]::ReadAllBytes($keyFile); [IO.File]::WriteAllText($keyFile,'{تالف'); $n=@(Get-ChildItem $bk -Filter backup-*).Count
$j=WaitJob (Api POST "/backup/run" $null $t) $t; Expect "🔴 إعدادٌ تالف ⟵ النسخة تفشل ولا تُكتب مكشوفة" "$($j.state)/$(@(Get-ChildItem $bk -Filter backup-*).Count-$n)" 'Failed/0'
Expect "   والشاشة تقول السبب" ((Api GET "/backup/encryption" $null $t).B.problem.Length -gt 10) 'True'
[IO.File]::WriteAllBytes($keyFile,$good)

Write-Host "`n=== ٧) الحدود والإيقاف ===" -ForegroundColor Cyan
Expect "الإيقاف بكلمة حسابٍ خاطئة ⟵ 400" (Api POST "/backup/encryption/disable" @{accountPassword='x'} $t).S 400
Expect "بلا دخول ⟵ 401" (Api GET "/backup/encryption" $null $null).S 401
Expect "الإيقاف" (Api POST "/backup/encryption/disable" @{accountPassword=$AdminPwd} $t).B.active 'False'
$j=WaitJob (Api POST "/backup/run" $null $t) $t; Expect "والنسخة بعده مضغوطةٌ عادية" (@((Api GET "/backup" $null $t).B)[0].fileName -like '*.zip') 'True'
Expect "🔴 والمشفّرة السابقة تُستعاد والتشفير متوقّف" (WaitJob (Api POST "/backup/$($q.backupRecordId)/restore" @{confirmation='استعادة';secret=$pw} $t) $t).state 'Succeeded'
$t=Admin; Expect "التدقيق يذكر التفعيل بلا أسرار" (SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Details LIKE N'%$pw%' OR Details LIKE '%$code%'") 0
}finally{ $null=Api POST "/backup/encryption/disable" @{accountPassword=$AdminPwd} (Admin); Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
