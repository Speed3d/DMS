param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_Idle;Integrated Security=true;TrustServerCertificate=True')
# قفل الشاشة عند الخمول (ADR-069): المدّة العامّة ومَن يغيّرها، والفتح بكلمة المرور ضمن محاولات القفل.
$ErrorActionPreference='Stop'; $pass=0; $fail=0
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t,$c){ $h=@{}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; if($r.Content){try{$j=$r.Content|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}}
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function SqlScalar($sql){ $cn=New-Object System.Data.SqlClient.SqlConnection($Db); $cn.Open(); try{ $q=$cn.CreateCommand(); $q.CommandText=$sql; return $q.ExecuteScalar() } finally { $cn.Close() } }
function LoginR($u,$p){ return Api POST "/auth/login" @{username=$u;password=$p} $null $null }

Write-Host "`n=== إعداد ===" -ForegroundColor Cyan
$admin=(LoginR 'admin' $AdminPwd).B.accessToken
if(-not $admin){ Bad "فشل دخول admin (شغّل bootstrap-e2e أوّلاً)"; exit 1 }
$cid=@((Api GET "/companies" $null $admin $null).B)[0].companyId
$mk=Get-Random -Minimum 1000 -Maximum 9999
$uname="pw_emp$mk"; $temp='Temp@12345'; $mine='Mine@98765'
$link=@{companyId=$cid;modules=@('Outgoing');departmentId=$null;canApprove=$false;canManageIncoming=$false
        canViewAllIncoming=$false;canManageEmployees=$false;canManagePayroll=$false;canAmendPaidPayroll=$false;canManageTasks=$false}
$r=Api POST "/users" @{username=$uname;password=$temp;fullName="موظف الكلمة المؤقتة";role='Employee';isActive=$true;companies=@($link)} $admin $null
Expect "إنشاء مستخدمٍ بكلمةٍ مؤقتة" $r.S 200
$uid=$r.B.userId


# ════════════════════ إعداد ════════════════════
$admin=(LoginR 'admin' $AdminPwd).B.accessToken
if(-not $admin){ Bad "فشل دخول admin"; exit 1 }
$null=Api PUT "/system/idle-lock" @{minutes=15} $admin $null
$cid=@((Api GET "/companies" $null $admin $null).B)[0].companyId
$mk=Get-Random -Minimum 1000 -Maximum 9999; $uname="idle$mk"; $temp='Idle@12345'; $mine='Mine@12345'
$link=@{companyId=$cid;modules=@('Outgoing');departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false}
$cu=Api POST "/users" @{fullName="موظف خمول $mk";username=$uname;password=$temp;role='Employee';companyId=$cid;companies=@($link)} $admin $cid
if($cu.S -notin 200,201){ Bad "تعذّر إنشاء المستخدم ($($cu.S))"; exit 1 }
$l=LoginR $uname $temp

Write-Host "`n=== ١) المدّة العامّة ===" -ForegroundColor Cyan
Expect "صاحب الكلمة المؤقتة يفتح شاشته" (Api POST "/auth/unlock" @{password=$temp} $l.B.accessToken $null).S 204
$emp=(Api POST "/auth/change-password" @{currentPassword=$temp;newPassword=$mine} $l.B.accessToken $null).B
Expect "الافتراض 15 دقيقة ويصل الموظف" (Api GET "/system/status" $null $emp.accessToken $null).B.idleLockMinutes 15
$anon=(Api GET "/system/status" $null $null $null).B
if($null -eq $anon.idleLockMinutes){ Ok "المجهول لا يراها" } else { Bad "المجهول رأى المدّة" }
Expect "الموظف لا يغيّرها" (Api PUT "/system/idle-lock" @{minutes=60} $emp.accessToken $cid).S 403
Expect "قيمةٌ خارج الخيارات تُرفض" (Api PUT "/system/idle-lock" @{minutes=7} $admin $null).S 400
Expect "السوبر أدمن يضبطها 5" (Api PUT "/system/idle-lock" @{minutes=5} $admin $null).B.idleLockMinutes 5
Expect "وتصل الموظف" (Api GET "/system/status" $null $emp.accessToken $null).B.idleLockMinutes 5
Expect "وتُسجَّل في التدقيق" ((SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Action='IdleLockChanged' AND Details LIKE N'%5 دقيقة%'") -ge 1) $true
Expect "وتُوقف" (Api PUT "/system/idle-lock" @{minutes=0} $admin $null).B.idleLockMinutes 0
Expect "والإيقاف يصل 0 لا فراغاً" (Api GET "/system/status" $null $emp.accessToken $null).B.idleLockMinutes 0
$null=Api PUT "/system/idle-lock" @{minutes=15} $admin $null

Write-Host "`n=== ٢) الفتح بكلمة المرور ===" -ForegroundColor Cyan
$t=$emp.accessToken
Expect "بلا جلسة ⇒ 401" (Api POST "/auth/unlock" @{password=$mine} $null $null).S 401
Expect "الصحيحة تفتح" (Api POST "/auth/unlock" @{password=$mine} $t $null).S 204
Expect "الفارغة ⇒ 400" (Api POST "/auth/unlock" @{password=''} $t $null).S 400
Expect "كلمةُ غيره لا تفتح" (Api POST "/auth/unlock" @{password=$AdminPwd} $t $null).S 400
Expect "والخطأ يُحسب" (SqlScalar "SELECT FailedLoginCount FROM Users WHERE Username='$uname'") 1
Expect "والصحيحة تصفّر العدّ" (Api POST "/auth/unlock" @{password=$mine} $t $null).S 204
Expect "   فعلاً" (SqlScalar "SELECT FailedLoginCount FROM Users WHERE Username='$uname'") 0

Write-Host "`n=== ٣) لا بابَ تخمين ===" -ForegroundColor Cyan
foreach($n in 1..4){ $r=Api POST "/auth/unlock" @{password="Wrong@$n"} $t $null; if($r.S -ne 400){ Bad "المحاولة $n ردّت $($r.S)" } }
Expect "الخامسة تُقفل الحساب" (Api POST "/auth/unlock" @{password='Wrong@5'} $t $null).S 403
Expect "والصحيحة بعدها مرفوضة" (Api POST "/auth/unlock" @{password=$mine} $t $null).S 403
Expect "والجلسة أُنهيت" (Api POST "/auth/refresh" @{refreshToken=$emp.refreshToken} $null $null).S 403

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
