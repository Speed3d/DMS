param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api', [string]$Root='http://localhost:5091',
      [string]$Db='Server=.;Database=DmsE2E_Net;Integrated Security=true;TrustServerCertificate=True',
      [string]$StateFile='', [string]$ApiDll='')
# القائمة البيضاء (ADR-071): الأوضاع الثلاثة · المصرّح لهم من أيّ مكان · حارس قفل النفس · أمر الطوارئ · والختم لا يتأثّر.
# العنوان الخارجيّ يُحاكى بترويسة X-Forwarded-For (الخادم يثق بها من جهازه وحده — ADR-044). وتُوقف القائمة في آخره دائماً.
$ErrorActionPreference='Stop'; $pass=0; $fail=0
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t,$c,$ip){ $h=@{}; if($ip){$h."X-Forwarded-For"="$ip"}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; if($r.Content){try{$j=$r.Content|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}}
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function SqlScalar($sql){ $cn=New-Object System.Data.SqlClient.SqlConnection($Db); $cn.Open(); try{ $q=$cn.CreateCommand(); $q.CommandText=$sql; return $q.ExecuteScalar() } finally { $cn.Close() } }
function LoginR($u,$p,$ip){ return Api POST "/auth/login" @{username=$u;password=$p} $null $null $ip }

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



function SetNet($mode,$entries=@(),$users=@(),$t=$admin,$ip=$null){ Api PUT "/system/network" @{mode=$mode;entries=@($entries|%{@{value=$_;note='مكتب'}});remoteUsers=@($users)} $t $null $ip }
$admin=(LoginR 'admin' $AdminPwd).B.accessToken
if(-not $admin){ Bad "فشل دخول admin"; exit 1 }
$office='5.6.7.8'; $home1='9.8.7.6'
try{
$null=SetNet 'Off'
$cid=@((Api GET "/companies" $null $admin $null).B)[0].companyId
function NewUser(){ $u="net$((Get-Random -Minimum 10000 -Maximum 99999))"; $l=@{companyId=$cid;modules=@('Outgoing');departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false}
  $q=Api POST "/users" @{fullName="م $u";username=$u;password='Temp@12345';role='Employee';companyId=$cid;companies=@($l)} $admin $cid; if($q.S -notin 200,201){ Bad "إنشاء مستخدم ($($q.S))" }
  $t=(LoginR $u 'Temp@12345').B.accessToken; $r=(Api POST "/auth/change-password" @{currentPassword='Temp@12345';newPassword='Mine@12345'} $t $null).B; @{U=$u;T=$r.accessToken;R=$r.refreshToken} }
$in=NewUser; $rem=NewUser
function Out($t,$ip){ (Api GET "/outgoing" $null $t $cid $ip).S }
function Fails($u){ [int](SqlScalar "SELECT FailedLoginCount FROM Users WHERE Username='$u'") }

Write-Host "`n=== ١) متوقّفة: لا يتغيّر شيء ===" -ForegroundColor Cyan
Expect "من أيّ عنوان" (Out $in.T $home1) 200
Expect "الموظف لا يرى القائمة" (Api GET "/system/network" $null $in.T $cid).S 403
Expect "   ولا يغيّرها" (SetNet 'Off' @() @() $in.T).S 403

Write-Host "`n=== ٢) الحفظ: التحقّق وحارس قفل النفس ===" -ForegroundColor Cyan
$r=SetNet 'Watch' @('5.6.7.77/24','هراء'); Expect "سطرٌ خاطئ ⟵ 400 يسمّيه" "$($r.S)/$($r.B.error -like '*هراء*')" '400/True'
Expect "نطاقٌ يفتح الإنترنت ⟵ 400" (SetNet 'Watch' @('0.0.0.0/0')).S 400
Expect "مستخدمٌ غير موجود ⟵ 400" (SetNet 'Watch' @($office) @('nobody_x')).S 400
Expect "🔴 منعٌ يُخرج حافظَه ⟵ 400" (SetNet 'Enforce' @($office) @() $admin $home1).S 400
Expect "   والوضع لم يتغيّر" (Api GET "/system/network" $null $admin $null).B.mode 'Off'

Write-Host "`n=== ٣) المراقبة: تُسجَّل ولا تمنع ===" -ForegroundColor Cyan
Expect "حفظ المراقبة" (SetNet 'Watch' @('5.6.7.0/24')).B.mode 'Watch'
Expect "الخارجيّ يعمل" (Out $in.T $home1) 200; $null=Out $in.T $home1; $null=Out $in.T $office
$v=(Api GET "/system/network" $null $admin $null $office).B
Expect "🔴 وظهر مرّةً واحدة لمن كان سيُمنع" "$(@($v.recent|?{$_.username -eq $in.U}).Count)/$(($v.recent|?{$_.username -eq $in.U}).address)/$(($v.recent|?{$_.username -eq $in.U}).blocked)" "1/$home1/False"
Expect "   وسطرٌ واحد في التدقيق لا سطرٌ لكل طلب" (SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Action='NetworkWouldBlock' AND EntityId='$home1'") 1
Expect "   والشاشة تعرض عنوان مَن يسأل" "$($v.clientAddress)/$($v.clientListed)" "$office/True"

Write-Host "`n=== ٤) المنع ===" -ForegroundColor Cyan
Expect "تفعيله من المكتب" (SetNet 'Enforce' @('5.6.7.0/24') @($rem.U) $admin $office).B.mode 'Enforce'
Expect "المكتب يعمل" (Out $in.T '5.6.7.200') 200
$r=Api GET "/outgoing" $null $in.T $cid $home1
Expect "🔐 الخارجيّ يُمنع برسالةٍ فيها عنوانه" "$($r.S)/$($r.B.network)/$($r.B.error -like "*$home1*")" '403/True/True'
Expect "المصرّح له يعمل من أيّ مكان" (Out $rem.T $home1) 200
Expect "🔐 والسوبر أدمن نفسه يُمنع" (Api GET "/system/control" $null $admin $null $home1).S 403
Expect "والسيرفر نفسه مسموحٌ دائماً" (Out $in.T $null) 200
Expect "مجهولٌ بلا رمز ⟵ 401 كما كان" (Api GET "/outgoing" $null $null $null $home1).S 401
function Blk($t,$ip){ $b=(Api GET "/system/status" $null $t $null $ip).B; "$($b.networkBlocked)/$($b.clientAddress)" }
Expect "الحالة تُخبر الممنوع بعنوانه" (Blk $in.T $home1) "True/$home1"
Expect "   والمصرّح له لا" (Blk $rem.T $home1) 'False/'
Expect "   والمجهول في الخارج نعم" (Blk $null $home1) "True/$home1"
Expect "   ورمزٌ منتهٍ من الخارج: لا يُجزم" (Blk 'expired.token.x' $home1) "/$home1"

Write-Host "`n=== ٥) الدخول والتجديد من الخارج ===" -ForegroundColor Cyan
$a=LoginR $in.U 'Mine@12345' $home1; $b1=LoginR $in.U 'Wrong@1' $home1; $c=LoginR 'no_such_user' 'x' $home1; $d=LoginR $rem.U 'Wrong@1' $home1
Expect "🔐 أربعُ حالاتٍ برسالةٍ واحدة" "$($a.S)/$(@($a,$b1,$c,$d|%{"$($_.S)$($_.B.error)"}|sort -Unique).Count)" '400/1'
foreach($n in 1..6){ $null=LoginR $in.U "Wrong@$n" $home1 }
Expect "🔴 والتخمين من الخارج لا يُقفل حساب مَن لا يدخل منه" "$(Fails $in.U)/$((LoginR $in.U 'Mine@12345' $office).S)" '0/200'
Expect "والمصرّح له يدخل" (LoginR $rem.U 'Mine@12345' $home1).S 200
Expect "🔴 التجديد من الخارج 503 لا 4xx (الجلسة لا تنتهي)" (Api POST "/auth/refresh" @{refreshToken=$in.R} $null $null $home1).S 503
Expect "   والجلسة نفسها تُجدَّد في المكتب" (Api POST "/auth/refresh" @{refreshToken=$in.R} $null $null $office).S 200
$ra=Invoke-WebRequest "$Base/outgoing" -Headers @{Authorization="Bearer $($in.T)";'X-Company-Id'="$cid";'X-Forwarded-For'="$office, $home1"} -UseBasicParsing -ErrorAction SilentlyContinue 2>$null
}catch{ if("$($_.Exception.Response.StatusCode)" -eq 'Forbidden'){ Ok "🔐 وعنوانٌ يكتبه الطالب بيده في الترويسة لا ينفعه" } else { Bad "خطأ غير متوقّع: $($_.Exception.Message)" } }
try{
Write-Host "`n=== ٦) التحقق من الختم لا يتأثّر ===" -ForegroundColor Cyan
Expect "🔴 مسح الختم من الخارج" (Api POST "/verify" @{qrContent='DMS1|x'} $null $null $home1).S 200
$code=try{ [int](Invoke-WebRequest "$Root/v/AAAA" -Headers @{'X-Forwarded-For'=$home1} -UseBasicParsing).StatusCode }catch{ [int]$_.Exception.Response.StatusCode }
Expect "   وصفحته لا تردّ منعاً" ($code -notin 401,403,503) 'True'

Write-Host "`n=== ٧) الطوارئ والتدقيق ===" -ForegroundColor Cyan
if($StateFile -and $ApiDll){
  $o=& dotnet $ApiDll network off --file $StateFile 2>&1; Expect "أمر السيرفر ينجح" $LASTEXITCODE 0
  Start-Sleep 4; Expect "🔴 ويسري والخادم يعمل" (Out $in.T $home1) 200
  $v=(Api GET "/system/network" $null $admin $null).B; Expect "   والسطور باقية" "$($v.mode)/$(@($v.entries).Count)" 'Off/1'
  Expect "   ويُدوَّن" (SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Action='NetworkAccessChanged' AND Details LIKE N'وحدة تحكّم السيرفر%'") 1
}
Expect "والحفظ يُدوَّن بما تغيّر" ((SqlScalar "SELECT COUNT(*) FROM AuditLogs WHERE Action='NetworkAccessChanged' AND Details LIKE N'%5.6.7.0/24%'") -ge 1) 'True'
}finally{ $null=SetNet 'Off' }

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
