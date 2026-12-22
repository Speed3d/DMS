# نموذج البيانات (Data Model)

> المصدر: `Dms.Domain`. مُطبّق عبر migration `InitialCreate` على SQL Server.

> 🗑️ **المهاجرة 37 (`AddDeletedReplyLinks` — ADR-068):** `DeletedReplyLinks nvarchar(max) NULL` على `OutgoingBooks` و`IncomingBooks` — معرّفات روابط الردّ لحظة الحذف («3,5»)، وتُفرَّغ مع الاستعادة.

> 🔎 **المهاجرة 36 (`AddOutgoingBodySearch` — ADR-067):** `OutgoingBooks.BodySearch nvarchar(max) COLLATE Latin1_General_100_BIN2 NULL` — نصّ المتن وجداوله موحَّداً للبحث. يشتقّه `AppDbContext`، و`null` = يُعبَّأ عند الإقلاع.

## الكيانات

### Company
`CompanyId, Name, Prefix (فريد), IsActive, CreatedAt` — شركة. `Prefix` يدخل في رقم الكتاب.

### Template
`TemplateId, CompanyId→Company, Name, HeaderImageKey?, FooterImageKey?, WatermarkImageKey?, WatermarkOpacity(0-100), Margin{Top,Right,Bottom,Left}, PageSize, FontFamily, PageNumberAlign, PageNumberOffsetX, PageNumberOffsetY, IsActive, CreatedAt, UpdatedAt` — قالب بالصور (مفاتيح Blob).
- 🆕 **موضع «صفحة X من Y» (ADR-058 — مهاجرة 34 `AddTemplatePageNumberPosition`)**: `PageNumberAlign` نصّ ≤ 10 (`right`·`center`·`left`،
  افتراضاً `center`) · `PageNumberOffsetX` و`PageNumberOffsetY` أعدادٌ بالمليمتر (يميناً وللأعلى موجبة · حتى ±80 و±30 · افتراضاً 0).
  **والافتراض = السلوك السابق** فالقوالب القائمة لا تتغيّر. القواعد في `Dms.Domain/PageNumberPosition.cs`.

### User / UserCompany (تعدد الشركات — ADR-011 · صلاحيات لكل شركة — ADR-017)
- `User`: `UserId, FullName, Username (فريد), PasswordHash, Role(enum), CompanyId? (الشركة **الرئيسية** — دورها افتراضٌ عند غياب ترويسة `X-Company-Id` فقط), IsActive, MustChangePassword, FailedLoginCount, LockedUntil?, CreatedByUserId?, CreatedAt, AssignedCompanies (تنقّل)`.
- `UserCompany`: `UserCompanyId, UserId, CompanyId, Modules (`AppModule` bitmask، افتراضي All — ADR-012), DepartmentId?→Department (SetNull), CanApprove, CanManageIncoming` — إسناد المستخدم لشركة **وحاملُ صلاحياته وقسمه فيها**. فريد على `(UserId, CompanyId)`. الربط صلاحية للسوبر أدمن/رئيس الشركة، ولكل مستخدم غير سوبر أدمن شركة واحدة على الأقل.
  - ⚠️ **الحقول الأربعة كانت على `User`** (قيمة واحدة تسري على كل الشركات) وانتقلت في migration `AddPerCompanyPermissions` (ADR-017). الآن يمكن للموظف أن يدير الصادر والوارد في شركة، والصادر والتقارير في أخرى، ويكون في «المالية» هنا و«الإدارة» هناك.
  - **السوبر أدمن ورئيس الشركة معفيان** من تقييد الأقسام (وصول كامل في كل شركاتهم)؛ والسوبر أدمن قد يكون **بلا إسناد أصلاً**.

### RefreshToken
`RefreshTokenId, UserId, TokenHash (مجزّأ), ExpiresAt, CreatedAt, RevokedAt?`.

> 🔗 **الموظف في أكثر من شركة (ADR-027):** لا كيان ولا عمود جديد — صفٌّ ثانٍ في
> `EmployeeCompany` بشروط عملٍ مستقلّة. و«يعمل أيضاً في» في بطاقته **يُشتقّ** من هذه الصفوف
> ولا يُخزَّن. **دفعةٌ بلا مهاجرة.**

### Employee / EmployeeCompany (الموظفون — ADR-023، migration `AddHrModule`)
- `Employee`: `EmployeeId, FullName, FullNameEn?, NationalId?, Phone?, Address?, PhotoBlobKey?, Notes?, ReceiptLanguage(enum Arabic/English), CreatedByUserId?, CreatedAt, IsDeleted, DeletedByUserId?, DeletedAt?, Companies (تنقّل)` — **بلا `CompanyId`** ليعمل الشخص في شركتين بلا تكرار ملفّه.
  - 🔐 **العزل بفلترٍ عام عبر الإسناد** (نظير `User` تماماً): `!IsDeleted && (!filter || Companies.Any(c => c.CompanyId == active && !c.IsDeleted))`. **كيانٌ بلا `CompanyId` ليس كياناً بلا عزل** — بدون هذا السطر تُقرأ بياناتُ أي موظف في القاعدة.
  - فهرس فريد مفلتر على `NationalId` (`IS NOT NULL AND IsDeleted = 0`) — يمنع ملفّين لشخص واحد.
  - 🔐 **`UserId?` — مفتاح البروفايل الشخصي** (ADR-033، migration `AddEmployeeUserLink`). `null` = موظفٌ بلا حساب (عاملٌ لا يستعمل النظام)، وهي الحالة الشائعة.
    - **فهرس فريد مفلتر** (`UserId IS NOT NULL AND IsDeleted = 0`) يحرس **الاتجاهين**: لا حسابان لبطاقةٍ واحدة (فيقرأ أحدهما راتب الآخر — **تسريبةُ رواتب**)، ولا بطاقتان لحسابٍ واحد (فلا يُعرف أيُّ راتبٍ راتبُه). والقاعدة في **القاعدة** لا في الخدمة وحدها: سباقُ طلبين متزامنين يمرّ من فحص الخدمة ويقف عند الفهرس.
    - ⚠️ **بلا مفتاح أجنبيّ عمداً**: `User` و`Employee` لهما فلتران عامّان مختلفان، ومفتاحٌ أجنبيّ يجعل حذف المستخدم يتعثّر أو يجرّ البطاقة معه. الربط **مرجعٌ ضعيف** يُفكّ يدوياً.
    - ⚠️ **على `Employee` لا على `EmployeeCompany`**: الشخص واحد وحسابُه واحد ولو عمل في شركتين (نظير `NationalId`). ولو وُضع على الإسناد لصار للشخص حسابان في شركتين — وهو ما يناقض `User` نفسه (ADR-011).
- `EmployeeCompany`: `EmployeeCompanyId, EmployeeId→Employee (Cascade), CompanyId, Position, PositionEn?, HireDate, TerminationDate?, TerminationReason?(enum), TerminationNotes?, SalaryCurrency(enum), BaseSalary(18,2), DisplayOrder, IsActive, CreatedByUserId?, CreatedAt, UpdatedAt?, + حقول الحذف الناعم` — شروط العمل **في شركة بعينها**. فريد على `(EmployeeId, CompanyId)` مفلتراً على `IsDeleted = 0`.

### PayrollPeriod / PayrollEntry (كشوف الرواتب — ADR-023/024)
- `PayrollPeriod`: `PeriodId, CompanyId, Year, Month, ExchangeRate?(18,4), WorkingDaysMode(enum Fixed/Calendar), WorkingDays, Status(enum Draft/Paid), PaidAt?, PaidByUserId?, OutgoingBookId?→OutgoingBook (SetNull), ManualBookNumber?, Notes?, CreatedByUserId, CreatedAt, UpdatedAt?, **RowVersion**, + الحذف الناعم` — كشف شهر. فريد على `(CompanyId, Year, Month)` مفلتراً على `IsDeleted = 0`.
  - **لا كيان «سنة»** — السنوات تُشتق بـ`GROUP BY Year`.
  - `RowVersion` لأن الكشف يُحفَظ **دفعةً واحدة**: مستخدمان على الشهر نفسه بلا حارس ⇒ الأخير يمحو عمل الأول صامتاً.
  - `ExchangeRate` **مجمَّد على الفترة** (نفس مبدأ `OutgoingBook.AmountInIqd`)، يُملأ افتراضاً من `ExchangeRate` المركزي.
- `PayrollEntry`: `EntryId, PeriodId→PayrollPeriod (Cascade), EmployeeCompanyId→EmployeeCompany (**Restrict**), CompanyId (منسوخ للفلترة), DisplayOrder, SnapshotName, SnapshotPosition, SnapshotCurrency, SnapshotBaseSalary(18,2), EligibleDays, **EligibleDaysIsManual**, AbsenceDays, BonusAmount?(18,2), DeductionAmount?(18,2), AbsenceDeduction(18,2), AbsenceDeductionIsManual, Notes?, NetSalary(18,2), NetSalaryIqd(18,2), PaymentStatus(enum), PaidByCompanyId?, PaidByCompanyName?, IsNewHire, IsTerminated, TerminationDate?, CreatedAt, UpdatedAt?, + الحذف الناعم`. فريد على `(PeriodId, EmployeeCompanyId)` مفلتراً.
  - حقول `Snapshot*` **لقطة لحظة التوليد** — تغييرُ راتب في آذار لا يُعيد كتابة كشف شباط المُسدَّد.
  - `Restrict` على الإسناد: حذفُ إسنادٍ لا يجوز أن يمحو سطراً في كشف **مُسدَّد**.
  - `AbsenceDeductionIsManual` يصون تعديل المستخدم من أن تمحوه إعادةُ الحساب.
  - `EligibleDaysIsManual` (مهاجرة `AddEligibleDaysIsManual`، 2026-08-05) نظيره للأيام.
    ⚠️ **بلا هذا العلَم كانت الأيام تتجمّد بعد أول حساب**: الخدمة كانت تستنتج «يدويّ» من
    `EligibleDays > 0` وهو صادقٌ على كل سطرٍ حُسِب مرّةً، فيُعاد حساب الصافي بمقامٍ جديد
    وبَسطٍ قديم. **افتراضه `false`** ⇒ الصفوف القائمة تُشفى ذاتياً عند أول حفظ.
  - `NetSalary`/`NetSalaryIqd` **يحسبهما الخادم دائماً ولا يقبلهما من العميل**.

### HrSettings
`SettingsId, CompanyId (فريد), DefaultWorkingDaysMode, DefaultWorkingDays, EndOfServiceEnabled, EndOfServiceRatio(enum), EndOfServiceCustomDays?, CreatedAt, UpdatedAt?` — إعدادات الوحدة لكل شركة. مكافأة نهاية الخدمة **مطفأة افتراضياً**.

### EmployeeLeave / EmployeeLog (الدفعة ٢ — migration `AddHrLeavesAndEndOfService`)
- `EmployeeLeave`: `LeaveId, EmployeeCompanyId→EmployeeCompany (Cascade), CompanyId (منسوخ), LeaveType(enum), FromDate, ToDate, DurationDays (يحسبه الخادم), RequiresApproval, Status(enum Pending/Approved/Rejected), DeductFromSalary, IsSelfRequested, Notes?, CreatedByUserId, CreatedAt, ReviewedByUserId?, ReviewedAt?, ReviewNotes?, + الحذف الناعم`.
  - 🔴 **`IsSelfRequested` (ADR-033) ليس حقلَ زينة**: الطلب الذاتيّ يصل بـ`DeductFromSalary = false` **كغيابِ قرار لا كقرار**، والفرق **لا يظهر في نوع البيانات**. بدون هذا العلَم يوافق المراجع ظانّاً أن الحسم مقرَّر، فيمرّ الافتراض صامتاً ⇒ **إجازةُ شهرٍ بلا راتب تُحتسب مدفوعة**. والقاعدة كلُّها في `Dms.Domain/LeaveDecision.cs`.
  - **بلا موافقة ⇒ `Approved` فوراً** (حالة معلّقة بلا مراجعٍ تبقى معلّقة للأبد)، والتداخل مع إجازة غير مرفوضة **يُرفض (409)**، والمراجعة **مرّة واحدة**.
- `EmployeeLog`: `LogId, EmployeeCompanyId→EmployeeCompany (Cascade), CompanyId, ChangeType(enum), Description (نصّ عربي جاهز), OldValue?, NewValue?, ChangedByUserId, ChangedAt`.
  - `ChangeType` += `UserLinked = 8` · `UserUnlinked = 9` (ADR-033) — **قيمتان جديدتان في عمودٍ قائم، بلا مهاجرة**. والربط يُسجَّل هنا **وفي سجلّ التدقيق معاً**، لأنه يفتح نافذةً على راتب: من يقرأ الملفّ بعد أشهر يجب أن يرى **متى فُتحت ومتى أُغلقت**.
  - **بلا حذف ناعم عمداً** — السجلّ شاهدٌ يُكتب ولا يُعدَّل ولا يُحذف. يُكتب تلقائياً من `EmployeeService` (الراتب · الصفة · الإيقاف · الإنهاء) و`LeaveService` (الإجازات).
- `PayrollEntry` += `EndOfServiceAmount?(18,2)` — تُقبل **لمن انتهت خدمته في هذا الشهر وحده** (وإلا 400)، وتدخل الصافي كمكافأة.

### تعديلات على كيانات قائمة (ADR-023)
- `UserCompany` += **`CanManageEmployees`** و**`CanManagePayroll`** (`bit NOT NULL DEFAULT 0`).
  🔄 كانا علَماً واحداً `CanManageHR` حتى ADR-025 — فُصلا بمهاجرة `SplitHrPermissions`
  **مرتّبة يدوياً** (إنشاء ← نقل ← إسقاط)، لأن سقالة EF اقترحت إعادة تسميةٍ تُفقد
  صاحبَ الصلاحية القديمة نصفَها صامتاً.
- `AppModule` += **`Employees = 128`** (كانت `HR`، **والقيمة محفوظة** فلا تحتاج نقلاً)
  و**`Payroll = 256`** (بتٌّ جديد تمنحه المهاجرة لمن كان يملك 128).
  و**`All` تبقى 127 بلا القسمين عمداً**، و`AllWithHr = 511` للمعفَين.
- `OwnerType` += `Employee = 3` (مستمسكات الموظف).

### ApprovalDelegation
`DelegationId, CompanyId, FromUserId, ToUserId, StartDate, EndDate? (null=دائم), IsActive, CreatedByUserId, CreatedAt`.

### Entity (الجهة) / DocumentType / Department
- `Entity`: `EntityId, CompanyId, Name, Kind(Outgoing/Incoming/Both), Notes?`.
- `DocumentType`: `DocumentTypeId, CompanyId, Name`.
- `Department` (ADR-015): `DepartmentId, CompanyId, Name, IsActive, CreatedAt`. فهرس فريد `(CompanyId, Name)`. وجهة إحالة الوارد ومكان عمل الموظف. الحذف محروس (يُرفض إن كان محالاً إليه كتب واردة).

### ExchangeRate (عام، بلا عزل شركة)
`ExchangeRateId, Currency, Rate(18,4), EffectiveDate, CreatedByUserId, CreatedAt`.

### OutgoingBook (الصادر)
`OutgoingId, CompanyId, Number?, Year?, SerialNo?, Date, EntityId→Entity, Subject, BodyHtml, TemplateId→Template, Status(Draft/Final), Amount?(18,2), Currency?, ExchangeRate?(18,4), AmountInIqd?(18,2), QrContent?, QrSignature?, GeneratedPdfBlobKey?, CreatedByUserId, CreatedAt, ApprovedByUserId?, ApprovedAt?, UpdatedAt?, IsDeleted, DeletedByUserId?, DeletedAt?, RowVersion`.
- فهارس فريدة: `(CompanyId, Year, SerialNo)` و `Number` (حيث ليست null ومفلترة بـ `[IsDeleted] = 0` — ADR-064 عبر migration 35 `FilterOutgoingUniqueIndexesByIsDeleted`) لتمكين إعادة استخدام تسلسل آخر كتاب معتمد ملغي/محذوف ناعماً دون تعارض فرادة.
- **ADR-057 (migration `AddOutgoingBookTypesAndPrintOptions` — 33):** `OutgoingBookTypeId?→OutgoingBookType (Restrict)` ·
  `PrintEntity` · `PrintSubject` · `PageNumbers` (bool — **الافتراض `1` في المهاجرة لا `HasDefaultValue(true)`**: EF لا يُرسل `false`
  حين يساوي الافتراض) · `SignaturePlacement` (int: `LastPage=0` الافتراض للجديد · `StampEveryPage=1` · `EveryPage=2` — **والكتب القائمة
  ضُبطت `2`** فتُطبع كما كانت). **`null` في الطلب = الافتراض في الإنشاء والقائم في التعديل.**
- **الجداول بلا عمودٍ جديد**: بلوكٌ `dms-table` داخل `BodyJson` (Delta كل خلية) · **ووسمٌ واحد في `BodyHtml`**
  `<div data-dms-table="JSON مُهرَّب">` (نموذج `v: 1` بـ`html` كل خلية) — والخادم يقرأ النموذج (`Dms.Domain/BookTables/BookTableCodec`)
  ويفحصه (`BookTableRules`: 30 عموداً · 600 صفّ · 25 جدولاً) ويعيد حساب الجمع عند كل طباعة. حدّ المتن (`OutgoingContentLimits`):
  `BodyHtml` ≤ 4M حرف · `BodyJson` ≤ 6M.
- **معادلات الجداول (ADR-060 — بلا مهاجرة)**: حقلٌ في JSON الجدول نفسه — **`calc: { expr }`** على الخلية (`CellCalc`) **وعلى العمود**
  (`cols[i].calc` — «عمودٌ محسوب» يسري على كل صفوف البنود). **المرجع معرّفٌ لا موضع**: `{cellId}` في معادلة الخلية و`{colId}` في معادلة العمود ·
  العمليات `+ - * /` (وتُقبل `× ÷ −`) والأقواس والأرقام (والهندية). الخلية لا تجمع `calc` مع `formula` أو `words`. **النصّ المحسوب لا يُخزَّن** —
  يُعاد حسابه عند كل طباعة (`TableFormulas.Evaluate`)، والاعتماد يُمنع ما بقي فيه خطأ (`BookTableRules.EnsureNoFormulaErrors`).

### OutgoingBookType (أنواع الصادر — ADR-057، migration 33)
`OutgoingBookTypeId, CompanyId, Name(100)` — فريدٌ على `(CompanyId, Name)` · فلترٌ عام بالشركة · **منفصلٌ عن `DocumentType` (أنواع الوارد)**.
- بذرٌ ثلاثيّ لكل شركة (`DefaultOutgoingBookTypes`: كتاب رسمي · فاتورة · عرض سعر) — بالمهاجرة للقائمة وفي `CompaniesController.Create`
  للجديدة · والكتب القائمة أُسندت إلى «كتاب رسمي».
- الحذفُ يُرفض ما دام كتابٌ **حيّ** يستعمله (409)؛ والمحذوف ناعماً يُفكّ ارتباطه أوّلاً (`Restrict`) · ويُمحى مع الشركة (`CompanyDeletionService`).

### IncomingBook (الوارد)
`IncomingId, CompanyId, IncomingNumber?, Year?, SerialNo?, ExternalNumber?, ExternalDate?, ReceivedDate, ReceivedTime?, EntityId→Entity (الجهة المرسِلة), Subject, DocumentTypeId?, ReceiveMethod(Manual/Mail/Email), ReceivedByUserId, Status(New/InReview/Replied/Closed/Archived), LastAction?, Keywords?, Notes?, Amount?(18,2), Currency?, ExchangeRate?(18,4), AmountInIqd?(18,2), ReplyOutgoingId?→OutgoingBook, CreatedByUserId, CreatedAt, UpdatedAt?, IsDeleted, DeletedByUserId?, DeletedAt?`.
- **الترقيم فوري عند الإنشاء** (بخلاف الصادر الذي يترقّم عند الاعتماد): `{Prefix}-IN-{Year}-{Serial:D5}` عبر `NumberingService` بنوع عدّاد `"Incoming"` — فكل كتاب وارد سجل رسمي منذ لحظته.
- فهارس فريدة: `(CompanyId, Year, SerialNo)` و`IncomingNumber` (حيث ليست null). فهارس بحث: `EntityId`, `Status`, `ReceivedDate`.
- **دورة الحياة:** مصفوفة مغلقة في `Dms.Domain/IncomingWorkflow.cs` (ADR-013) — جديد ← (قيد المراجعة | مغلق) · قيد المراجعة ← (تم الرد | مغلق) · تم الرد ← مغلق · مغلق ← مؤرشف · **مؤرشف نهائي**.
- **الربط بالصادر:** ثنائي الاتجاه — `IncomingBook.ReplyOutgoingId` ↔ `OutgoingBook.ReplyToIncomingId` (علاقة واحد‑لواحد، `SetNull` عند الحذف).
- **الإحالة والرؤية (ADR-018):** الإسناد صار **جدولاً مستقلاً** لا عموداً — انظر `IncomingAssignment` أدناه. الموظف/القارئ يرى: كتبه **+ كتب قسمه + ما أحاله بنفسه**.
- ⚠️ **أُسقط عمودا `DepartmentId` و`FolderName`** في migration `AddMultiDepartmentAssignments` (2026-07-27) بعد **نقل** إسناداتهما إلى الجدول الجديد. `FolderName` كان نسخة مُسطَّحة من اسم القسم فقد آخر معنى لها بتعدّد الأقسام.

### CaseFile (المعاملة — ADR-045، migration `AddCaseFiles`)
`CaseFileId, CompanyId, Title(200), Notes?(1000), CreatedByUserId, CreatedAt, UpdatedAt?, RowVersion, + الحذف الناعم`.
- فلترٌ عام: `(!filter || CompanyId == active) && !IsDeleted` · وفهرس `(CompanyId, Title)`.
- `IncomingBook` و`OutgoingBook` += **`CaseFileId?`** بـ**`SetNull`**: طيُّ المعاملة يفكّ
  الانتماء **ولا يحذف كتاباً رسمياً**. (ولهذا يحتاج حذفُ الشركة تنظيفاً صريحاً.)
- **الكتاب في معاملةٍ واحدة** (قرار المالك) — وضمُّه لثانيةٍ ينقله، والقديمة **تُطوى إن فرغت**.
- `RowVersion` **لأجل الدمج**: دمجان متزامنان (أ←ب) و(ب←أ) بلا حارسٍ يحذفان الاثنتين.
- ⚠️ **بلا رقمٍ تسلسليّ وبلا حالة في v1**: الرقم يُشبه أرقام الكتب فيُخلط بها، والحالة
  تُكرّر حالات الكتب وتنحرف عنها. **العنوان هويّتها.**
- ⚠️ **والاسم `CaseFile` لا `Subject`**: `IncomingBook.Subject` موجودٌ ويُعرض بعنوان «الموضوع»
  في كل شاشة وتقرير.

### BookReply (ربط الردّ: الوارد ↔ الصادر — ADR-045، migration `AddBookReplies`)
`BookReplyId, IncomingId→IncomingBook (Cascade), OutgoingId→OutgoingBook (Cascade), CompanyId, LinkedByUserId?, LinkedAt`.
- **فهرس فريد على `(IncomingId, OutgoingId)`** — الزوج نفسه لا يُربط مرّتين. والخدمة تفحص
  الوجود مسبقاً لتعطي **409 عربية**، والفهرس حارسُ التسابق فوقه.
- 🔴 **حلّ محلّ عمودَين مفردين** (`IncomingBook.ReplyOutgoingId` · `OutgoingBook.ReplyToIncomingId`)
  **أُسقطا في المهاجرة بعد نقل بياناتهما من الاتجاهين معاً**. والسبب أن العلاقة صارت **كثيراً
  إلى كثير**: صادرٌ واحد يُجيب عدّة واردات، وواردٌ يُجاب بردٍّ أوّليّ ثم نهائيّ.
- ⚠️ **والعمودان كانا يتباعدان فعلاً**: حذفُ الوارد يُفرغ جهة الصادر ويترك جهته، وحذفُ
  الصادر **لا يُفرغ شيئاً**. ولهذا يقرأ النقلُ الجهتين ويستبعد الأزواج المتباينة الشركة.
- **`CompanyId` منسوخٌ بفلترٍ عام** خلافاً لـ`IncomingAssignment` (التي بلا `CompanyId` لأنها
  تُقرأ عبر أبيها وحده): هذا الجدول **يُستعلَم عنه مباشرةً** من جهة الصادر.
- **`LinkedByUserId` لاغٍ وبلا مفتاح أجنبيّ** — الروابط المنقولة بلا فاعلٍ تاريخيّ، و`0`
  يخرق المفتاح فتفشل المهاجرة (نمط `Employee.UserId`).
- ⚠️ **بلا حذفٍ ناعم**: يُحذف فعلياً في `SoftDeleteAsync` على **الطرفين**، لأن صفّاً يشير
  إلى كتابٍ محذوف **يختفي من كل استعلام** فيبقى الطرف الآخر «تم الرد» بردٍّ لا يُرى.
- 🔴 **والتعاقبان آمنان بعد إسقاط المفتاحين القديمين فقط** — مع بقائهما يصير من
  `OutgoingBooks` إلى هذا الجدول **مساران** فيرفضه SQL Server بخطأ **1785**.

### IncomingAssignment (إسناد الوارد لقسم — ADR-018)
`IncomingAssignmentId, IncomingId→IncomingBook (Cascade), DepartmentId→Department (Restrict), Note?(1000), AssignedByUserId, AssignedAt`.
- **فهرس فريد على `(IncomingId, DepartmentId)`** — إعادة الإحالة لقسم موجود تُحدّث ملاحظته ولا تُنشئ صفّاً ثانياً.
- **بلا `CompanyId`:** العزل يأتي من الأب `IncomingBook` المفلتَر بالشركة، ومعرّفات الأقسام فريدة عالمياً — فلا مسار تسرّب.
- `Restrict` على القسم مقصود: حذف قسم محال إليه كتب **يُرفض** (رسالة صريحة: «عطّله بدل حذفه»).
- `AssignedByUserId` ليس للسجل فقط — عليه تقوم قاعدة **«مَن أحال يبقى يرى»**.

### OutgoingMovement (سجلّ حركة الصادر — ADR-056، migration `AddOutgoingMovementsAndUserPhoto`)
- `MovementId, CompanyId, OutgoingId (FK Cascade, فهرس), Action(50), Description(500), RelatedIncomingId?, PerformedByUserId, PerformedAt (فهرس)` — فلترٌ عام بالشركة.
- `Action` من `OutgoingActions`: `Created` · `Edited` · `Approved` · `EditedApproved` · `LinkedIncoming` · `UnlinkedIncoming` · `Deleted`.
- 🔐 **`Description` محايدٌ دائماً**، ورقم الوارد يُحلّ عند القراءة لمن يراه وحده (`RelatedIncomingId`). ويُمحى مع الشركة صراحةً.
- **ADR-057: `Details?` (`nvarchar(max)`)** — ما تغيّر في الجداول أسطراً (`BookTableDiff`): ملخّصٌ لكل جدول ثم **أوّل عشر خلايا بالقديم
  والجديد** ثم «وN غيرها» (`Description` محدودٌ بـ500 فلا يتّسع). و«المتن» يُذكر في الوصف إن تغيّر النصّ خارج الجداول.
- **وفي `User`: `PhotoBlobKey?` (500)** — صورة **السوبر أدمن** بلا بطاقة (ADR-056)؛ ومَن له بطاقة صورتُه على `Employee`.

### MovementLog (سجل حركة الوارد)
`MovementId, IncomingId→IncomingBook (Cascade), CompanyId, Action, Description, FromDepartment?, ToDepartment?, PerformedByUserId, PerformedAt`.
- مستقل عن `AuditLog` العام: يوثّق دورة حياة الكتاب تشغيلياً (Registered/StatusChanged/Forwarded/LinkedToOutgoing/UnlinkedFromOutgoing/Updated) ويُعرض Timeline في شاشة التفاصيل للسوبر أدمن ورئيس الشركة فقط.
- الوصف يُخزَّن بالعربية جاهزاً؛ اسم المنفّذ يُجلب عند العرض لا يُخزَّن.

### ArchiveDoc (Phase 2 — الكيان جاهز)
`ArchiveId, CompanyId, ArchiveNumber, Title, BookNumber?, BookDate?, FromEntityId?, ToEntityId?, DocumentTypeId?, Amount?, Currency?, ExchangeRate?, AmountInIqd?, Keywords?, Notes?, CreatedByUserId, CreatedAt, IsDeleted, DeletedBy/At?`.

### Attachment / DocumentVersion
- `Attachment`: `AttachmentId, OwnerType(Outgoing/Archive/Incoming/**Employee**/**Task**), OwnerId, FileName, BlobKey, FileType, FileSize, UploadedByUserId, UploadedAt`. الحد 50 ميغابايت، والصيغ: PDF/JPG/JPEG/PNG/DOCX/XLSX/ZIP/DWG.
  - ⚠️ **`OwnerType` عمودٌ رقميّ بلا قيدٍ في القاعدة** ⇒ نوعٌ جديد **لا يحتاج مهاجرة** لهذا الجدول.
    وأُضيف `Employee = 3` مع بناء الوحدة، لكن **نقطتَي القائمة والرفع لم تُبنيا إلا في 2026-08-05**
    (بلاغ المالك ٧) — فبقيت الميزة ميتةً صامتةً رغم جهوز الكيان والحارس.
- `DocumentVersion`: `VersionId, DocType, DocId, VersionNo, SnapshotJson, ChangedByUserId, ChangedAt, ChangeNote?`.

### BackupRecord / BackupSchedule (نظامي — بلا عزل شركة)
- `BackupRecord`: `BackupRecordId, CreatedAt, CreatedByUserId?, FileName, SizeBytes, Type(Manual/Scheduled/**Uploaded** — مرفوعةٌ من جهاز المستخدم، ADR-055؛ عددٌ صحيح فلا مهاجرة), Scope(DbOnly/Full), Category(Manual/Daily/Weekly/Monthly), Status(Success/Failed), Note?`. سياسة الاحتفاظ (جد/أب/ابن، 7/4/12/20) والتصنيف التلقائي في `Dms.Domain/Backup.cs` — ADR-014.
- **داخل أرشيف كل نسخة (ADR-055)**: `database.bak` · `files/` (الكاملة) · `manifest.json` (قائمة الملفات) · **`backup-info.json`** (`appVersion` · `lastMigration` · `sqlMajorVersion` · `createdAtUtc`) — وفي مجلد المرآة بجوار `database.bak`.
- `BackupSchedule` (صفّ مفرد): `BackupScheduleId, Frequency(Off/Daily/Weekly), Enabled, Hour(0-23), LastRunAt?, NextRunAt?`.

### Counter / AuditLog
- `Counter`: مفتاح مركّب `(CompanyId, Year, Type)` + `LastNumber` — ترقيم آمن.
- `AuditLog`: `LogId, UserId?, CompanyId?, Action, EntityType, EntityId?, Details?, Timestamp`.

### DmsTask (المهام — ADR-037، migration `AddTasksModule`)
> 🔴 **الاسم `DmsTask` لا `Task`** — لأن `System.Threading.Tasks.Task` مستورَدٌ عالمياً بـ
> `ImplicitUsings`، فكيانٌ باسم `Task` يُنتج `CS0104` في كل ملفٍ فيه `async`. **قرارٌ لا ذوق.**

`TaskId, CompanyId, TaskNumber?, Year?, SerialNo?, Title, Description?, TaskType, Priority, Status, ProgressPercent(0-100), DueDate, StartDate?, CompletedDate?, DepartmentId?, AssignedToUserId?, CreatedByUserId, RelatedIncomingId?, RelatedOutgoingId?, IsRecurring, RecurrencePattern?, RecurrenceInterval?, RecurrenceEndDate?, ParentRecurringTaskId?, LastEscalationLevel, LastEscalatedAt?, DueSoonNotifiedAt?, Notes?, RowVersion, IsDeleted, DeletedByUserId?, DeletedAt?, CreatedAt, UpdatedAt?`

- 📅 **الحقول الثلاثة `DueDate`/`StartDate`/`CompletedDate` تواريخ تقويمية لا لحظات** —
  `Kind = Unspecified` عبر `Dms.Domain/LocalClock.cs`. **«٣٠ أيلول» هو ٣٠ أيلول في كل جهاز**؛
  ولو خُزّنت لحظةً لصارت «٢٩ أيلول ٢١:٠٠» لمن جهازُه متأخّر فعُدّت المهمة متأخّرة قبل أوانها.
  ⚠️ وفي العميل تُقرأ بـ`parseCalendarDate` **لا `parseInstant`** (عائلة ADR-032 مقلوبةً).
- ⚙️ **الأعمدة الثلاثة `LastEscalationLevel`/`LastEscalatedAt`/`DueSoonNotifiedAt` ذاكرةُ إشعار
  لا حالةَ مهمة** (ADR-039) — في القاعدة لا في الذاكرة، وإلا أعادت الخدمة إرسال كل التصعيدات
  بعد كل إقلاع. تُصفَّر عند **تأجيل الموعد وإعادة الإسناد وإعادة الفتح**.
- `RowVersion` **يصل العميلَ نصّاً base64** لا مصفوفةَ أرقام (الدرس نفسه من وحدة الرواتب).
- **الانتقالات بمصفوفةٍ مغلقة** في `Dms.Domain/TaskWorkflow.cs` (سابقة `IncomingWorkflow`/ADR-013):
  «ملغاة» نهائية، و«مكتملة» لا تُغادَر إلا بإعادة فتحٍ صريحة.
- **التكرار:** الأمّ وحدها `IsRecurring`، والنسخ المولَّدة تحمل `ParentRecurringTaskId` **ولا
  ترث ربط الوثائق** (كتاب الشهر الماضي ليس كتاب هذا الشهر). فهرسٌ **فريد مُرشَّح** على
  `(ParentRecurringTaskId, DueDate)` يمنع التكاثر على مستوى القاعدة.

### DmsTaskUpdate (سجلّ المهمة — يُكتب ولا يُعدَّل)
`UpdateId, TaskId, CompanyId, UpdateType, OldValue?, NewValue?, Comment?, Description, UpdatedByUserId, UpdatedAt`

- **`CompanyId` منسوخٌ فيه عمداً** ليُفلتَر مباشرةً بلا مرورٍ بالمهمة.
- 🔴 **يُستعلَم عنه مباشرةً، ولا يُجلَب اسم فاعله بـ`Include`** — العلاقة نحو `Users` **مطلوبة**،
  و`Include` عليها يُنتج `INNER JOIN` على جدولٍ مفلتر **فيحذف الصفَّ كلَّه** لا اسمَه (ADR-034).
  الأسماء تُقرأ باستعلامٍ ثانٍ. **تكرّر هذا العيب ثلاث مرات في هذه الوحدة وحدها.**

### DmsTaskParticipant (المشاركون — ADR-037، migration `AddTaskParticipants`)
`ParticipantId, TaskId, CompanyId, UserId?, DepartmentId?, AddedByUserId, AddedAt, Note?, IsRemoved, RemovedByUserId?, RemovedAt?`

- **مستخدمٌ أو قسم — لا كلاهما ولا لا شيء** (`CHECK` في القاعدة + حارسٌ في المجال).
- **الإزالة ناعمة** (`IsRemoved`) لأن السجلّ يقول «مَن أُضيف ومتى ومَن أزاله».
- **مسؤولٌ واحد ومشاركون** (قرار المالك): إعادة الإسناد تُبقي السابق مشاركاً بعلَم
  `KeepPreviousAsParticipant` — فالمسؤولية إذا توزّعت ضاعت، والرؤية إذا انقطعت ضاع السياق.

### Notification (الإشعارات — ADR-038، migration `AddNotifications`)
`NotificationId (long), CompanyId, RecipientUserId, Title, Body, Category, EntityType?, EntityId?, Priority, IsRead, ReadAt?, CreatedByUserId?, CreatedAt, DedupKey?`

- **كيانٌ عامّ لا خاصّ بالمهام** — `Category` و`EntityType` يفتحانه لأي وحدة لاحقاً.
- 🔐 **الإشعار ملكُ صاحبه:** القراءة تتجاوز فلتر الشركة بشرطٍ **أضيق** — `RecipientUserId == me`.
  ولو بقي فلتر الشركة لَما رأى مستخدمٌ متعدّد الشركات إشعاراتِ شركته الأخرى.
- **`DedupKey` بفهرسٍ فريد مُرشَّح** — منعُ الإغراق **حارسٌ في القاعدة لا نيّةٌ في الكود**.
- ⚠️ **الحذف صلبٌ — استثناءٌ موثَّق من قاعدة الحذف الناعم**: الإشعار ليس سجلّاً تدقيقياً
  (السجلّ في `AuditLog`)، والتنظيف الدوريّ يمحو ما مضى عليه 90 يوماً بـ`ExecuteDeleteAsync`.

### ClientRequest (منع الإنشاء مرّتين — ADR-051، migration `AddClientRequests`)
`ClientRequestId (long), UserId, CompanyId, Key (≤80), EntityType (≤50), EntityId?, CreatedAt`

- **فهرسٌ فريد على `(UserId, Key)`** — الحارس الحقيقيّ ضدّ الطلبين المتزامنين (الحجز أوّلاً لا الفحص).
- `EntityId = null` ⇒ الإنشاء جارٍ أو انقطع؛ حجزٌ منقطعٌ أقدم من دقيقتين يُعاد.
- ⚠️ **بلا مفاتيح أجنبية عمداً** — فلا يمنع حذفَ شركة، **ويُمحى معها صراحةً** في `CompanyDeletionService`.
- **فلترٌ عامّ بالشركة** كغيره، والخدمة تقرأ بـ`IgnoreQueryFilters` **مقيّدةً بالمستخدم** لتُعلن «أُرسل من شركةٍ أخرى».
- **حذفٌ صلب بعد 30 يوماً** مع التنظيف اليوميّ في `TaskJobRunner` — إيصالٌ تقنيّ لا سجلّ.

## قواعد عرضية
- **عزل الشركة:** Global Query Filter على كل كيان له `CompanyId`. لكيان `User` الفلتر يشمل الشركات المُسندة أيضاً: `CompanyId == cid || AssignedCompanies.Any(c => c.CompanyId == cid)` (fail-closed: بلا شركة قابلة للتحديد ⇒ لا يرى شيئاً).
- **الحذف الناعم:** `OutgoingBook` و `ArchiveDoc` و `IncomingBook` (مع DeletedBy/At) — مُدمج في الفلتر العام.
- **المعادل بالدينار:** `AmountInIqd = USD ? Amount×Rate : Amount` (يُجمَّد لحظة الإنشاء/الاعتماد).
- **enums** تُخزَّن كـ int؛ تُسلسَل كنصوص في الـ API (JsonStringEnumConverter).

## Migrations
```bash
dotnet ef migrations add <Name> -p Dms.Infrastructure -s Dms.Api
dotnet ef database update      -p Dms.Infrastructure -s Dms.Api
```
**السلسلة الحالية — 35 migration** (آخرها `FilterOutgoingUniqueIndexesByIsDeleted`، 2026-10-20). ✅ **كلُّها مُطبَّقة على `DmsDb`**. ⚠️ القاعدة موردٌ مشترك: **لا تُطبَّق مهاجرة قبل دمج كودها في `main`** (`rules/workflow.md`) — و`AddClientRequests` نفسها طُبّقت قبل الدمج بتشغيلٍ للتجربة (`dotnet run` يطبّق عند الإقلاع)، وسلمت لأنها جدولٌ جديد. ⚠️ القاعدة موردٌ مشترك: **لا تُطبَّق مهاجرة قبل دمج كودها في `main`** (`rules/workflow.md`). الجدول أدناه يُظهر أولى الحلقات، والثلاث الأخيرة في ذيله:

| # | Migration | ما أضافه |
|---|---|---|
| 1 | `InitialCreate` | كل الجداول الأساسية (يشمل `UserCompany`) |
| 2 | `AddBackup` | `BackupRecord` + `BackupSchedule` |
| 3 | `AddArchiveBodyHtml` | متن الأرشيف |
| 4 | `AddHeaderPhraseToOutgoingBook` | عبارة الترويسة |
| 5 | `AddSignatoryFields` | حقول الموقّع |
| 6 | `MakeTemplateNullable` | القالب صار اختيارياً |
| 7 | `AddCompanyLogoImageKey` | شعار الشركة |
| 8 | `AddUserModules` | عمود `Modules` (افتراضي **63** = الأقسام الستة وقتها) — ADR-012 |
| 9 | `AddOutgoingBodyJson` | `BodyJson` (Quill Delta) لاستعادة التنسيق عند التعديل |
| 10 | `AddIncomingModule` | جدولا `IncomingBooks` و`MovementLogs` + الربط العكسي. **ورقّى `Modules` من 63 إلى 127** للمستخدمين الكاملين (إضافة قسم الوارد) |
| 11 | `FixMovementLogRelation` | حذف العمود الشبح `IncomingBookIncomingId` **بعد ترحيل البيانات** + FK حقيقي على `IncomingId` |
| 12 | `AddBackupScopeAndRetention` | `Scope` + `Category` (الصفوف القديمة `Scope=Full`) — ADR-014 |
| 13 | `AddDepartments` | جدول `Departments` + `User.DepartmentId` + `User.CanManageIncoming` + `IncomingBook.DepartmentId` — ADR-015 |
| 14 | `AddPerCompanyPermissions` | نقل `Modules`/`DepartmentId`/`CanApprove`/`CanManageIncoming` من `Users` إلى `UserCompanies` — ADR-017. ⚠️ **الترتيب داخلها مقصود** (إضافة ← نقل ← إسقاط)؛ السقالة المولَّدة كانت تُسقط أولاً فتمحو صلاحيات الجميع |
| 15 | `AddMultiDepartmentAssignments` | جدول `IncomingAssignment` (كتاب ↔ عدّة أقسام) + **إسقاط** `IncomingBooks.DepartmentId` و`FolderName` — ADR-018. ⚠️ **الترتيب مقصود** (إنشاء ← **نقل الإسنادات القائمة** ← إسقاط) — نفس درس ADR-017. طُبِّقت على `DmsDb` بتاريخ 2026-07-27 وتحقُّق النقل تمّ فعلياً |
| 16 | `AddDocumentTypeUniqueIndex` | فهرس فريد `(CompanyId, Name)` على `DocumentTypes` + **بذر 8 أنواع افتراضية للشركات القائمة**. ⚠️ **البذر في المهاجرة لا في بذر الإقلاع** عمداً: الإقلاع يعمل كل تشغيل فيُعيد ما حذفه المالك؛ والمهاجرة مرّة واحدة. والفهرس **قبل** الإدراج ليفشل فوراً لو كان ثمّة تكرار سابق. طُبِّقت 2026-07-28 (شركتان × 8 أنواع) |
| 17 | `AddArchiveDepartmentAndUnarchive` | `ArchiveDoc.DepartmentId` **اختياري** + فهرس `(CompanyId, DepartmentId)` + FK بـ`SetNull` — ADR-021. ⚠️ العلاقة مضبوطة صراحةً (EF يولّد عموداً شبحاً إن تُركت ضمنية — حدث في `MovementLog`)، و`SetNull` مقصود: حذف قسم لا يجوز أن يمحو أضبارة بل يتركها «بلا قسم». **إضافة بحتة**. طُبِّقت 2026-07-28 |
| 18 | `AddCanViewAllIncoming` | `UserCompany.CanViewAllIncoming` (`bit`، افتراضه `false`) — ADR-022. **إضافة بحتة** ⇒ لا يتغيّر سلوك أي مستخدم قائم. طُبِّقت 2026-07-29 |

| … | *(19–25: وحدة الموظفين والرواتب ودفعاتها — `AddHrModule` · `AddHrLeavesAndEndOfService` · `SplitHrPermissions` · `AddPayrollAmendments` · `AddEmployeeUserLink` · `AddLeaveSettlements`)* | تفصيلها في `progress-log.md` |
| 26 | `AddTasksModule` | جدولا `DmsTasks` و`DmsTaskUpdates` + `UserCompany.CanManageTasks` — ADR-037. **إضافة بحتة**. طُبِّقت على `DmsDb` بتاريخ **2026-09-06** بعد الدمج |
| 27 | `AddTaskParticipants` | جدول `DmsTaskParticipants` + قيد `CHECK` (مستخدمٌ **أو** قسم لا كلاهما) + فهرسٌ فريد مُرشَّح يمنع تكرار المشارك الفعّال — ADR-037. **إضافة بحتة**. طُبِّقت **2026-09-07** |
| 28 | `AddNotifications` | جدول `Notifications` (مفتاحه `long`) + **فهرسٌ فريد مُرشَّح على `(RecipientUserId, DedupKey)`** يمنع الإغراق على مستوى القاعدة — ADR-038. **إضافة بحتة**. طُبِّقت **2026-09-07** |
| 29–30 | `AddBookReplies` · `AddCaseFiles` | المعاملات (ADR-045) — مُطبَّقتان |
| 31 | `AddClientRequests` | جدول `ClientRequests` + فهرسٌ فريد `(UserId, Key)` — ADR-051. **إضافة بحتة** (جدولٌ جديد لا يمسّ القائم). طُبِّقت على `DmsDb` **2026-09-24** |
| 32 | `AddOutgoingMovementsAndUserPhoto` | جدول `OutgoingMovements` (FK Cascade + فهرسان) + عمود `Users.PhotoBlobKey` — ADR-056. **إضافة بحتة**. ⚠️ **تُطبَّق على `DmsDb` عند أوّل تشغيلٍ لخادم المالك بعد الدمج** |
| 33 | `AddOutgoingBookTypesAndPrintOptions` | جدول `OutgoingBookTypes` (فريدٌ بالاسم لكل شركة) وبذرُه الثلاثيّ لكل شركةٍ قائمة · `OutgoingBooks.OutgoingBookTypeId` (القائمة ⟵ «كتاب رسمي») · أعمدة خيارات الطباعة الأربعة · `OutgoingMovements.Details` — ADR-057. **إضافة بحتة**. **مطبَّقةٌ على `DmsDb` منذ 2026-10-04** |
| 34 | `AddTemplatePageNumberPosition` | `Templates.PageNumberAlign` (نصّ ≤ 10، افتراضه `center`) + `PageNumberOffsetX` و`PageNumberOffsetY` (مم، افتراضهما 0) — ADR-058. **إضافة بحتة** بقيمٍ تطابق السلوك السابق. **مطبَّقةٌ على `DmsDb` (2026-10-06)** |
| 35 | `FilterOutgoingUniqueIndexesByIsDeleted` | تحديث الفهرسين الفريدين `IX_OutgoingBooks_CompanyId_Year_SerialNo` و`IX_OutgoingBooks_Number` لفلترة `[IsDeleted] = 0` — ADR-064. **مطبَّقةٌ على `DmsDb` (2026-10-20)** |

> **ملاحظات:**
> - 🔴 **الدفعة ٦ (الخدمة الخلفية — ADR-039) بلا مهاجرة** — أعمدةُ حالة التصعيد الثلاثة
>   أُضيفت في `AddTasksModule` منذ الدفعة ١ تحسّباً، فلم تحتج الخدمةُ تغييراً في المخطّط.
> - تعدد الشركات (ADR-011) لم يتطلّب migration (جدول `UserCompany` أُنشئ في `InitialCreate`، وتغيير الـ Query Filter لا يمسّ السكيمة).
> - `AppModule.All` صار **127** (سبعة أقسام) بعد إضافة `Incoming`. من يقرأ الرقم 63 في migration رقم 8 فذلك هو تعريف `All` وقتها؛ الترقية تمّت في migration رقم 10 فلا يوجد مستخدم عالق بلا صلاحية الوارد.
> - 🔴 **و`All` تبقى 127 عمداً وإن صارت الأقسام عشرة**: الثلاثة الحسّاسة — `Employees = 128`
>   و`Payroll = 256` و**`Tasks = 512`** — **لا تُمنح تلقائياً في أي موضعٍ صامت**، بل صراحةً
>   لكل مستخدم. والمعفَون بالدور (سوبر أدمن/رئيس) يأخذون **`AllWithHr = 1023`**.
