param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_New;Integrated Security=true;TrustServerCertificate=True')
# ════════════════════════════════════════════════════════════════════════════════════════
#  سلة المحذوفات (ADR-068): العرض · الاستعادة برقمٍ شاغر وبرقمٍ مأخوذ · عودة روابط الردّ · الختم القديم · الحدود.
#  يُنشئ شركةً خاصّة («ي سلة») فلا يمسّ ترتيب السكربتات الأخرى.
# ════════════════════════════════════════════════════════════════════════════════════════
$ErrorActionPreference='Stop'; $pass=0; $fail=0
. "$PSScriptRoot\_activate.ps1"
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t,$c){ $h=@{}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; $raw=[Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()); if($raw){try{$j=$raw|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j}}
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function Must($r,$what){ if($r.S -ge 300 -or $r.S -eq 0){ throw "$what فشل: $($r.S) $($r.B.error)" }; return $r.B }
function Sql($q){ $cn=New-Object Data.SqlClient.SqlConnection $Db; $cn.Open(); try{ $cm=$cn.CreateCommand(); $cm.CommandText=$q; return $cm.ExecuteScalar() } finally { $cn.Close() } }
function E($s){ [uri]::EscapeDataString($s) }

Write-Host "`n=== إعداد ===" -ForegroundColor Cyan
$admin=(Api POST "/auth/login" @{username='admin';password=$AdminPwd} $null $null).B.accessToken
if(-not $admin){ Bad "فشل دخول admin (شغّل bootstrap-e2e أوّلاً)"; exit 1 }
$mk=Get-Random -Minimum 1000 -Maximum 9999
$cid=(Must (Api POST "/companies" @{name="ي سلة $mk";prefix="RB$mk";isActive=$true} $admin $null) 'الشركة').companyId
$oth=(Must (Api POST "/companies" @{name="ي سلة أخرى $mk";prefix="RX$mk";isActive=$true} $admin $null) 'الشركة ٢').companyId
$ent=(Must (Api POST "/entities" @{companyId=$cid;name='وزارة النقل';kind='Both'} $admin $cid) 'الجهة').entityId
$tpl=(Must (Api POST "/templates" @{companyId=$cid;name='قالب';watermarkOpacity=8;marginTop=24;marginRight=40;marginBottom=24;marginLeft=40;pageSize='A4';fontFamily='Amiri';isActive=$true} $admin $cid) 'القالب').templateId
$year=[int](Api GET "/outgoing/numbering-info" $null $admin $cid).B.year
function Num($s){ "RB$mk-$year-$('{0:D5}' -f $s)" }
function Counter(){ [int](Sql "SELECT ISNULL((SELECT LastNumber FROM Counters WHERE CompanyId=$cid AND [Year]=$year AND [Type]='Outgoing'),0)") }
function Draft($s){ (Must (Api POST "/outgoing" @{companyId=$cid;entityId=$ent;templateId=$tpl;date="$year-10-20T00:00:00";headerPhrase='إلى';signatoryName='م';signatoryTitle='م';subject=$s;bodyHtml='<p>نص</p>';amount=$null;currency=$null;exchangeRate=$null;bodyJson=$null} $admin $cid) 'المسودّة').outgoingId }
function Approve($id,$replies){ (Must (Api POST "/outgoing/$id/approve" @{replyToIncomingIds=@($replies|?{$_})} $admin $cid) 'الاعتماد').number }
function Inc($s){ (Must (Api POST "/incoming" @{companyId=$cid;receivedDate="$year-09-20T00:00:00";entityId=$ent;subject=$s;receiveMethod='Manual'} $admin $cid) 'الوارد').incomingId }
function DropRow($u,$t=$admin){ (Api DELETE $u $null $t $cid).S }
function Bin($kind,$q,$t=$admin,$c=$cid){ (Api GET "/recycle-bin?kind=$kind$(if($q){"&search=$(E $q)"})" $null $t $c) }
function Restore($kind,$id,$why='حُذف خطأً',$t=$admin,$c=$cid){ Api POST "/recycle-bin/$kind/$id/restore" @{reason=$why} $t $c }
$i1=Inc 'وارد أوّل'; $i2=Inc 'وارد ثانٍ'
$a=Draft 'كتاب تأمين المركبات'; $nA=Approve $a @($i1,$i2)
$b=Draft 'كتاب ثانٍ'; $nB=Approve $b $null
Expect "كتابان معتمدان، والأوّل يردّ على واردَين" "$nA/$nB/$(Sql "SELECT COUNT(*) FROM BookReplies WHERE OutgoingId=$a")" "$(Num 1)/$(Num 2)/2"

Write-Host "`n=== ١) الرقم شاغر ⟵ يعود به، والروابط معه ===" -ForegroundColor Cyan
Expect "حذف الأوّل" (DropRow "/outgoing/$a") 204
$l=Bin 'Outgoing' 'تامين'
Expect "🔎 يظهر في السلة بالبحث العربي" "$($l.S)/$(@($l.B.items).Count)/$($l.B.items[0].number)" "200/1/$nA"
Expect "   ومَن حذفه، وبلا تنبيه رقم" "$($l.B.items[0].deletedBy.Length -gt 1)/$($l.B.items[0].note)" 'True/'
Expect "🔴 بلا سبب ⟵ 400" (Restore 'Outgoing' $a ' ').S 400
$r=Restore 'Outgoing' $a
Expect "الاستعادة برقمه" "$($r.S)/$($r.B.keptNumber)/$($r.B.number)" "200/True/$nA"
Expect "🔴 والرابطان عادا" (Sql "SELECT COUNT(*) FROM BookReplies WHERE OutgoingId=$a") 2
Expect "   والواردان يعرضان ردّهما" "$(@((Api GET "/incoming/$i1" $null $admin $cid).B.replies).Count)" 1
$d=(Api GET "/outgoing/$a" $null $admin $cid).B
Expect "   ومعتمدٌ بملفّه" "$($d.status)/$($d.hasPdf)" 'Final/True'
Expect "   والعداد كما هو" (Counter) 2
Expect "   وسجلّ الحركة يذكر السبب" (Sql "SELECT COUNT(*) FROM OutgoingMovements WHERE OutgoingId=$a AND Action='Restored' AND Description LIKE N'%حُذف خطأً%'") 1
Expect "   وسجلّ التدقيق" (Sql "SELECT COUNT(*) FROM AuditLogs WHERE Action='RestoreDeleted' AND EntityType='OutgoingBook' AND EntityId='$a'") 1
Expect "استعادته ثانيةً ⟵ 404" (Restore 'Outgoing' $a).S 404

Write-Host "`n=== ٢) آخر رقم: العداد تراجع ثم يعود ===" -ForegroundColor Cyan
$null=DropRow "/outgoing/$b"; Expect "حذف الثاني ⟵ العداد 1" (Counter) 1
Expect "استعادته برقمه" (Restore 'Outgoing' $b).B.number $nB
Expect "🔴 والعداد ارتفع إلى 2 — فلا يُعطى رقمه لغيره" (Counter) 2
$c=Draft 'ثالث'; Expect "   والتالي 3" (Approve $c $null) (Num 3)

Write-Host "`n=== ٣) الرقم لكتابٍ آخر ⟵ مسودّةٌ بلا رقم ===" -ForegroundColor Cyan
$seal=[string](Sql "SELECT QrContent FROM OutgoingBooks WHERE OutgoingId=$c")
$null=DropRow "/outgoing/$c"; $n=Draft 'أخذ الرقم'; Expect "كتابٌ جديد أخذ الرقم 3" (Approve $n $null) (Num 3)
$it=(Bin 'Outgoing').B.items | ? { $_.id -eq $c }
if($it.note -match 'مسودّة'){ Ok "السلة تنبّه قبل الاستعادة" } else { Bad "التنبيه: «$($it.note)»" }
$r=Restore 'Outgoing' $c
Expect "🔴 يعود بلا رقم" "$($r.S)/$($r.B.keptNumber)/$($r.B.number)" '200/False/'
$d=(Api GET "/outgoing/$c" $null $admin $cid).B
Expect "   مسودّةً بلا ملفٍّ ولا ختمٍ معروض" "$($d.status)/$($d.hasPdf)/$($d.qrContent)" 'Draft/False/'
Expect "   والرقم 3 لصاحبه الجديد وحده" (Sql "SELECT COUNT(*) FROM OutgoingBooks WHERE Number='$(Num 3)'") 1
Expect "   وإصدارٌ محفوظ يذكر رقمه القديم" (Sql "SELECT COUNT(*) FROM DocumentVersions WHERE DocId=$c AND ChangeNote LIKE '%$(Num 3)%'") 1
$v=(Api POST "/verify" @{qrContent=$seal} $null $null).B
Expect "🔴 ورقتُه القديمة ⟵ «سُحب» (لا صادرٌ ولا مزوَّر)" "$($v.verdict)/$($v.foundInDb)" 'Withdrawn/False'
Expect "واعتمادُه يأخذ رقماً جديداً" (Approve $c $null) (Num 4)

Write-Host "`n=== ٤) الوارد · الأرشيف · المهام ===" -ForegroundColor Cyan
$nI=(Api GET "/incoming/$i1" $null $admin $cid).B.incomingNumber
$null=DropRow "/incoming/$i1"; Expect "حذف وارد يفكّ رابطه" (Sql "SELECT COUNT(*) FROM BookReplies WHERE IncomingId=$i1") 0
$r=Restore 'Incoming' $i1
Expect "الوارد يعود برقمه ورابطه" "$($r.S)/$($r.B.number)/$(Sql "SELECT COUNT(*) FROM BookReplies WHERE IncomingId=$i1 AND OutgoingId=$a")" "200/$nI/1"
Expect "   وسجلّ حركته" (Sql "SELECT COUNT(*) FROM MovementLogs WHERE IncomingId=$i1 AND Action='Restored'") 1
# الطرفان محذوفان: يعود الرابط مع آخر مَن يُستعاد — من الجهة التي حُفظ عليها.
$null=DropRow "/outgoing/$a"; $null=DropRow "/incoming/$i2"
$null=Restore 'Outgoing' $a; Expect "الصادر عاد والوارد الثاني ما زال محذوفاً ⟵ رابطٌ واحد" (Sql "SELECT COUNT(*) FROM BookReplies WHERE OutgoingId=$a") 1
$null=Restore 'Incoming' $i2; Expect "   والوارد الثاني عاد" (Api GET "/incoming/$i2" $null $admin $cid).S 200
$ar=(Must (Api POST "/archive" @{companyId=$cid;title='أضبارة'} $admin $cid) 'الأضبارة').archiveId
$null=DropRow "/archive/$ar"; Expect "الأرشيف: غائبٌ ثم يعود" "$((Api GET "/archive/$ar" $null $admin $cid).S)/$((Restore 'Archive' $ar).S)/$((Api GET "/archive/$ar" $null $admin $cid).S)" '404/200/200'
$tk=(Must (Api POST "/tasks" @{title='مهمة';taskType='Individual';priority='Normal';dueDate=(Get-Date).AddDays(3).ToString('yyyy-MM-dd')} $admin $cid) 'المهمة').taskId
$null=DropRow "/tasks/$tk"; Expect "المهام: غائبةٌ ثم تعود" "$((Api GET "/tasks/$tk" $null $admin $cid).S)/$((Restore 'Task' $tk).S)/$((Api GET "/tasks/$tk" $null $admin $cid).S)" '404/200/200'

Write-Host "`n=== ٥) مَن يرى ومَن يستعيد ===" -ForegroundColor Cyan
function U($name,$role,$mods,$co){ $null=Must (Api POST "/users" @{username=$name;password='Bin@12345';fullName=$name;role=$role;isActive=$true;companies=@(@{companyId=$co;modules=$mods;departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false;canManageEmployees=$false;canManagePayroll=$false;canAmendPaidPayroll=$false;canManageTasks=$false})} $admin $null) $name
  $null=Enable-TempPassword $Base $name 'Bin@12345'; return (Api POST "/auth/login" @{username=$name;password='Bin@12345'} $null $null).B.accessToken }
$emp=U "bin_e$mk" 'Employee' @('Outgoing','Incoming') $cid; $mgr=U "bin_m$mk" 'Manager' @('Outgoing','Incoming') $cid; $far=U "bin_f$mk" 'Manager' @('Outgoing') $oth
$null=DropRow "/outgoing/$b"
Expect "🔐 الموظف 403 عرضاً واستعادةً" "$((Bin 'Outgoing' $null $emp).S)/$((Restore 'Outgoing' $b 'سبب كافٍ' $emp).S)" '403/403'
$m=Bin 'Outgoing' $null $mgr
Expect "المدير يرى قسميه وحدهما" "$($m.S)/$(($m.B.counts.kind) -join ',')" '200/Outgoing,Incoming'
Expect "🔐 وقسمٌ لا يملكه ⟵ 403" "$((Bin 'Archive' $null $mgr).S)/$((Restore 'Task' $tk 'سبب كافٍ' $mgr).S)" '403/403'
Expect "🔐 ومديرُ شركةٍ أخرى لا يرى ولا يستعيد" "$(@((Bin 'Outgoing' $null $far $oth).B.items).Count)/$((Restore 'Outgoing' $b 'سبب كافٍ' $far $oth).S)" '0/404'
$i3=Inc 'مؤرشف'; $null=Sql "UPDATE IncomingBooks SET Status=4 WHERE IncomingId=$i3; SELECT 1"; $null=DropRow "/incoming/$i3"
$it=(Bin 'Incoming' $null $mgr).B.items | ? { $_.id -eq $i3 }
Expect "🔐 المؤرشف: المدير يراه ممنوعاً ويُرفض" "$([bool]$it.blocked)/$((Restore 'Incoming' $i3 'سبب كافٍ' $mgr).S)/$((Restore 'Incoming' $i3).S)" 'True/403/200'
Expect "المدير يستعيد صادره" (Restore 'Outgoing' $b 'سبب كافٍ' $mgr).S 200
Expect "🔐 ولا نقطةَ حذفٍ نهائيّ" (Api DELETE "/recycle-bin/Outgoing/$b" $null $admin $cid).S 404

Write-Host "`n=== ٦) استعادتان في اللحظة نفسها ===" -ForegroundColor Cyan
$null=DropRow "/outgoing/$b"; Add-Type -AssemblyName System.Net.Http; [Net.ServicePointManager]::DefaultConnectionLimit=20
$http=New-Object Net.Http.HttpClient; $ts=@(); foreach($k in 1..6){ $q=New-Object Net.Http.HttpRequestMessage 'POST',"$Base/recycle-bin/Outgoing/$b/restore"; $q.Headers.Add('Authorization',"Bearer $admin"); $q.Headers.Add('X-Company-Id',"$cid"); $q.Content=New-Object Net.Http.StringContent '{"reason":"together"}',([Text.Encoding]::UTF8),'application/json'; $ts+=$http.SendAsync($q) }
[Threading.Tasks.Task]::WaitAll($ts); $cs=@($ts|%{[int]$_.Result.StatusCode})
Expect "🔴 واحدةٌ تنجح ولا خطأ خادم" "$(@($cs|?{$_ -eq 200}).Count)/$(@($cs|?{$_ -ge 500}).Count)" '1/0'
Expect "   وسطرُ استعادةٍ واحد" (Sql "SELECT COUNT(*) FROM OutgoingMovements WHERE OutgoingId=$b AND Description LIKE '%together%'") 1

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
