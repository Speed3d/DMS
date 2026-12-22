param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_New;Integrated Security=true;TrustServerCertificate=True')
# ════════════════════════════════════════════════════════════════════════════════════════
#  دفعة الأمان (ADR-065) على خادمٍ حيّ: الدخول · تأكيد الكلمة · إعادة التعيين · محتوى المرفقات · الترويسات.
#
#  🔑 كلُّ قسمٍ يدخل بعنوانٍ مختلف عبر X-Forwarded-For (الخادم يثق باللوبباك وحده — ADR-044)،
#     فلا يحجب اختبارُ الحدّ السكربتاتِ التي تليه.
# ════════════════════════════════════════════════════════════════════════════════════════
$ErrorActionPreference='Stop'; $pass=0; $fail=0
. "$PSScriptRoot\_activate.ps1"
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t,$c,$ip){ $h=@{}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}; if($ip){$h."X-Forwarded-For"=$ip}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; if($r.Content){try{$j=$r.Content|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j;H=$r.Headers}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}}
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function LoginR($u,$p,$ip){ return Api POST "/auth/login" @{username=$u;password=$p} $null $null $ip }
function Sql($q){ $cn=New-Object Data.SqlClient.SqlConnection $Db; $cn.Open(); try{ $cm=$cn.CreateCommand(); $cm.CommandText=$q; return $cm.ExecuteScalar() } finally { $cn.Close() } }
function Upload($u,$name,[byte[]]$bytes,$type,$t,$c){
  $bd=[Guid]::NewGuid().ToString(); $e=[Text.Encoding]::UTF8
  $pre=$e.GetBytes("--$bd`r`nContent-Disposition: form-data; name=`"file`"; filename=`"$name`"`r`nContent-Type: $type`r`n`r`n"); $post=$e.GetBytes("`r`n--$bd--`r`n")
  $body=New-Object IO.MemoryStream; $body.Write($pre,0,$pre.Length); $body.Write($bytes,0,$bytes.Length); $body.Write($post,0,$post.Length)
  try{ return [int](Invoke-WebRequest -Uri "$Base$u" -Method Post -UseBasicParsing -ContentType "multipart/form-data; boundary=$bd" -Headers @{Authorization="Bearer $t";"X-Company-Id"="$c"} -Body $body.ToArray()).StatusCode }
  catch{ return [int]$_.Exception.Response.StatusCode }
}
$mk=Get-Random -Minimum 1000 -Maximum 9999
function Link($c,$mods,$payroll){ return @{companyId=$c;modules=$mods;departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false;canManageEmployees=$false;canManagePayroll=$payroll;canAmendPaidPayroll=$false;canManageTasks=$false} }
function NewUser($name,$role,$links){ $r=Api POST "/users" @{username=$name;password='Sec@123456';fullName="أمان $name";role=$role;isActive=$true;companies=$links} $admin $null; if($r.S -ne 200){ throw "إنشاء $name فشل: $($r.S) $($r.B.error)" }; $null=Enable-TempPassword $Base $name 'Sec@123456'; return $r.B.userId }

Write-Host "`n=== إعداد ===" -ForegroundColor Cyan
$admin=(LoginR 'admin' $AdminPwd).B.accessToken
if(-not $admin){ Bad "فشل دخول admin (شغّل bootstrap-e2e أوّلاً)"; exit 1 }
$cs=@((Api GET "/companies" $null $admin $null).B); $cA=$cs[0].companyId; $cB=$cs[1].companyId
$basic=@('Outgoing','Incoming','Archive','Users')
$victim="sec_v$mk"; $vid=NewUser $victim 'Employee' @(Link $cA $basic $false)
$mgr="sec_m$mk";    $null=NewUser $mgr 'Manager' @(Link $cA $basic $false)
$pay="sec_p$mk";    $payId=NewUser $pay 'Employee' @(Link $cA ($basic+'Payroll') $true)
$two="sec_t$mk";    $twoId=NewUser $two 'Employee' @((Link $cA $basic $false),(Link $cB $basic $false))
$pres="sec_r$mk";   $null=NewUser $pres 'President' @(Link $cA $basic $false)
Ok "خمسة مستخدمين"

Write-Host "`n=== ١) الاسم الموجود وغير الموجود لا يُفرَّق بينهما ===" -ForegroundColor Cyan
$ghost="ghost$mk"; $same=$true; $ip='198.51.100.1'
$msg=@{}
foreach($n in $victim,$ghost){ $msg[$n]=@(); foreach($i in 1..6){ $r=LoginR $n 'Wrong@000' $ip; $msg[$n]+="$($r.S)|$(("$($r.B.error)") -replace '\d\d:\d\d','T')" } }
foreach($i in 0..5){ if($msg[$victim][$i] -ne $msg[$ghost][$i]){ $same=$false; Bad "المحاولة $($i+1): «$($msg[$victim][$i])» ≠ «$($msg[$ghost][$i])»" } }
if($same){ Ok "🔐 ستُّ محاولات: الرمز والرسالة متطابقان في كلٍّ" }
Expect "   والخامسة تُقفل ⟵ السادسة 403" ($msg[$ghost][5].Split('|')[0]) 403
$m=(LoginR $victim 'Sec@123456' $ip).B.error
$want=[DateTime]::UtcNow.AddHours(3).AddMinutes(15); $got=[regex]::Match("$m",'\d\d:\d\d').Value
if($got -and [Math]::Abs(([TimeSpan]$got - $want.TimeOfDay).TotalMinutes) -lt 3 -or [Math]::Abs(([TimeSpan]$got - $want.TimeOfDay).TotalMinutes) -gt 1437){ Ok "🐛 وقتُ فكّ القفل بتوقيت بغداد ($got)" } else { Bad "وقت القفل $got والمتوقّع نحو $($want.ToString('HH:mm'))" }
Expect "   وسطرُ التدقيق واحد" (Sql "SELECT COUNT(*) FROM AuditLogs WHERE Action='LoginLocked' AND EntityId='$vid'") 1
$null=Sql "UPDATE Users SET LockedUntil=NULL, FailedLoginCount=0 WHERE UserId=$vid"
# الزمن: الاسم المجهول يُجزَّأ كالموجود. نأخذ الأقلَّ من ثلاث — فحملُ الجهاز يزيد ولا يُنقص.
function MinMs($n){ $b=99999; foreach($i in 1..3){ $sw=[Diagnostics.Stopwatch]::StartNew(); $null=LoginR $n 'Wrong@000' '198.51.100.2'; $b=[Math]::Min($b,$sw.ElapsedMilliseconds) }; return $b }
$tReal=MinMs $victim; $tGhost=MinMs "ghostb$mk"
if($tGhost -gt $tReal*0.5){ Ok "🔐 زمنُ الردّ متقارب (موجود $tReal · مجهول $tGhost مللي)" } else { Bad "المجهول أسرع بوضوح: $tGhost مقابل $tReal" }
$null=Sql "UPDATE Users SET LockedUntil=NULL, FailedLoginCount=0 WHERE UserId=$vid"

Write-Host "`n=== ٢) محاولاتٌ متزامنة لا تتجاوز العدّاد ===" -ForegroundColor Cyan
Add-Type -AssemblyName System.Net.Http; $http=New-Object Net.Http.HttpClient; [Net.ServicePointManager]::DefaultConnectionLimit=50
$tasks=@(); foreach($i in 1..12){ $q=New-Object Net.Http.HttpRequestMessage 'POST',"$Base/auth/login"; $q.Headers.Add('X-Forwarded-For','198.51.100.3')
  $q.Content=New-Object Net.Http.StringContent "{`"username`":`"$victim`",`"password`":`"Wrong@$i`"}",([Text.Encoding]::UTF8),'application/json'; $tasks+=$http.SendAsync($q) }
[Threading.Tasks.Task]::WaitAll($tasks)
Expect "🔴 12 محاولةً في لحظةٍ واحدة تُقفل الحساب" (Sql "SELECT CASE WHEN LockedUntil>SYSUTCDATETIME() THEN 1 ELSE 0 END FROM Users WHERE UserId=$vid") 1
$null=Sql "UPDATE Users SET LockedUntil=NULL, FailedLoginCount=0 WHERE UserId=$vid"

Write-Host "`n=== ٣) حدُّ العنوان الواحد ===" -ForegroundColor Cyan
$ip='198.51.100.4'; $codes=@(); foreach($i in 1..32){ $codes+=(LoginR "spray$mk-$i" 'Wrong@000' $ip).S }
Expect "ثلاثون فاشلة تمرّ (400)" (@($codes[0..29] | ? {$_ -eq 400}).Count) 30
Expect "🔐 والحادية والثلاثون ⟵ 429" $codes[30] 429
Expect "   وحتى الكلمة الصحيحة من العنوان نفسه" (LoginR $victim 'Sec@123456' $ip).S 429
Expect "   وعنوانٌ آخر لا يتأثّر" (LoginR $victim 'Sec@123456' '198.51.100.5').S 200
$allOk=$true; foreach($i in 1..35){ if((LoginR $victim 'Sec@123456' '198.51.100.6').S -ne 200){ $allOk=$false; break } }
if($allOk){ Ok "🔑 35 دخولاً ناجحاً من مكتبٍ واحد لا تُحجب" } else { Bad "دخولٌ ناجح حُجب" }

Write-Host "`n=== ٤) تخمين «الكلمة الحالية» محدود ===" -ForegroundColor Cyan
$l=LoginR $victim 'Sec@123456' '198.51.100.7'; $t=$l.B.accessToken
$codes=@(); foreach($i in 1..5){ $codes+=(Api POST "/auth/change-password" @{currentPassword="Wrong@$i";newPassword='Newer@98765'} $t $null).S }
Expect "أربعٌ خاطئة ⟵ 400 والخامسة تُقفل ⟵ 403" ($codes -join ',') '400,400,400,400,403'
Expect "🔐 والكلمة الصحيحة بعد القفل مرفوضة" (Api POST "/auth/change-password" @{currentPassword='Sec@123456';newPassword='Newer@98765'} $t $null).S 403
Expect "   والجلسات انتهت" (Api POST "/auth/refresh" @{refreshToken=$l.B.refreshToken} $null $null).S 403
$null=Sql "UPDATE Users SET LockedUntil=NULL, FailedLoginCount=0 WHERE UserId=$vid"
Expect "كلمةٌ من 37 حرفاً عربياً ⟵ 400" (Api POST "/auth/change-password" @{currentPassword='Sec@123456';newPassword=('ع'*37)} $t $null).S 400
Expect "خطأُ كلمة التصفير يُحسب" "$((Api POST "/system/reset-db" @{confirmation='تصفير';password='Wrong@000'} $admin $null).S)/$(Sql "SELECT FailedLoginCount FROM Users WHERE Username='admin'")" '400/1'
$null=LoginR 'admin' $AdminPwd
Expect "   والدخول الناجح يصفّر العدّاد" (Sql "SELECT FailedLoginCount FROM Users WHERE Username='admin'") 0

Write-Host "`n=== ٥) إعادة التعيين لا تكون استيلاءً ===" -ForegroundColor Cyan
$tm=(LoginR $mgr 'Sec@123456').B.accessToken; $tp=(LoginR $pres 'Sec@123456').B.accessToken
$new=@{newPassword='Reset@12345'}
$r=Api POST "/users/$payId/reset-password" $new $tm $cA
Expect "🔴 مديرٌ بلا رواتب ⟵ موظفُ الرواتب 403" $r.S 403
if("$($r.B.error)" -match 'صلاحيات'){ Ok "   والرسالة تقول السبب ومَن يفعلها" } else { Bad "الرسالة: $($r.B.error)" }
Expect "   وكلمتُه لم تتغيّر" (LoginR $pay 'Sec@123456').S 200
Expect "🔴 موظفٌ في شركةٍ ثانية ⟵ المدير 403" (Api POST "/users/$twoId/reset-password" $new $tm $cA).S 403
Expect "🔴 والرئيس الذي لا يملك الثانية 403" (Api POST "/users/$twoId/reset-password" $new $tp $cA).S 403
Expect "والرئيس يعيدها لموظف الرواتب في شركته" (Api POST "/users/$payId/reset-password" $new $tp $cA).S 204
Expect "والمدير يعيدها لموظفٍ عاديّ كما كان" (Api POST "/users/$vid/reset-password" $new $tm $cA).S 204
Expect "والسوبر أدمن للجميع" (Api POST "/users/$twoId/reset-password" $new $admin $null).S 204

Write-Host "`n=== ٦) محتوى الملفات ===" -ForegroundColor Cyan
$exe=[Text.Encoding]::ASCII.GetBytes('MZ not a real document')
$ar=(Api POST "/archive" @{companyId=$cA;title="أمان $mk"} $admin $cA).B.archiveId
Expect "🔴 برنامجٌ باسم .pdf ⟵ 400" (Upload "/archive/$ar/attachments" 'invoice.pdf' $exe 'application/pdf' $admin $cA) 400
Expect "   ولم يُحفظ شيء" (Sql "SELECT COUNT(*) FROM Attachments WHERE OwnerId=$ar AND FileName='invoice.pdf'") 0
Expect "وملفُّ PDF حقيقيّ يُقبل" (Upload "/archive/$ar/attachments" 'real.pdf' ([Text.Encoding]::ASCII.GetBytes('%PDF-1.4 x')) 'application/pdf' $admin $cA) 200
Expect "🔴 شعارٌ يدّعي أنه PNG ⟵ 400" (Upload "/companies/$cA/logo" 'logo.png' $exe 'image/png' $admin $cA) 400
Expect "🔴 وصورةُ البروفايل كذلك ⟵ 400" (Upload "/profile/photo" 'me.png' $exe 'image/png' $admin $cA) 400

Write-Host "`n=== ٧) الترويسات ===" -ForegroundColor Cyan
$h=(Api GET "/system/status" $null $null $null).H
Expect "nosniff" $h['X-Content-Type-Options'] 'nosniff'
Expect "X-Frame-Options" $h['X-Frame-Options'] 'SAMEORIGIN'
Expect "Referrer-Policy" $h['Referrer-Policy'] 'no-referrer'

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
