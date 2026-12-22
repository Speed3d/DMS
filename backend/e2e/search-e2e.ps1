param([string]$AdminPwd='Admin@12345', [string]$Base='http://localhost:5091/api',
      [string]$Db='Server=.;Database=DmsE2E_New;Integrated Security=true;TrustServerCertificate=True')
# ════════════════════════════════════════════════════════════════════════════════════════
#  البحث العربي الموحّد (ADR-067) على قاعدةٍ حقيقية — فالتوحيد يجري داخل SQL ولا يراه اختبار الوحدة.
#  يُنشئ شركةً خاصّة («ي…») كي لا يغيّر «أوّل شركتين أبجدياً» اللتين تعتمد عليهما السكربتات الأخرى.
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
function E($s){ [uri]::EscapeDataString($s) }
function Find($path,$q,$in,$tok,$c){ $u="$path$(if($path.Contains('?')){'&'}else{'?'})search=$(E $q)"; if($in){ $u+="&searchIn=$in" }; $r=Api GET $u $null $tok $c; if($r.S -ne 200){ return @() }; $x=$r.B; if($x -and $x.PSObject.Properties['items']){ $x=$x.items }; return ,@($x | Where-Object { $_ }) }
function Sql0(){ $cn=New-Object Data.SqlClient.SqlConnection $Db; $cn.Open(); try{ $cm=$cn.CreateCommand(); $cm.CommandText='SELECT COUNT(*) FROM OutgoingBooks WHERE BodySearch IS NULL'; return $cm.ExecuteScalar() } finally { $cn.Close() } }
function N($path,$q,$in){ return (Find $path $q $in $admin $cid).Count }

Write-Host "`n=== إعداد ===" -ForegroundColor Cyan
$admin=(Api POST "/auth/login" @{username='admin';password=$AdminPwd} $null $null).B.accessToken
if(-not $admin){ Bad "فشل دخول admin (شغّل bootstrap-e2e أوّلاً)"; exit 1 }
$mk=Get-Random -Minimum 1000 -Maximum 9999
$cid=(Must (Api POST "/companies" @{name="ي بحث $mk";prefix="SR$mk";isActive=$true} $admin $null) 'الشركة').companyId
$oth=(Must (Api POST "/companies" @{name="ي بحث أخرى $mk";prefix="SX$mk";isActive=$true} $admin $null) 'الشركة الثانية').companyId
$ins=(Must (Api POST "/entities" @{companyId=$cid;name='شركة التأمين الوطنية';kind='Both'} $admin $cid) 'الجهة').entityId
$min=(Must (Api POST "/entities" @{companyId=$cid;name='وزارة النقل';kind='Both'} $admin $cid) 'الجهة').entityId
$tpl=(Must (Api POST "/templates" @{companyId=$cid;name="قالب";watermarkOpacity=8;marginTop=24;marginRight=40;marginBottom=24;marginLeft=40;pageSize='A4';fontFamily='Amiri';isActive=$true} $admin $cid) 'القالب').templateId
function Draft($subject,$body,$ent,$date){ @{companyId=$cid;entityId=$ent;templateId=$tpl;date="$($date)T00:00:00";headerPhrase='إلى';signatoryName='المدير';signatoryTitle='المدير';subject=$subject;bodyHtml=$body;amount=$null;currency=$null;exchangeRate=$null;bodyJson=$null} }
$table='{"id":"t1","headerRows":0,"cols":[{"id":"k0","weight":1}],"rows":[{"id":"r1","cells":[{"id":"c1","html":"<p>مضخّة غاطسة</p>"}]}]}'
$b1='<p>نحيطكم علماً بأن <strong>التَّجْهِيزات</strong> وصلت</p><div data-dms-table="'+[Net.WebUtility]::HtmlEncode($table)+'"></div>'
$o1=(Must (Api POST "/outgoing" (Draft 'تجديد عقد تأمين المركبات رقم ٢٥' $b1 $ins '2026-11-24') $admin $cid) 'الصادر ١').outgoingId
$o2=(Must (Api POST "/outgoing" (Draft 'إدارة شؤون المباني' '<p>نصٌّ عاديّ</p>' $min '2026-10-05') $admin $cid) 'الصادر ٢').outgoingId
Ok "شركةٌ خاصّة وكتابان"

Write-Host "`n=== ١) أشكال الكتابة ===" -ForegroundColor Cyan
Expect "🔴 «تامين» تجد «تأمين»" (N '/outgoing' 'تامين') 1
Expect "🔴 «شركه» تجد «شركة» (الجهة)" (N '/outgoing' 'شركه') 1
Expect "🔴 «25» تجد «٢٥»" (N '/outgoing' '25 تأمين') 1
Expect "«اداره شوون» تجد «إدارة شؤون»" (N '/outgoing' 'اداره شوون') 1
Expect "والتشكيل لا يمنع" (N '/outgoing' 'تَأمِين') 1
Expect "كلُّ الكلمات بأيّ ترتيب" (N '/outgoing' 'المركبات تجديد') 1
Expect "   وكلمةٌ ناقصة تمنع" (N '/outgoing' 'المركبات غائبة') 0
Expect "العبارة بين علامتَي تنصيص بترتيبها" "$(N '/outgoing' '"عقد تأمين"')/$(N '/outgoing' '"تأمين عقد"')" '1/0'
Expect "بحثٌ فارغ يعيد الكل" (N '/outgoing' '  ') 2

Write-Host "`n=== ٢) SQL يوحّد كما يوحّد الكود (الأمثلة المشتركة) ===" -ForegroundColor Cyan
$vec=Get-Content "$PSScriptRoot\..\Dms.Tests\Fixtures\arabic-search-vectors.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$i=0; $miss=@()
foreach($v in $vec.fold){ if(-not $v[1]){ continue }; $i++
  $null=Must (Api POST "/outgoing" (Draft "بداية$i $($v[0]) نهاية$i" '<p>م</p>' $min '2026-01-01') $admin $cid) 'مثال'
  # العبارة كاملةً بحدّيها: فلو أبقى SQL حرفاً كان يجب حذفه، أو لم يبدّل حرفاً، لم تطابق.
  if((N '/outgoing' "`"بدايه$i $($v[1]) نهايه$i`"" 'subject') -ne 1){ $miss+=$v[1] } }
if($miss.Count -eq 0){ Ok "$i مثالاً متطابقاً" } else { Bad "اختلف SQL عن الكود في: $($miss -join ' | ')" }

Write-Host "`n=== ٣) «البحث في» ===" -ForegroundColor Cyan
Expect "الموضوع وحده: كلمةٌ في الجهة لا تُحسب" "$(N '/outgoing' 'الوطنية' 'subject')/$(N '/outgoing' 'الوطنية' 'entity')" '0/1'
Expect "التاريخ يوماً بالصيغتين" "$(N '/outgoing' '2026/11/24' 'date')/$(N '/outgoing' '٢٤/١١/٢٠٢٦' 'date')" '1/1'
Expect "   وشهراً" (N '/outgoing' '2026/10' 'date') 1
Expect "   وما ليس تاريخاً لا يعيد شيئاً" (N '/outgoing' 'كتاب' 'date') 0
Expect "وفي «الكل» يعمل التاريخ الكامل" (N '/outgoing' '24/11/2026') 1
Expect "حقلٌ لا وجود له ⟵ 400" (Api GET "/outgoing?search=x&searchIn=salary" $null $admin $cid).S 400

Write-Host "`n=== ٤) متن الكتاب ===" -ForegroundColor Cyan
$r=Find '/outgoing' 'تجهيزات' $null $admin $cid
Expect "كلمةٌ في المتن تجد الكتاب" "$($r.Count)/$($r[0].outgoingId)" "1/$o1"
if($r[0].matchHint -match '^المتن: ' -and $r[0].matchHint -match 'وصلت'){ Ok "   ومعها مقتطفٌ يشرح السبب" } else { Bad "   المقتطف: «$($r[0].matchHint)»" }
Expect "وكلمةٌ في خلية جدول" (N '/outgoing' 'مضخه غاطسه') 1
Expect "ولا يُبحث في الوسوم" "$(N '/outgoing' 'strong')/$(N '/outgoing' 'headerRows')" '0/0'
Expect "ولا مقتطف حين تظهر الكلمة في الموضوع" ((Find '/outgoing' 'المركبات' $null $admin $cid)[0].matchHint) ''
$cur=(Api GET "/outgoing/$o2" $null $admin $cid).B
$ed=Draft 'إدارة شؤون المباني' '<p>أُضيفت كلمة زرافة</p>' $min '2026-10-05'; $ed.Remove('companyId'); $ed.rowVersion=$cur.rowVersion
$null=Must (Api PUT "/outgoing/$o2" $ed $admin $cid) 'التعديل'
Expect "بعد تعديل المتن: الجديد يُوجد والقديم لا" "$(N '/outgoing' 'زرافه' 'body')/$(N '/outgoing' 'عادي' 'body')" '1/0'
Expect "   ولا كتابَ بلا نصٍّ معبَّأ" (Sql0) 0

Write-Host "`n=== ٥) رموزٌ خاصّة ليست بدائل ===" -ForegroundColor Cyan
Expect "% و _ و [ حروفٌ عاديّة" "$(N '/outgoing' '%')/$(N '/outgoing' '_')/$(N '/outgoing' '[ا')" '0/0/0'
Expect "علامةٌ مفردة لا تكسر الاستعلام" (Api GET "/outgoing?search=$(E "x' OR 1=1 --")" $null $admin $cid).S 200

Write-Host "`n=== ٦) بقيّة الأقسام ===" -ForegroundColor Cyan
$w=(Must (Api POST "/incoming" @{companyId=$cid;receivedDate='2026-09-20T00:00:00';entityId=$ins;subject='مطالبة مالية';receiveMethod='Manual';externalNumber='ص/٧٧';notes='يُراجَع مع المسؤول القانوني'} $admin $cid) 'الوارد').incomingId
Expect "الوارد: الجهة" (N '/incoming' 'التامين') 1
$r=Find '/incoming' 'المسوول' $null $admin $cid
if($r.Count -eq 1 -and $r[0].matchHint -match '^الملاحظات: '){ Ok "الوارد: الملاحظات بمقتطف" } else { Bad "الوارد: $($r.Count) «$($r[0].matchHint)»" }
Expect "الوارد: رقم كتاب الجهة بأرقامٍ هندية" (N '/incoming' '77' 'number') 1
$null=Must (Api POST "/archive" @{companyId=$cid;title='أضبارة العقود القديمة';fromEntityId=$ins;bookNumber='أ-٩'} $admin $cid) 'الأضبارة'
Expect "الأرشيف: العنوان والجهة" "$(N '/archive/lens' 'اضباره')/$(N '/archive/lens' 'التامين' 'entity')" '1/1'
$null=Must (Api POST "/tasks" @{title='متابعة التأمين';taskType='Individual';priority='Normal';dueDate=(Get-Date).AddDays(3).ToString('yyyy-MM-dd')} $admin $cid) 'المهمة'
Expect "المهام" (N '/tasks' 'متابعه التامين') 1
$null=Must (Api POST "/employees" @{profile=@{fullName='أحمد عليّ';fullNameEn='Ahmed Ali';nationalId="7$mk";phone=$null;address=$null;notes=$null;receiptLanguage='Arabic'};employment=@{position='محاسب';positionEn=$null;hireDate='2026-01-01';salaryCurrency='IQD';baseSalary=500000;displayOrder=1}} $admin $cid) 'الموظف'
Expect "الموظفون: الاسم بلا همزة، والإنجليزي، والصفة" "$(N '/employees' 'احمد علي')/$(N '/employees' 'ahmed')/$(N '/employees' 'محاسب')" '1/1/1'

Write-Host "`n=== ٧) البحث لا يوسّع الرؤية ===" -ForegroundColor Cyan
Expect "🔐 شركةٌ أخرى لا ترى شيئاً" (Find '/outgoing' 'تأمين' $null $admin $oth).Count 0
$u="srch$mk"
$null=Must (Api POST "/users" @{username=$u;password='Srch@12345';fullName='باحث';role='Employee';isActive=$true;companies=@(@{companyId=$cid;modules=@('Incoming');departmentId=$null;canApprove=$false;canManageIncoming=$false;canViewAllIncoming=$false;canManageEmployees=$false;canManagePayroll=$false;canAmendPaidPayroll=$false;canManageTasks=$false})} $admin $null) 'المستخدم'
$null=Enable-TempPassword $Base $u 'Srch@12345'; $tu=(Api POST "/auth/login" @{username=$u;password='Srch@12345'} $null $null).B.accessToken
Expect "🔐 موظفٌ بلا قسم الصادر ⟵ 403" (Api GET "/outgoing?search=x" $null $tu $cid).S 403
Expect "🔐 وواردٌ لم يُحَل إليه لا يظهر بالبحث" (Find '/incoming' 'مطالبة' $null $tu $cid).Count 0

Write-Host "`n══════ النتيجة: $pass نجح · $fail فشل ══════" -ForegroundColor $(if($fail){'Red'}else{'Green'})
if($fail){ exit 1 }
