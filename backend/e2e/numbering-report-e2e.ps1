param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_New;Integrated Security=true;TrustServerCertificate=True')
# تقرير الترقيم (ADR-070): كلُّ رقمٍ مفسَّر — مستعمل · فجوة · محذوف · معاد استعماله · يدوي — والحدود والملفّان.
$ErrorActionPreference='Stop'; $pass=0; $fail=0
function Ok($m){ $script:pass++; Write-Host "  [نجح] $m" -ForegroundColor Green }
function Bad($m){ $script:fail++; Write-Host "  [فشل] $m" -ForegroundColor Red }
function Api($m,$u,$b,$t,$c){ $h=@{}; if($t){$h.Authorization="Bearer $t"}; if($c){$h."X-Company-Id"="$c"}
  $p=@{Uri="$Base$u";Method=$m;Headers=$h;ContentType="application/json; charset=utf-8"}
  if($null -ne $b){$p.Body=[Text.Encoding]::UTF8.GetBytes(($b|ConvertTo-Json -Depth 8 -Compress))}
  try{$r=Invoke-WebRequest @p -UseBasicParsing; $j=$null; $raw=$r.Content; if($raw){try{$j=$raw|ConvertFrom-Json}catch{}}; return @{S=[int]$r.StatusCode;B=$j;Raw=$raw}}
  catch{$resp=$_.Exception.Response; $code=if($resp){[int]$resp.StatusCode}else{0}; $ct=''; if($resp){$sr=[IO.StreamReader]::new($resp.GetResponseStream());$ct=$sr.ReadToEnd()}; $j=$null; if($ct){try{$j=$ct|ConvertFrom-Json}catch{}}; return @{S=$code;B=$j;Raw=$ct}}
}
function Expect($label,$actual,$expected){ if("$actual" -eq "$expected"){ Ok $label } else { Bad "$label (المتوقّع $expected والفعلي $actual)" } }
function Sql($sql){ $cn=New-Object System.Data.SqlClient.SqlConnection($Db); $cn.Open()
  try{ $cmd=$cn.CreateCommand(); $cmd.CommandText=$sql; return $cmd.ExecuteScalar() } finally { $cn.Close() } }

$mk=[guid]::NewGuid().ToString('N').Substring(0,6)
Write-Host "=== إعداد: شركةٌ جديدة بعدادٍ صفر ===" -ForegroundColor Cyan
$admin=(Api POST "/auth/login" @{username='admin';password=$AdminPwd} $null $null).B.accessToken
if(-not $admin){ Bad "تعذّر دخول admin — هل شُغّل bootstrap-e2e أولاً؟"; exit 1 }
$prefix="N$((Get-Random -Minimum 100 -Maximum 999))"
$co=Api POST "/companies" @{name="يترقيم $mk";prefix=$prefix;isActive=$true} $admin $null
Expect "إنشاء شركة الترقيم ($prefix)" $co.S 200
$cid=[int]$co.B.companyId
$eid=[int](Api POST "/entities" @{companyId=$cid;name="جهة الترقيم $mk";kind='Both'} $admin $cid).B.entityId
$tplId=[int](Api POST "/templates" @{companyId=$cid;name="قالب $mk";watermarkOpacity=8;marginTop=24;marginRight=40;marginBottom=24;marginLeft=40;pageSize='A4';fontFamily='Amiri';isActive=$true} $admin $cid).B.templateId
$year=[int](Api GET "/outgoing/numbering-info" $null $admin $cid).B.year
function N($s){ "$prefix-$year-$('{0:D5}' -f $s)" }
function Counter(){ [int](Sql "SELECT ISNULL((SELECT LastNumber FROM Counters WHERE CompanyId=$cid AND [Year]=$year AND [Type]='Outgoing'),0)") }
function NewDraft($subject){ [int](Api POST "/outgoing" @{companyId=$cid;entityId=$eid;templateId=$tplId;date="$year-10-20T00:00:00"
  headerPhrase='إلى';signatoryName='المدير';signatoryTitle='المدير العام';subject=$subject;bodyHtml='<p>نص</p>'
  amount=1000;currency='IQD';exchangeRate=$null;bodyJson=$null} $admin $cid).B.outgoingId }
function Approve($id,$manual){ $b=if($null -ne $manual){@{manualSerial=$manual}}else{$null}; Api POST "/outgoing/$id/approve" $b $admin $cid }
function DeleteBook($id){ (Api DELETE "/outgoing/$id" $null $admin $cid).S }
function Check($s){ (Api GET "/outgoing/check-serial?serial=$s" $null $admin $cid).B }


function Rep($kind='Outgoing',$show='Attention',$t=$admin,$c=$cid,$q=''){ Api GET "/reports/numbering?kind=$kind&show=$show$q" $null $t $c }
function Shape($r){ (@($r.B.rows) | % { "$($_.from)$(if($_.to -gt $_.from){"-$($_.to)"}):$($_.type)$(if($_.reused){'*'})" }) -join ' ' }
function Sums($r){ $s=$r.B.summary; "$($s.used)/$($s.gaps)/$($s.deleted)/$($s.reused)/$($s.manual)" }
function FileHead($u,$t=$admin){ $w=Invoke-WebRequest "$Base$u" -Headers @{Authorization="Bearer $t";'X-Company-Id'="$cid"} -UseBasicParsing; $b=$w.Content; if($b.Length -lt 800){ return 'صغير' }; [Text.Encoding]::ASCII.GetString($b[0..3]) }

Write-Host "`n=== ١) السجلّ الفارغ والسليم ===" -ForegroundColor Cyan
$r=Rep; Expect "شركةٌ بلا كتب ⟵ لا سطور ولا فجوات" "$($r.S)/$($r.B.total)/$(Sums $r)" '200/0/0/0/0/0/0'
$a=NewDraft "أ $mk"; $b=NewDraft "ب $mk"; $c=NewDraft "ج $mk"
foreach($x in $a,$b,$c){ $null=Approve $x $null }
$r=Rep; Expect "ثلاثةٌ متتالية ⟵ لا شيء يحتاج تفسيراً" "$($r.B.total)/$(Sums $r)/$($r.B.summary.first)-$($r.B.summary.last)" '0/3/0/0/0/0/1-3'
Expect "   و«الكل» يعرضها" (Shape (Rep 'Outgoing' 'All')) '1:Used 2:Used 3:Used'

Write-Host "`n=== ٢) محذوف · يدوي · فجوة متتالية ===" -ForegroundColor Cyan
$null=DeleteBook $b
$d=NewDraft "د $mk"; $null=Approve $d 7
$r=Rep
Expect "السطور" (Shape $r) '2:Deleted 4-6:Gap 7:Used'
Expect "   والأعداد (مستعمل/فجوات/محذوف/معاد/يدوي)" (Sums $r) '3/3/1/0/1'
Expect "   ومَن حذفه ومتى" "$($r.B.rows[0].who.Length -gt 5)/$($null -ne $r.B.rows[0].at)" 'True/True'
Expect "   ورقمُ المحذوف كاملاً" $r.B.rows[0].number (N 2)
Expect "كلُّ رقمٍ مفسَّر: المجموع = آخر رقم" ($r.B.summary.used+$r.B.summary.gaps+$r.B.summary.deleted) 7
Expect "فلتر الفجوات" (Shape (Rep 'Outgoing' 'Gaps')) '4-6:Gap'
Expect "فلتر المحذوف" (Shape (Rep 'Outgoing' 'Deleted')) '2:Deleted'
Expect "فلتر اليدوي" (Shape (Rep 'Outgoing' 'Manual')) '7:Used'

Write-Host "`n=== ٣) رقمٌ أُعيد استعماله ثم استُعيد صاحبه ===" -ForegroundColor Cyan
$e=NewDraft "هـ $mk"; $null=Approve $e 2
$r=Rep 'Outgoing' 'Reused'
Expect "🔴 الحيّ ثم مَن حمله قبله" (Shape $r) '2:Used* 2:Deleted*'
Expect "   ويُعدّ مرّةً ولا يُعدّ محذوفاً" (Sums (Rep)) '4/3/0/1/2'
Expect "استعادة ب مسودّةً بلا رقم" (Api POST "/recycle-bin/Outgoing/$b/restore" @{reason='حُذف خطأً'} $admin $cid).B.keptNumber 'False'
$r=Rep 'Outgoing' 'Reused'
Expect "🔴 وتاريخُه لا يضيع" (Shape $r) '2:Used* 2:Former*'
Expect "   والموضوع يدلّ عليه" ($r.B.rows[1].title -eq "ب $mk") 'True'
$null=Approve $b $null
Expect "   وبعد اعتماده يذكر رقمه الجديد" ("$((Rep 'Outgoing' 'Reused').B.rows[1].note)" -like "*$(N 8)*") 'True'
$null=DeleteBook $b
Expect "حذفُ آخر رقم ⟵ محذوفٌ فوق العدّاد لا فجوة" "$(Shape (Rep 'Outgoing' 'Deleted'))/$((Rep).B.summary.gaps)/$(Counter)" '8:Deleted/3/7'

Write-Host "`n=== ٤) الوارد ===" -ForegroundColor Cyan
function NewIncoming($s){ $q=Api POST "/incoming" @{companyId=$cid;entityId=$eid;subject=$s;receivedDate="$year-10-20T00:00:00";deliveryMethod='ByHand'} $admin $cid; if($q.S -notin 200,201){ Bad "إنشاء وارد: $($q.S) $($q.Raw)" }; [int]$q.B.incomingId }
$i1=NewIncoming "وارد أ"; $i2=NewIncoming "وارد ب"; $i3=NewIncoming "وارد ج"
$null=Api DELETE "/incoming/$i2" $null $admin $cid
$r=Rep 'Incoming'; Expect "المحذوف مفسَّر" "$(Shape $r)/$(Sums $r)" '2:Deleted/2/0/1/0/0'

Write-Host "`n=== ٥) الحدود ===" -ForegroundColor Cyan
function User($role,$mods){ $u="nr$((Get-Random -Minimum 10000 -Maximum 99999))"; $l=@{companyId=$cid;modules=$mods;departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false}
  $q=Api POST "/users" @{fullName="م $u";username=$u;password='Temp@12345';role=$role;companyId=$cid;companies=@($l)} $admin $cid; if($q.S -notin 200,201){ Bad "إنشاء $role ($($q.S))" }
  $t=(Api POST "/auth/login" @{username=$u;password='Temp@12345'} $null $null).B.accessToken; (Api POST "/auth/change-password" @{currentPassword='Temp@12345';newPassword='Mine@12345'} $t $null).B.accessToken }
$mgr=User 'Manager' @('Reports','Outgoing'); $noRep=User 'Manager' @('Outgoing','Incoming'); $emp=User 'Employee' @('Reports','Outgoing','Incoming')
Expect "مديرٌ بالتقارير والصادر ⟵ الصادر" (Rep 'Outgoing' 'All' $mgr).S 200
Expect "🔐 ولا الوارد" (Rep 'Incoming' 'All' $mgr).S 403
Expect "🔐 مديرٌ بلا التقارير" (Rep 'Outgoing' 'All' $noRep).S 403
Expect "🔐 الموظف محجوب ولو ملك الأقسام" (Rep 'Outgoing' 'All' $emp).S 403
foreach($f in 'pdf','excel'){ Expect "🔐 وملفّ $f محجوبٌ عنه" (Api GET "/reports/numbering/$f" $null $emp $cid).S 403; Expect "🔐 وملفّ $f للوارد عن المدير" (Api GET "/reports/numbering/$($f)?kind=Incoming" $null $mgr $cid).S 403 }
$co2=[int](Api POST "/companies" @{name="يترقيم ٢ $mk";prefix="M$((Get-Random -Minimum 100 -Maximum 999))";isActive=$true} $admin $null).B.companyId
$r=Rep 'Outgoing' 'All' $admin $co2; Expect "🔐 شركةٌ أخرى لا ترى كتب هذه" "$($r.S)/$($r.B.total)" '200/0'
Expect "سنةٌ بلا كتب" "$((Rep 'Outgoing' 'All' $admin $cid '&year=2001').B.total)" 0
Expect "خيارٌ مجهول ⟵ 400" (Rep 'Outgoing' '99').S 400

Write-Host "`n=== ٦) الملفّان · والقراءة لا تغيّر ===" -ForegroundColor Cyan
$before=Counter
Expect "PDF" (FileHead '/reports/numbering/pdf?show=All') '%PDF'
Expect "Excel" (FileHead '/reports/numbering/excel?show=All').Substring(0,2) 'PK'
Expect "PDF الوارد" (FileHead '/reports/numbering/pdf?kind=Incoming') '%PDF'
Expect "العدّاد كما كان" (Counter) $before

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
