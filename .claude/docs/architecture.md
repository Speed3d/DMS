# المعمارية (Architecture)

## نظرة عامة
عميل رفيع (Flutter) ← HTTPS (REST + JWT) ← **ASP.NET Core API مركزي** ← SQL Server + تخزين على القرص. كل منطق العمل في الباك-إند.

```
[Flutter]──HTTPS/JWT──> [Cloudflare Tunnel] ──> [Dms.Api] ──> [Dms.Infrastructure] ──> SQL Server
                         (ADR-016، صفر منافذ)      │                  │
                                                   │                  └─> IFileStorage (قرص السيرفر)
                                                   └─> [Dms.Documents] (QuestPDF / OpenXML / QR ECDSA)
```

## الطبقات
| المشروع | المسؤولية | يعتمد على |
|---|---|---|
| `Dms.Domain` | كيانات، enums، منطق نقي (`FinancialCalculator`، `RoleHierarchy`، `IncomingWorkflow`، `BackupRetention`)، استثناءات المجال | — |
| `Dms.Documents` | توليد PDF (QuestPDF) + Word (OpenXML) + توقيع/تحقق QR (ECDSA P-256) + `IFileStorage` + صور placeholder | — |
| `Dms.Infrastructure` | `AppDbContext`، الخدمات، التهيئة، مصنع التصميم | Domain, Documents |
| `Dms.Api` | Controllers، DTOs، JWT، Swagger، middleware، Seed، `ICurrentUser` | Infrastructure, Domain, Documents |
| `Dms.Spike` | إثبات تقني لـ Phase 0 | Documents |

## تدفّق الطلب
1. الطلب يحمل `Authorization: Bearer <JWT>` (+ `X-Company-Id` للسوبر أدمن).
2. `HttpCurrentUser` يشتق المستخدم/الدور/الشركة من الـ claims.
3. `AppDbContext` يُنشأ scoped ويضبط فلتر الشركة من `ICurrentUser`.
4. الـ Controller يستدعي خدمة؛ الخدمة تطبّق قواعد العمل والصلاحيات.
5. الأخطاء تُرمى كاستثناءات مجال → `ExceptionMiddleware` يحوّلها لأكواد HTTP + JSON.

**ترتيب الأنابيب (الوسطاء):** `UseForwardedHeaders` (أوّلاً — ADR-044) ← `ExceptionMiddleware` ←
`MaintenanceMiddleware` (الاستعادة — يحجب الجميع) ← CORS ← حدّ الطلبات ← `UseAuthentication` ← **`LockdownMiddleware`** (ADR-050 —
بعد المصادقة ليعرف الطالب: السوبر أدمن وحده يمرّ) ← **`PasswordChangeMiddleware`** (ADR-052 — رمزٌ بعلامة `mcp`
لا يمرّ إلا بالتغيير) ← `UseAuthorization` ← الـControllers.

## المصادقة
- `AuthService.LoginAsync`: تحقق BCrypt + قفل بعد فشل + إصدار `TokenPair` (Access JWT + Refresh مجزّأ).
- `RefreshAsync`: تدوير الرمز (إبطال القديم + إصدار جديد).
- **claims التوكن (`DmsClaims`)** — السبعة الأساسية أدناه، **وإلى جانبها علاماتُ الكتابة
  الحسّاسة** `emp_mng` · `pay_mng` · `amd_paid` · **`tsk_mng`** (خرائطُ لكل شركة كذلك):

| Claim | المعنى | المصدر |
|---|---|---|
| `uid` | معرّف المستخدم | — |
| `role` | الدور (+ `ClaimTypes.Role` لـ `[Authorize(Roles=…)]`) | — |
| `cids` | قائمة معرّفات الشركات المسموحة (**جمع**) | ADR-011 |
| `approve` | صلاحية اعتماد الصادر — **خريطة لكل شركة** | ADR-017 |
| `mods` | bitmask أقسام النظام — **خريطة لكل شركة** | ADR-012 · ADR-017 |
| `inc_mng` | صلاحية إدارة حالات الوارد — **خريطة لكل شركة** | ADR-017 |
| `dept` | قسم عمل المستخدم — **خريطة لكل شركة** (الشركات ذات القسم فقط) | ADR-017 |

**الأربعة الأخيرة خرائط بصيغة `شركة:قيمة,شركة:قيمة`** (مثال `mods` = `1:63,2:127`)، يفكّها
`Dms.Domain/PerCompanyClaim.cs` وينتقي `HttpCurrentUser` قيمة **الشركة الفعّالة**. شركة خارج
الخريطة ⇒ لا صلاحية ولا قسم (**فشل مغلق**).

> **لماذا في التوكن لا في القاعدة؟** لأن `AppDbContext` يعتمد على `ICurrentUser`، فلو احتاج
> `ICurrentUser` قاعدةَ البيانات لصار الاعتماد **دائرياً**. هذا القيد هو ما حسم التصميم (ADR-017).

## تعدد الشركات (Row-level)
- فلتر عام: `(!_filterByCompany || x.CompanyId == _companyId) [&& !IsDeleted]`.
- **استثناء `User`:** الفلتر يشمل الشركات المُسندة أيضاً — `CompanyId == cid || AssignedCompanies.Any(c => c.CompanyId == cid)` (ADR-011).
- SuperAdmin بلا شركة فعّالة → بلا فلترة. غير المصادَق → بلا فلترة (لتسجيل الدخول).
- ⚠️ **درس متكرر:** الفلتر يستبعد السوبر أدمن (`CompanyId = NULL`) وقت وجود شركة فعّالة — فأي جلب **لاسم مستخدم للعرض** يحتاج `IgnoreQueryFilters()` (تجاوز مقصود وموثّق في الكود).

## توليد المستند (عند الاعتماد)
1. `OutgoingService.ApproveAsync` داخل `ExecutionStrategy + Transaction`.
2. `NumberingService.NextSerialAsync` (قفل `UPDLOCK`) → تسلسل آمن، رقم `PREFIX-YEAR-00001`.
3. `BookRenderer.RenderPdfAsync`: يبني الصور (Blob/placeholder) + يوقّع QR (ECDSA) + ينشئ PDF (QuestPDF).
4. حفظ PDF في `IFileStorage` → `GeneratedPdfBlobKey`. تخزين `QrContent`/`QrSignature`.

## أداء توليد المستندات
- صور القالب (ترويسة · تذييل · علامة مائية بعد تطبيق الشفافية) تُخزَّن مؤقتاً في
  `TemplateAssetCache` (**singleton** — `BookRenderer` scoped فلا يصلح لحملها).
- **آمن بلا إبطال يدوي:** مفتاح التخزين يحمل `Guid` فريداً لكل رفع، فالصورة الجديدة تُنتج
  مفتاحاً جديداً والمدخل القديم لا يُستعلَم عنه. الشفافية تدخل في مفتاح العلامة المائية.
- **قياس:** توليد معاينة 2115 ⇒ **1495 مللي**. الباقي هو تخطيط QuestPDF وتضمين الخطوط العربية.
  ⚠️ **ومنذ ADR-057 صارت المعاينة في المحرّر تلقائية** بعد توقّف الكتابة 1.8 ثانية — **طلبٌ واحد لا طلبٌ لكل حرف**، وطلبٌ أثناء آخر يُصفّ
  ولا يتزاحم، والتلقائية لا تُنشئ جهةً جديدة. (فاتورة 74 صفّاً ~1.5 ثانية · جدول 300 بند في `outgoing-tables-e2e`.)

## التحقق من ختم QR والمسح بالكاميرا (ADR-043 · ADR-061)
- **الحكم في موضعٍ واحد**: `Dms.Infrastructure/Documents/PublicBookVerifier` — تناديه **صفحة الهاتف العامّة** (`GET /v/{token}`) **ونقطة التحقق الداخلية**
  (`POST /api/verify` حين يكون المدخل رابطاً). ثلاث حالات: Genuine · Withdrawn · Tampered.
- **الكاميرا في المتصفّح وحده**: `app/lib/core/qr_scan/` بتصديرٍ شرطيّ (`qr_scan_web.dart` ⟷ `qr_scan_stub.dart`) — `getUserMedia` + canvas +
  **`jsQR` محفوظٌ في `app/web/jsqr/jsQR.js`** يُحمَّل عند أوّل مسح. **والقراءة على الجهاز**؛ الخادم يتلقّى النصّ.
- ⚠️ **الكاميرا الحيّة تحتاج سياقاً آمناً (`https` أو `localhost`)**، و«التقاط صورة» (حقل ملف) لا يحتاجه.

## الجداول داخل الصادر (ADR-057)
```
الواجهة (Flutter)                                   الخادم (.NET)
core/book_table/   النموذج Bt* · BtOps (نقيّة)      Dms.Domain/BookTables/  BookTable · BookTableCodec ·
                   BtFormulas · BtJson · BtPaste ·                          BookTableRules · TableFormulas ·
                   table_calc (BtRational ·                                 ArabicNumberWords · BookTableDiff ·
                   BtExpression) · BtFormulaText                            Rational · TableExpression (ADR-060)
widgets/book_table/ BtGrid (دمجٌ عموديّ) ·          Dms.Infrastructure/Documents/BookTablePrintMapper
                   BtTableView · BtEditorHub ·        ⟵ يجسر (Documents لا يعرف Domain)
                   BtTableEditor · Toolbar · Dialogs · BtFormulaBar
screens/outgoing_editor_screen  (الشاشة الواحدة)    Dms.Documents/  PrintTable · HtmlToQuestPdf (فقراتٌ مشتركة +
widgets/book_paper · book_pdf_view                                  جداول) · PdfGenerator · Word/{WordExporter,
                                                                    WordHtml, WordTables, WordImages}
```
- **مصدرٌ واحد بصورتين**: Delta المحرّر (`BodyJson`) يحمل الجدول **بـDelta كل خلية**، و`BodyHtml` يحمله **وسماً واحداً بـ`html` كل خلية**
  — والخادم لا يفهم Delta ولا يحتاج.
- **الخادم حَكَم الطباعة**: يفحص كل جدولٍ في الإنشاء والتعديل والمعاينة (`ValidateBody`) **ويعيد حساب الجمع والحروف عند كل طباعة**.
- **المعادلات (ADR-060)**: `Rational`/`TableExpression` في `Dms.Domain/BookTables` **ومرآتهما** `BtRational`/`BtExpression` في
  `core/book_table/table_calc.dart` — **كسرٌ دقيق في الطرفين** (`BigInteger` ⟷ `BigInt`) فيتطابق ما يُريه المحرّر وما يطبعه الخادم رقماً برقم،
  **وأمثلةٌ مشتركة** (`backend/Dms.Tests/Fixtures/table-calc-vectors.json`) يقرؤها اختبار الطرفين. `TableFormulas.Evaluate` يحسب **بالاعتماد لا
  بالموضع** (Σ والمعادلات والأعمدة المحسوبة والحروف) والدائرة خطأ. والمحرّر يعرض المراجع بحروف الأعمدة وأرقام الصفوف (`table_formula_text.dart`)
  ويكتبها في **شريط المعادلة** (`BtFormulaBar` · `BtFormulaSession` في `BtEditorHub`): النقر على خليةٍ والشريط مفتوح **يُدرج مرجعها**.
- **خلية الجمع والحروف** (والمعادلة وخلية العمود المحسوب) تُرسَل **غلافَ تنسيقها فارغاً** (`<p><strong><span style="font-size: 14pt"></span></strong></p>`) والخادم يُدرج
  النصّ في أعمق وسمٍ فارغ (`TableFormulas.WithText`) فيرثه.
- **المحرّر (`BtEditorHub`)** يحمل التحديد والخلية المفتوحة **خارج شجرة Quill** — لأن Quill يعيد بناء البلوك مع كل تغيير — ومحرّرَ خليةٍ
  **واحداً** للجلسة ينتقل بمفتاحه العامّ. ⚠️ **ودروس محرّرٍ داخل محرّر** (أفعالٌ «قابلة للتجاوز» · نقرةٌ «شفّافة» · `ignoreFocus` لا يعيد البناء ·
  دمج التراجع · لصق الويب يمرّ بالمتصفّح) — في ADR-057 بتفصيلها.
- 🔴 **المؤشّر على الجدول للجدول وحده (ADR-058)**: `Listener` في جذر الجدول يعلن `hub.tablePointer` ومحرّر النصّ **يتخلّى** عن
  النقرة (`onTapUp`/`onTapDown` = `true`) ومؤشّره يختفي ما دام جدولٌ نشطاً · النقر والسحب يحدّدهما المحرّك بفحص الإصابة (`BtCellRef`) ·
  و**ارتفاع الشريط فوق الورقة يُعوَّض بالتمرير** فلا تقفز تحت الفأرة. **والعارض يتجدّد لكل ملفّ** (`printing` تُهمل الجديد أثناء الرسم).
- **الورقة بخطوط الطباعة نفسها** (`assets/fonts` = `Dms.Documents/Assets/Fonts` بايتاً ببايت — حارسٌ يقارنهما) تُحمَّل عند فتح المحرّر.

## التعديل بعد الاعتماد
- لقطة JSON للنسخة الحالية في `DocumentVersions` (VersionNo تصاعدي) + تزامن متفائل (`RowVersion`) + إعادة توليد PDF/QR. الرقم يبقى ثابتاً.

## دورة حياة الوارد والأقسام
- **الحالات** تتغيّر عبر **مصفوفة مغلقة** في `Dms.Domain/IncomingWorkflow.cs` (ADR-013) — لا انتقال خارجها.
- **الإحالة** تُسنِد الكتاب إلى **قسم واحد أو أكثر** عبر جدول `IncomingAssignment` (ADR-018 — حلّ محلّ عمود `DepartmentId` المفرد). تراكمية: تُضيف ولا تُزيح.
- **قاعدة الرؤية** في `IncomingService.Query` — الموظف/القارئ يرى ثلاثة أنواع:
  ① ما استلمه · ② ما أُحيل **لقسمه** (ADR-015 — وهذا ما يجعل الإحالة إسناداً لا نصّاً) · ③ **ما أحاله هو بنفسه** (ADR-018 — قاعدة متابعة: لا يختفي من قائمته عملٌ باشره).

## وحدة المهام (ADR-037)
- **قاعدة الرؤية في `TaskService.Query()` وحدها**: الأدوار الثلاثة العليا وصاحبُ
  `CanManageTasks` يرون كل مهام الشركة؛ وغيرُهم يرى ما هو **مسؤولٌ عنه أو أنشأه أو أُسند
  لقسمه أو هو مشاركٌ فيه**. **والمرفقات تنادي هذه الدالة ولا تنسخها** (نفس مبدأ عدسة
  الأرشيف — ADR-021).
- **الانتقالات بمصفوفةٍ مغلقة** (`TaskWorkflow`) على سابقة `IncomingWorkflow`.
- 📅 **«الموعد يومٌ لا لحظة»** — `Dms.Domain/LocalClock.cs` يُنتج تواريخ `Unspecified`.
  ⚠️ **درسٌ معمَّم:** `DateTime.UtcNow` يورّث `Kind = Utc` صامتاً، فتخرج التواريخ التقويمية
  بصيغتين مختلفتين على السلك (`…Z` بعد الكتابة، بلا `Z` بعد القراءة).

## الخدمات الخلفية (`BackgroundService`)
| الخدمة | الدورة | ماذا تفعل |
|---|---|---|
| `BackupScheduler` | كل دقيقة | تقرأ الجدول وتنسخ (**قراءةٌ وملفات** — لا تكتب بيانات أعمال) |
| `TaskBackgroundService` (ADR-039) | **كل ساعة** | **تصعيد المتأخّر · تذكير المستحقّ · توليد المتكرّرة** + تنظيف الإشعارات كل 24 دورة |

🔴 **وأخطر ما في النطاق الخلفي: `ICurrentUser` بلا `HttpContext`** ⇒ `IsAuthenticated = false`
⇒ **`_filterByCompany = false`** ⇒ العزل الصفّي **مُعطَّل تماماً**. فأي خدمة خلفية تقرأ أو تكتب
عبر `AppDbContext` **يجب أن تُجمّع بـ`CompanyId` صراحةً** — وإلا وصل تصعيدُ شركةٍ مديري أخرى.
- **الحالة في القاعدة لا في الذاكرة** (أعمدةٌ على `DmsTask`) لأن الـAPI خدمة ويندوز تُعاد كثيراً.
- **حارس الصيانة أوّل سطرٍ في الحلقة** (`maintenance.IsActive`) — أثناء الاستعادة تكون القاعدة
  في وضع مستخدمٍ واحد.
- **`try/catch` حول الدورة كلّها** — فالحلقة التي تموت بخطأ دورة توقف التصعيد **بصمت**.

## العمليات الطويلة خارج الطلب (ADR-049)
**خلف Cloudflare يُقطع كلُّ طلبٍ لا يردّ خلال ~100 ثانية، ويُرفض كلُّ طلبٍ فوق 100 ميغابايت.**
فالنسخ والمرآة والاستعادة وحذف الشركة **تبدأ وتعود بـ202**، وتجري في `IBackgroundJobs`:
- **نطاق DI جديد** بـ**لقطةٍ من هوية البادئ** (`CurrentUserOverride` يُضبط **قبل** حلّ أيّ خدمة —
  `AppDbContext` يبني فلتر الشركة في مُنشئه).
- **قفلٌ حصريّ واحد** تحترمه النسخة المجدولة أيضاً (`TryBeginExclusive`).
- **الحالة في الذاكرة** (الاستعادة تستبدل القاعدة) — وتضيع بإعادة التشغيل فتقولها الواجهة.
- **الاستعادة لا تُلغى بعد دخول الصيانة**؛ والإلغاء عند إيقاف الخدمة **قبلها** فقط.
- **الحالة النهائية تُعلَن آخراً — بعد تحرير القفل** (`volatile`): مَن يرى «انتهت» يجد القفل حرّاً.
- الواجهة تتابع بـ`watchJob` — **وأثناء الصيانة تسأل `/system/status` العامّة وحدها**.
- **قاعدةٌ لما يأتي:** أيُّ عمليةٍ قد تتجاوز دقيقةً مع بياناتٍ حقيقية **تُبنى خلفيةً من أوّلها**،
  وأيُّ رفعٍ قد يتجاوز 40 ميغابايت **يُقسَّم** — وكلاهما لا يظهر على جهاز التطوير.

## إيقاف النظام عن المستخدمين (ADR-050)
- `ISystemControl` (singleton): الحالة في **ملفّ `system-control.json` بجوار مجلد التخزين** (`SystemControlPath`) —
  تبقى بعد إعادة التشغيل ولا تمسحها الاستعادة؛ كتابةٌ ذرّية · **ملفٌّ تالف يفشل مغلقاً** · و`SystemControlWatcher`
  يلتقط تغيير أمر `Dms.Api.exe maintenance on|off|status` والخدمة تعمل.
- `LockdownMiddleware`: 503 بـ`{ maintenance, lockdown }` لغير السوبر أدمن، والمستثنى في `Dms.Domain/SystemAccess.cs`.
  الدخول يُرفض **بعد** كلمة المرور بلا عدّ، والتجديد **قبل** التدوير. والخدمتان الخلفيتان تتخطّيان دورتهما.
- **مستقلٌّ عن صيانة الاستعادة** (`IMaintenanceState` في الذاكرة) — فلا تُنهي الاستعادةُ الإيقافَ.
- الواجهة: `systemStatusProvider` يستطلع كل 30 ثانية · `SystemShell` طبقةٌ **فوق** الشاشة لا بدلها + شريط الإعلان
  + تذكيرٌ أحمر للسوبر أدمن · **فشلُ التجديد بانقطاعٍ أو 5xx انتظارٌ لا خروج** · وتحديث الصفحة عند تغيّر `APP_BUILD`.

## حماية ما يُكتب ومنع التكرار (ADR-051)
- الواجهة: `FormDraftStore` (Hive — مسوّدةٌ **بصاحبٍ وشركة**، والملفات في `LazyBox` ≤ 25 ميغابايت) +
  `DraftAutosaver` (مقارنةٌ كل 3 ثوانٍ) في نماذج الصادر والوارد والمهام · «مسوّداتي» · تنبيهٌ ومراجعة لا إرسال صامت.
- الخادم: ترويسة `Idempotency-Key` على `POST` الجهة والصادر والوارد والمهمة ⟵ `IdempotencyService` **يحجز أوّلاً**
  بفهرسٍ فريد `(UserId, Key)` في `ClientRequest`، فالطلب المكرَّر يعيد الكيان نفسه. تنظيفٌ بعد 30 يوماً.

## الكلمة المؤقتة (ADR-052)
- `MustChangePassword` يصير علامة `mcp` في الرمز ⟵ `PasswordChangeMiddleware` + `Dms.Domain/PasswordChangeGate.cs`:
  لا يمرّ إلا التغيير والخروج و`/auth/me` والتجديد وحالة النظام. التغيير يعيد `AuthResponse` جديداً **ويُلغي رموز
  التجديد الأخرى**، وإعادةُ تعيين المدير كذلك.

## استعادة نسخةٍ من جهاز المستخدم (ADR-055)
- **رفعٌ ثم فحصٌ ثم استعادة — ثلاث خطوات لا واحدة**: `BackupUploadService` يستقبل قطعاً ≤ 32 ميغا إلى
  `BackupDir/uploads` (القرص لا الذاكرة) ⟵ `BackupService.ImportUploadedAsync` في الخلفية (ترويسة `RESTORE HEADERONLY` ·
  `BackupCompatibility`) ⟵ `BackupRecord` بنوع `Uploaded` ⟵ **الاستعادة بالطريق القائم** (`RestoreAsync`).
- **`backup-info.json` في كل أرشيفٍ ومرآة** (الإصدار · آخر مهاجرة · إصدار SQL)، **و`EnsureCompatibleAsync` قبل كل استعادة**.

## ما أُضيف في دفعات 2026-12-22 (ADR-065 … 072) — أين يقع كلُّ شيء
| الموضوع | القاعدة (Domain) | التنفيذ |
|---|---|---|
| الدخول والقفل | `LoginLockout` · `PasswordResetRules` | `Auth/LoginGuard` · `IAuthService.ConfirmPasswordAsync` |
| محتوى الملفات | `FileContentRules` | كلُّ نقطة رفع |
| البحث | `ArabicSearch` | `Persistence/TextSearch` (داخل الاستعلام) · `BodySearch` محفوظٌ موحَّداً · `arabic_search.dart` |
| سلة المحذوفات | — | `RecycleBinService` للقائمة، والاستعادة في خدمة كل قسم بجوار حذفه |
| قفل الخمول | — | `core/idle_lock.dart` فوق الملّاح في `SystemShell` · `POST /auth/unlock` |
| تقرير الترقيم | `NumberingAudit` | `NumberingReportService` (والحدّ فيها لا على النقطة) |
| القائمة البيضاء | `NetworkAccess` · `SystemAccess` | `ClientAddress.Of` وحده مصدرُ العنوان |
| تشفير النسخ | `BackupCrypto` (صيغة `.dmsb`) | `BackupKeyStore` · `BackupDrives` · `BackupService` · ومشروع `Dms.BackupTool` |

| `Setup.exe` والمراحل (ADR-073) | — | `DMS-Toolkit/setup` فوق `scripts/dms-setup.ps1` و`_dms-common.ps1` |
| عنوان المكتب | `NetworkAccess.NextOffice` | `OfficeAddressProbe` · `OfficeAddressWatcher` |
| الدخول المباشر | — | `Dms.Api/Lan/LanEndpoint` (منفذ 443: الواجهة والـAPI) · `Dms.Infrastructure/Lan` (الشهادة وACME) — قسم `Lan` في الإعداد |

- **ملف حالة النظام** (بجوار مجلد التخزين) صار يحمل: الإيقاف والإعلان · مدّة القفل · القائمة البيضاء. و`backup-encryption.json` بجواره منفصل.
  🔴 **لا في القاعدة** — الاستعادة تستبدلها.

## وضع الصيانة (أثناء استعادة نسخة — ADR-014)
- `IMaintenanceState` + `MaintenanceMiddleware`: أثناء الاستعادة تُرفض كل الطلبات بـ **503**، عدا `GET /api/system/status` الذي يبقى مجيباً ليعرف العميل متى عاد النظام.
- بعد `RESTORE` تلزم ثلاث خطوات وإلا فشلت أول كتابة: `ClearAllPools()` ← `MigrateAsync()` ← `ChangeTracker.Clear()`.

## الإنتاج (سيرفر داخلي — ADR-016)
- **لا Azure:** `LocalFileStorage` يبقى كما هو (قرص السيرفر)، ومفاتيح JWT/QR تُولَّد على السيرفر وتُحمى بـ BitLocker + NTFS بدل Key Vault.
- الـAPI **خدمة ويندوز** (`UseWindowsService`)، والوصول عبر **Cloudflare Tunnel** (HTTPS تلقائي، صفر منافذ مفتوحة).
- تجريد `IFileStorage` يبقى قائماً — لو عاد قرار السحابة يوماً، يكفي تطبيق جديد للواجهة بلا تغيير في الخدمات.
