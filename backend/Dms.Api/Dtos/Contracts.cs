using Dms.Domain;
using Dms.Infrastructure.Auth;

using Dms.Infrastructure.CaseFiles;
using Dms.Infrastructure.Jobs;

namespace Dms.Api.Dtos;

// ----------------- Auth -----------------
public sealed record LoginRequest(string Username, string Password);
public sealed record RefreshRequest(string RefreshToken);
public sealed record ChangePasswordRequest(string CurrentPassword, string NewPassword);
public sealed record AuthResponse(
    string AccessToken, DateTime AccessExpires, string RefreshToken,
    int UserId, string FullName, string Username, UserRole Role,
    List<int> CompanyIds, bool MustChangePassword, List<CompanyAccess> Companies);
/// <summary>`canApprove` و`modules` هنا تخصّ **الشركة الفعّالة** للطلب (ADR-017).</summary>
public sealed record MeResponse(
    int UserId, string FullName, string Username, UserRole Role, List<int> CompanyIds,
    bool CanApprove, List<string> Modules, int? DepartmentId, bool CanManageIncoming,
    bool CanViewAllIncoming = false,
    bool CanManageEmployees = false, bool CanManagePayroll = false,
    bool CanAmendPaidPayroll = false,
    bool CanManageTasks = false);

// ----------------- Company -----------------
public sealed record CompanyRequest(string Name, string Prefix, bool IsActive, string? DefaultSignatoryName = null, string? DefaultSignatoryTitle = null);
/// <summary>
/// بيانُ ما سيُحذف مع الشركة — يُعرض **قبل** التأكيد (ADR-047).
/// </summary>
/// <remarks>
/// 🔑 **«لا تحذف ما لا تراه»**: كلُّ رقمٍ هنا يظهر للمالك قبل أن يكتب اسم الشركة.
/// ⚠️ **والمحذوف ناعماً يُذكر منفصلاً** — لأنه **لا يمنع الحذف** (قرار المالك) لكنه
/// **يُمحى فعلياً** معه، فإخفاؤه يعني موافقةً على ما لا يُرى.
/// </remarks>
public sealed record CompanyDeletePreviewResponse(
    int CompanyId, string Name, string Prefix, bool IsActive,
    int LiveOutgoing, int DeletedOutgoing,
    int LiveIncoming, int DeletedIncoming,
    int Archive, int Employees, int Tasks, int CaseFiles,
    int Users, int SoleCompanyUsers,
    int Departments, int Entities, int Templates,
    int WillBeErased,
    bool CanDelete, string BlockReason, string? BlockMessage,
    // المحذوف ناعماً في بقية الأنواع — يُمحى فيُعلَن (G23 — ADR-053). و`DeletedRecords` مجموعُ
    // المحذوف كلِّه **محسوباً في الخادم** فلا تجمعه الواجهة فتتباعد.
    int DeletedArchive = 0, int DeletedTasks = 0, int DeletedCaseFiles = 0, int DeletedEmployees = 0,
    int DeletedRecords = 0);

public sealed record CompanyResponse(int CompanyId, string Name, string Prefix, bool IsActive, string? DefaultSignatoryName, string? DefaultSignatoryTitle, string? LogoImageKey);

// ----------------- Template -----------------
public sealed record TemplateRequest(
    int? CompanyId, string Name, int WatermarkOpacity,
    int MarginTop, int MarginRight, int MarginBottom, int MarginLeft,
    string PageSize, string FontFamily, bool IsActive,
    // موضع ترقيم الصفحات — `null` = الافتراض في الإنشاء والقائم في التعديل (فعميلٌ أقدم لا يصفّره)
    string? PageNumberAlign = null, int? PageNumberOffsetX = null, int? PageNumberOffsetY = null);
public sealed record TemplateResponse(
    int TemplateId, int CompanyId, string Name, int WatermarkOpacity,
    int MarginTop, int MarginRight, int MarginBottom, int MarginLeft,
    string PageSize, string FontFamily, bool IsActive,
    bool HasHeader, bool HasFooter, bool HasWatermark,
    string PageNumberAlign, int PageNumberOffsetX, int PageNumberOffsetY);

// ----------------- Entity / DocumentType / ExchangeRate -----------------
public sealed record EntityRequest(int? CompanyId, string Name, EntityKind Kind, string? Notes);
public sealed record EntityResponse(int EntityId, int CompanyId, string Name, EntityKind Kind, string? Notes);

public sealed record DocumentTypeRequest(int? CompanyId, string Name);
public sealed record DocumentTypeResponse(int DocumentTypeId, int CompanyId, string Name);

public sealed record DepartmentRequest(int? CompanyId, string Name, bool IsActive = true);
public sealed record DepartmentResponse(int DepartmentId, int CompanyId, string Name, bool IsActive);

public sealed record ExchangeRateRequest(Currency Currency, decimal Rate, DateTime EffectiveDate);
public sealed record ExchangeRateResponse(int ExchangeRateId, Currency Currency, decimal Rate, DateTime EffectiveDate);

// ----------------- Users / Delegations -----------------
/// <summary>صلاحيات المستخدم وقسمه في شركة واحدة (ADR-017).</summary>
public sealed record UserCompanyDto(
    int CompanyId, List<string>? Modules = null, int? DepartmentId = null,
    bool CanApprove = false, bool CanManageIncoming = false, bool CanViewAllIncoming = false,
    bool CanManageEmployees = false, bool CanManagePayroll = false,
    bool CanAmendPaidPayroll = false,
    // 🔴 **الحلقة التي تُنسى**: علَمٌ يُحفظ في القاعدة ولا يمرّ من العقد يصل العميلَ فارغاً
    //    **دائماً** — وقع حرفياً في `PaidAt` (ADR-026) واكتُشف بقراءة الملف لعملٍ آخر لا
    //    ببلاغٍ ولا باختبار. وحارسُ E2E في هذه الدفعة يسأل `/me` عنه صراحةً.
    bool CanManageTasks = false);

public sealed record CreateUserRequest(
    string FullName, string Username, string Password, UserRole Role, List<UserCompanyDto>? Companies);
public sealed record UpdateUserRequest(
    string FullName, UserRole Role, List<UserCompanyDto>? Companies, bool IsActive);
public sealed record ResetPasswordRequest(string NewPassword);
public sealed record UserResponse(
    int UserId, string FullName, string Username, UserRole Role, List<int> CompanyIds,
    bool IsActive, bool MustChangePassword, List<UserCompanyDto> Companies);

// ----------------- الموظفون والرواتب (ADR-023) -----------------
public sealed record EmployeeProfileRequest(
    string FullName, string? FullNameEn, string? NationalId, string? Phone,
    string? Address, string? Notes, ReceiptLanguage ReceiptLanguage);

public sealed record EmploymentRequest(
    string Position, string? PositionEn, DateTime HireDate,
    Currency SalaryCurrency, decimal BaseSalary, int DisplayOrder, bool IsActive = true);

public sealed record CreateEmployeeRequest(EmployeeProfileRequest Profile, EmploymentRequest Employment);

public sealed record TerminateRequest(DateTime TerminationDate, TerminationReason Reason, string? Notes);

/// <summary>صفّ في قائمة موظفي الشركة (يجمع الشخص وشروط عمله هنا).</summary>
public sealed record EmployeeListItem(
    int EmployeeId, int EmployeeCompanyId, string FullName, string? FullNameEn, string? NationalId,
    string? Phone, bool HasPhoto, string Position, DateTime HireDate, DateTime? TerminationDate,
    Currency SalaryCurrency, decimal BaseSalary, int DisplayOrder, bool IsActive);

public sealed record EmploymentResponse(
    int EmployeeCompanyId, int CompanyId, string Position, string? PositionEn,
    DateTime HireDate, DateTime? TerminationDate, TerminationReason? TerminationReason,
    string? TerminationNotes, Currency SalaryCurrency, decimal BaseSalary,
    int DisplayOrder, bool IsActive);

/// <remarks>
/// ⚠️ <c>Companies</c> إسنادات **الشركة الفعّالة وحدها** (يحجب الفلترُ العام غيرَها)، و
/// <c>OtherCompanies</c> **أسماءُ** الشركات الأخرى لا شروطُ العمل فيها (ADR-027).
/// حقلان لا حقلٌ واحد **عمداً**: الأول تفصيلٌ كامل تملكه، والثاني واقعةٌ تُعلَم ولا تُقرأ
/// تفاصيلُها. دمجُهما كان سيُغري بعرض راتب الشركة الأخرى في الشاشة نفسها.
/// </remarks>
public sealed record EmployeeDetailResponse(
    int EmployeeId, string FullName, string? FullNameEn, string? NationalId, string? Phone,
    string? Address, string? Notes, ReceiptLanguage ReceiptLanguage, bool HasPhoto,
    List<EmploymentResponse> Companies, List<OtherCompanyResponse> OtherCompanies,
    int? UserId, string? Username);

/// <summary>شركة أخرى يعمل فيها الموظف — الاسم فقط (ADR-027).</summary>
public sealed record OtherCompanyResponse(int CompanyId, string Name);

/// <remarks>
/// ⚠️ <c>EntryId</c> **لازمٌ لا زينة**: بدونه لا يستطيع صفُّ الشهر في ملفّ الموظف أن يرفع
/// إيصالاً موقَّعاً ولا أن يعرضه — والإيصال يخصّ **سطراً** لا موظفاً. (بلاغ المالك ٦.)
/// </remarks>
public sealed record SalaryHistoryItem(
    int EntryId, int Year, int Month, string MonthName, decimal NetSalary, Currency Currency,
    decimal NetSalaryIqd, PayrollStatus PeriodStatus, PayrollPaymentStatus PaymentStatus,
    int SignedReceiptCount = 0);

public sealed record ExistingEmployeeResponse(int EmployeeId, string FullName, bool AlreadyInThisCompany);

/// <summary>شروط عمله في شركةٍ أخرى — قالبُ تعبئةٍ عند الإسناد (ADR-028).</summary>
/// <remarks>
/// ⚠️ **بلا تاريخ تعيين عمداً** (قرار المالك): تاريخ التعيين في الشركة الثانية هو تاريخ بدء
/// العمل فيها لا المنقول عن الأولى — وهو يؤثّر في مكافأة نهاية الخدمة وفي الشهر الجزئي الأول.
/// </remarks>
public sealed record EmploymentTemplateResponse(
    string Position, string? PositionEn, Currency SalaryCurrency, decimal BaseSalary,
    string SourceCompanyName);

// ── الرواتب ──
/// <param name="TotalIqd">**ما صُرف فعلاً** — أشهرٌ مُسدَّدة فقط (بلاغ المالك 2026-08-06).</param>
/// <param name="DraftTotalIqd">ما ينتظر التسديد في المسودّات — رقمٌ منفصل لا مطروح.</param>
public sealed record PayrollYearResponse(
    int Year, int MonthsCreated, int MonthsPaid, decimal TotalIqd, decimal DraftTotalIqd = 0);

public sealed record PayrollMonthResponse(
    int Year, int Month, string MonthName, bool Exists, PayrollStatus? Status,
    int EmployeeCount, decimal TotalIqd);

public sealed record PayrollEntryResponse(
    int EntryId, int EmployeeCompanyId, int EmployeeId, int DisplayOrder,
    string Name, string Position, Currency Currency, decimal BaseSalary,
    int EligibleDays, bool EligibleDaysIsManual, int AbsenceDays,
    decimal? BonusAmount, decimal? DeductionAmount,
    decimal AbsenceDeduction, bool AbsenceDeductionIsManual, decimal? EndOfServiceAmount,
    decimal NetSalary, decimal NetSalaryIqd,
    PayrollPaymentStatus PaymentStatus, int? PaidByCompanyId, string? PaidByCompanyName,
    bool IsNewHire, bool IsTerminated, string? Notes,
    // ── إيصال الاستلام الموقَّع (ADR-026) ──
    int SignedReceiptCount = 0,
    /// <summary>إيصالٌ رُفع **قبل** آخر تعديلٍ للشهر ولم يُبَتَّ فيه بعد.</summary>
    bool ReceiptIsStale = false);

public sealed record PayrollPeriodResponse(
    int PeriodId, int Year, int Month, string MonthName, PayrollStatus Status,
    decimal? ExchangeRate, WorkingDaysMode WorkingDaysMode, int WorkingDays,
    DateTime? PaidAt, int? OutgoingBookId, string? ManualBookNumber, string? Notes,
    /// <param name="TotalIqd">
    /// 🔴 **ما تدفعه الشركة فعلاً** — بعد استثناء ما صرفته شركةٌ أخرى (ADR-028).
    /// كان يجمع كل السطور، فيُظهر للمحاسب مبلغاً يفوق ما سيخرج من الخزينة.
    /// </param>
    byte[] RowVersion, decimal TotalIqd, List<PayrollEntryResponse> Entries,
    // ── تعديل الشهر المُسدَّد (ADR-026) ──
    DateTime? LastAmendedAt = null, int AmendmentCount = 0,
    /// <summary>هل يملك الطالبُ تعديلَ هذا الشهر بعد تسديده؟ (لإظهار الزرّ أو إخفائه)</summary>
    bool CanAmend = false,
    /// <summary>المستثنى لأن شركةً أخرى صرفته — **يُعرض ولا يُطرح صامتاً** (ADR-028).</summary>
    decimal ExcludedIqd = 0);

/// <summary>موظفٌ في الكشف يعمل في أكثر من شركة — وحالُ قراره (ADR-028).</summary>
/// <remarks>
/// <c>otherPaidAt</c> فارغٌ يعني أن الشركة الأخرى **لم تسدّد بعد**، وحينها القرار الوحيد
/// المسموح هو «يُصرف من هنا»: تعليمُ «صُرف من الخارج» ادّعاءٌ على واقعةٍ لم تقع.
/// </remarks>
public sealed record DualCompanyResponse(
    int EntryId, string EmployeeName, int OtherCompanyId, string OtherCompanyName,
    DateTime? OtherPaidAt, PayrollPaymentStatus Decision, bool NeedsDecision, bool IsStale);

/// <summary>مدخلات سطر واحد. **بلا صافٍ عمداً** — الخادم يحسبه ولا يقبله من العميل.</summary>
public sealed record SaveEntryRequest(
    int EntryId, int AbsenceDays, decimal? BonusAmount, decimal? DeductionAmount,
    decimal? ManualAbsenceDeduction, int? EligibleDaysOverride, string? Notes,
    decimal? EndOfServiceAmount = null);

/// <remarks>
/// ⚠️ <c>AmendmentReason</c> **إلزاميّ حين يكون الشهر مُسدَّداً** ومُهمَلٌ فيما عداه (ADR-026).
/// وجودُه في الحمولة هو ما يُميّز «تعديلاً مقصوداً» عن حفظٍ اعتياديّ وصل شهراً مُقفَلاً.
/// </remarks>
public sealed record SaveEntriesRequest(
    byte[] RowVersion, List<SaveEntryRequest> Entries, string? AmendmentReason = null);

public sealed record PeriodSettingsRequest(
    byte[] RowVersion, decimal? ExchangeRate, WorkingDaysMode WorkingDaysMode,
    int WorkingDays, string? Notes, string? AmendmentReason = null);

/// <summary>طلب توليد — بسببٍ إن كان الشهر مُسدَّداً (إضافة موظفٍ فاته الكشف).</summary>
public sealed record GenerateRequest(string? AmendmentReason = null);

/// <summary>إيصال استلامٍ موقَّع مرفوع لسطر راتب (بلاغ المالك ٦).</summary>
public sealed record SignedReceiptResponse(
    int AttachmentId, string FileName, string FileType, long FileSize, DateTime UploadedAt);

/// <summary>إجازةٌ محسومة تنتظر البتّ في كشف الشهر (ADR-036).</summary>
/// <remarks>
/// ⚠️ <c>LeaveYear</c>/<c>LeaveMonth</c> **شهرُ هذه الأيام لا شهرُ الكشف** — ويختلفان حين
/// تُرحَّل إجازةُ شهرٍ مُسدَّد. و<c>IsLate</c> هو ما يجعل العميل يقول «من شهر ٤ لم تُحسم».
/// </remarks>
public sealed record LeaveDeductionResponse(
    int LeaveId, int EntryId, string EmployeeName, string LeaveTypeLabel,
    DateTime FromDate, DateTime ToDate,
    int LeaveYear, int LeaveMonth, string LeaveMonthLabel,
    int Days, decimal SuggestedDeduction, Currency Currency, bool IsLate);

/// <summary>بتٌّ في حسم إجازة — الشهر المقصود **يأتي من العميل لأن الإجازة قد تُقسَم**.</summary>
public sealed record SettleLeaveDeductionRequest(
    int LeaveId, int LeaveYear, int LeaveMonth, string? Notes = null);

/// <summary>قيدٌ في سجلّ تعديلات الشهر (ADR-026) — يُعرض ولا يُعدَّل.</summary>
public sealed record PayrollAmendmentResponse(
    int VersionNo, string Reason, string ChangedBy, DateTime ChangedAt, string SnapshotJson);

public sealed record PayRequest(
    byte[] RowVersion, DateTime PaidAt, int? OutgoingBookId, string? ManualBookNumber, string? Notes);

public sealed record GenerateResponse(int Added, int Existing, int Skipped);

/// <summary>تنبيه «مدفوع من شركة أخرى» (ADR-024) — مع **تاريخ صرف تلك الشركة**.</summary>
/// <remarks>
/// ⚠️ **`PaidAt` كان يُحسب في الخدمة ولا يُمرَّر هنا** فيصل العميلَ فارغاً دائماً ولا يُعرض
/// التاريخ أبداً — رغم أن الخدمة والنموذج والواجهة كلها جاهزة له. (اكتُشف 2026-08-05 أثناء
/// قراءة الملف لعملٍ آخر، لا ببلاغٍ ولا باختبار.) **نمط «ميزة بلا مدخل» في أضيق صوره:
/// حلقةٌ واحدة ناقصة في سلسلةٍ كاملة** — ولهذا تُتبَّع الحقول من المصدر إلى الشاشة.
/// </remarks>
public sealed record ExternalPaymentResponse(
    int EntryId, string EmployeeName, int PaidByCompanyId, string PaidByCompanyName,
    DateTime? PaidAt);

public sealed record HrSettingsRequest(
    WorkingDaysMode DefaultWorkingDaysMode, int DefaultWorkingDays,
    bool EndOfServiceEnabled = false,
    EndOfServiceRatio EndOfServiceRatio = EndOfServiceRatio.MonthPerYear,
    int? EndOfServiceCustomDays = null);

public sealed record HrSettingsResponse(
    WorkingDaysMode DefaultWorkingDaysMode, int DefaultWorkingDays,
    bool EndOfServiceEnabled, EndOfServiceRatio EndOfServiceRatio, int? EndOfServiceCustomDays);

/// <summary>ملخّص الوحدتين للوحة التحكم — **الحقول اختيارية عمداً** (ADR-025).</summary>
/// <remarks>
/// ⚠️ `null` تعني «**لا تملك هذا القسم**» لا «صفر». الصفر يُقرأ معلومةً كاذبة («لا رواتب
/// هذا الشهر»)، و`null` تجعل الواجهة **تُخفي البطاقة** بدل أن تكذب. حقولُ الموظفين تصل
/// لصاحب قسم «الموظفين»، والمالية لصاحب «الرواتب»، والمعفَون يرون الكل.
/// </remarks>
public sealed record HrSummaryResponse(
    int? ActiveEmployees, decimal? ThisMonthTotalIqd, decimal? ThisYearTotalIqd,
    int? UnpaidMonths, int? PendingLeaves);

// ── الإجازات وسجلّ التغييرات (الدفعة ٢) ──
public sealed record LeaveRequest(
    LeaveType LeaveType, DateTime FromDate, DateTime ToDate,
    bool RequiresApproval, bool DeductFromSalary, string? Notes);

/// <remarks>
/// ⚠️ <c>DeductFromSalary</c> **قابلٌ للإغفال عمداً** (ADR-033): <c>null</c> يُبقي المسجَّل
/// كما هو — وهو السلوك القديم حرفياً لسطرٍ أدخله كاتب الشؤون بقراره. وقيمةٌ صريحة تُكتب،
/// وهو المسار الذي يسلكه المراجع لطلبٍ **ذاتيّ** جاء بلا قرار حسم.
/// </remarks>
public sealed record ReviewLeaveRequest(bool Approve, string? Notes, bool? DeductFromSalary = null);

public sealed record LeaveResponse(
    int LeaveId, LeaveType LeaveType, string LeaveTypeLabel, DateTime FromDate, DateTime ToDate,
    int DurationDays, bool RequiresApproval, LeaveStatus Status, bool DeductFromSalary,
    string? Notes, DateTime CreatedAt, DateTime? ReviewedAt, string? ReviewNotes,
    bool IsSelfRequested = false);

/// <summary>إجازةٌ معلّقة مع صاحبها — لقائمةٍ واحدة تجيب «مَن ينتظر؟».</summary>
public sealed record PendingLeaveResponse(
    int LeaveId, int EmployeeId, string EmployeeName, string Position,
    LeaveType LeaveType, string LeaveTypeLabel,
    DateTime FromDate, DateTime ToDate, int DurationDays,
    bool DeductFromSalary, string? Notes, DateTime CreatedAt,
    bool IsSelfRequested = false);

public sealed record EmployeeLogResponse(
    int LogId, EmployeeChangeType ChangeType, string Description,
    string? OldValue, string? NewValue, DateTime ChangedAt);

public sealed record EndOfServiceResponse(
    int EntryId, string EmployeeName, decimal Amount, string Currency,
    decimal YearsServed, int DaysPerYear);

public sealed record CreateDelegationRequest(int ToUserId, DateTime StartDate, DateTime? EndDate);
public sealed record DelegationResponse(int DelegationId, int FromUserId, int ToUserId, DateTime StartDate, DateTime? EndDate, bool IsActive);

// ----------------- CaseFiles (المعاملات — ADR-045) -----------------

public sealed record CaseFileRequest(string Title, string? Notes = null);

public sealed record CaseMemberRequest(CaseMemberKind Kind, int BookId);

/// <summary>«يخصّ كتاباً سابقاً» — الكتابان الطرفان، وعنوانٌ يُستعمل إن لزم إنشاء معاملة.</summary>
/// <remarks>
/// 🔐 **`Title` يكتبه المُنشئ ولا يُشتقّ صامتاً**: الاشتقاق من عنوان أوّل كتاب كان **يُسرّب
/// موضوع كتابٍ محجوب** لمن يرى الكتاب الثاني لاحقاً. والواجهة تُهيّئه ثم **يُعرض للتعديل**
/// قبل الحفظ، فيقع قرار الإفصاح على إنسانٍ يرى الطرفين.
/// </remarks>
public sealed record RelateRequest(
    CaseMemberKind Kind, int BookId, CaseMemberKind OtherKind, int OtherBookId, string? Title = null);

public sealed record CaseFileListItem(
    int CaseFileId, string Title, int VisibleCount, int HiddenCount, DateTime CreatedAt);

public sealed record CaseMemberDto(
    CaseMemberKind Kind, int BookId, string? Number, DateTime Date, string Subject, string Status);

/// <summary>معاملةٌ بأعضائها المرئيّين — و**عدد المحجوب بلا أيّ تفصيل** (قرار المالك).</summary>
public sealed record CaseFileDetail(
    int CaseFileId, string Title, string? Notes, DateTime CreatedAt,
    List<CaseMemberDto> Members, int HiddenCount);

// ----------------- Outgoing -----------------
public sealed record CreateOutgoingRequest(
    int? CompanyId, int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, string? BodyJson = null,
    // ADR-057: النوع وخيارات الطباعة — null = الافتراض (إنشاء) أو القائم (تعديل)، فلا يصفّرها عميلٌ أقدم.
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

public sealed record UpdateOutgoingRequest(
    int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, string? BodyJson = null,
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

/// <summary>اعتماد الصادر — ومعه **اختيارياً** الواردات التي يردّ عليها (ADR-045).</summary>
/// <remarks>
/// 🔴 **لماذا عند الاعتماد لا عند حفظ المسودّة؟** لأن الربط **يُعلن رداً رسمياً** وينقل
/// الوارد إلى «تم الرد»، ومسودّةٌ لم تُعتمد ليست رداً بعد. فربطُها كان يُظهر لموظف الوارد
/// رداً لا وجود له، ويكشف مسودّةً لم يرها أحد.
/// ⚠️ **والاختيار يُحمَل في نموذج الصادر أثناء الكتابة** ويُرسَل هنا، فلا يحتاج المستخدم
/// الذهاب إلى شاشة الوارد بعد الاعتماد — وهو أصلُ طلب المالك.
/// ⚠️ **وجسمُ الطلب اختياريّ كلُّه** فلا ينكسر مُستدعٍ قديم يعتمد بلا جسم.
/// </remarks>
public sealed record ApproveOutgoingRequest(List<int>? ReplyToIncomingIds = null, int? ManualSerial = null);

public sealed record CheckSerialResponse(
    int Serial,
    string FormattedNumber,
    int CurrentCounter,
    bool IsAvailable,
    string? ExistingBookSubject,
    DateTime? ExistingBookDate,
    string Status);

public sealed record NumberingInfoResponse(
    int CurrentCounter,
    int NextSerial,
    string NextFormattedNumber,
    int Year,
    string CompanyPrefix);

public sealed record EditApprovedRequest(
    int EntityId, int? TemplateId, DateTime Date,
    string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate,
    string RowVersion, string? ChangeNote, string? BodyJson = null,
    int? OutgoingBookTypeId = null, bool? PrintEntity = null, bool? PrintSubject = null,
    bool? PageNumbers = null, SignaturePlacement? SignaturePlacement = null);

public sealed record OutgoingListItem(
    int OutgoingId, string? Number, DateTime Date, string Subject,
    string EntityName, BookStatus Status, decimal? AmountInIqd, DateTime CreatedAt,
    /// <summary>شارةُ المعاملة في القائمة — `null` لمن لا معاملة له (ADR-045).</summary>
    int? CaseFileId = null,
    /// <summary>نوع الكتاب (ADR-057).</summary>
    int? OutgoingBookTypeId = null, string? OutgoingBookTypeName = null,
    /// <summary>مقتطفٌ من المتن حول كلمة البحث حين لا تظهر في الأعمدة المعروضة (ADR-067).</summary>
    string? MatchHint = null);

public sealed record OutgoingDetail(
    int OutgoingId, int CompanyId, string? Number, int? Year, int? SerialNo, DateTime Date,
    int EntityId, string EntityName, int? TemplateId, string? HeaderPhrase, string? SignatoryName, string? SignatoryTitle, string Subject, string BodyHtml,
    BookStatus Status, decimal? Amount, Currency? Currency, decimal? ExchangeRate, decimal? AmountInIqd,
    string? QrContent, bool HasPdf, int? ApprovedByUserId, DateTime? ApprovedAt,
    DateTime CreatedAt, DateTime? UpdatedAt, string RowVersion, bool CanApprove, string? BodyJson,
    /// <summary>الكتب الواردة التي يردّ عليها هذا الصادر — **قائمة** منذ ADR-045.</summary>
    /// <remarks>
    /// ⚠️ **حلّت محلّ `ReplyToIncomingId`/`Number` المفردين**: صادرٌ واحد يُجيب عدّة واردات.
    /// 🔐 **ولا تحمل إلا ما يراه الطالب** — تمرّ بـ`IIncomingService.Query()`، وكان الحقل
    /// المفرد يقرأ `db.IncomingBooks` مباشرةً فيكشف رقم واردٍ محجوبٍ بحدّ القسم لكلّ من يرى
    /// الصادر (والكلُّ يراه — ADR-030).
    /// </remarks>
    List<ReplyLinkDto>? RepliesTo = null,

    /// <summary>رابط التحقق العامّ المطبوع في الـQR — `null` للمسودّة (ADR-043).</summary>
    /// <remarks>
    /// ⚠️ **لا تصعيدَ في الإفصاح**: مَن يقرأ هذا الردّ يرى الكتاب كلَّه أصلاً، والرابط
    /// يفتح صفحةً تعرض **أقلَّ** ممّا يراه. وفائدتُه أن يُنسَخ ويُرسَل لمن يريد التحقق.
    /// ⚠️ **ويُعاد ولو لم يُضبط `PublicBaseUrl`** (مساراً نسبياً) — فالفحص الآليّ يحتاجه.
    /// </remarks>
    string? VerifyUrl = null,

    /// <summary>واردٌ يجيبه هذا الصادر **ولا يراه الطالب** — بالعدد وحده (G20 — ADR-053).</summary>
    /// <remarks>
    /// يُحجب لسببين: لا يملك قسم الوارد أصلاً، أو الوارد خارج حدّ قسمه (ADR-015/018).
    /// كان الثاني يُسقَط صامتاً فيبدو الصادر مجيباً لكتبٍ أقلّ ممّا يجيب.
    /// </remarks>
    int HiddenRepliesCount = 0,

    // ── ADR-057: نوع الكتاب وخيارات الطباعة ──
    int? OutgoingBookTypeId = null, string? OutgoingBookTypeName = null,
    bool PrintEntity = true, bool PrintSubject = true, bool PageNumbers = true,
    SignaturePlacement SignaturePlacement = SignaturePlacement.LastPage);

public sealed record VersionResponse(int VersionNo, DateTime ChangedAt, int ChangedByUserId, string? ChangeNote);

// ----------------- Incoming -----------------
public sealed record CreateIncomingRequest(
    int? CompanyId, string? ExternalNumber, DateTime? ExternalDate,
    DateTime ReceivedDate, TimeSpan? ReceivedTime, int EntityId,
    string Subject, int? DocumentTypeId, ReceiveMethod ReceiveMethod,
    string? Keywords, string? Notes,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate);

public sealed record UpdateIncomingRequest(
    string? ExternalNumber, DateTime? ExternalDate,
    DateTime ReceivedDate, TimeSpan? ReceivedTime, int EntityId,
    string Subject, int? DocumentTypeId, ReceiveMethod ReceiveMethod,
    string? Keywords, string? Notes,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate);

public sealed record ChangeStatusRequest(IncomingStatus Status, string? Note);
/// <summary>إحالة لقسم واحد أو أكثر، بملاحظة لكل قسم وملاحظة عامة اختيارية (ADR-018).</summary>
public sealed record ForwardRequest(List<ForwardTargetDto> Departments, string? GeneralNote = null);
public sealed record ForwardTargetDto(int DepartmentId, string? Note = null);

/// <summary>قسم مُحال إليه الكتاب مع ملاحظته ومَن أحاله (ADR-018).</summary>
public sealed record IncomingAssignmentDto(
    int DepartmentId, string Name, string? Note, string AssignedByUserName, DateTime AssignedAt);

public sealed record IncomingListItem(
    int IncomingId, string? IncomingNumber, string? ExternalNumber,
    DateTime ReceivedDate, string Subject, string EntityName,
    IncomingStatus Status, List<string> DepartmentNames, decimal? AmountInIqd,
    /// <summary>شارةُ المعاملة في القائمة — `null` لمن لا معاملة له (ADR-045).</summary>
    /// <remarks>
    /// ⚠️ **المعرّف لا العنوان**: العنوان قد يحمل موضوع كتابٍ محجوبٍ عن الناظر، والشارة
    /// لا تحتاج إلا أن تقول «هذا الكتاب جزءٌ من خيط» وتفتحه عند النقر.
    /// </remarks>
    int? CaseFileId = null,
    /// <summary>مقتطفٌ من الملاحظات أو الكلمات المفتاحية حول كلمة البحث (ADR-067).</summary>
    string? MatchHint = null);

public sealed record IncomingDetail(
    int IncomingId, int CompanyId, string? IncomingNumber, int? Year, int? SerialNo,
    string? ExternalNumber, DateTime? ExternalDate,
    DateTime ReceivedDate, TimeSpan? ReceivedTime, int EntityId, string EntityName,
    string Subject, int? DocumentTypeId, string? DocumentTypeName,
    ReceiveMethod ReceiveMethod, int ReceivedByUserId, string ReceivedByUserName,
    IncomingStatus Status, List<IncomingAssignmentDto> Departments, string? LastAction, string? Keywords, string? Notes,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, decimal? AmountInIqd,
    List<ReplyLinkDto> Replies, DateTime CreatedAt,
    /// <summary>ردودٌ صادرة **محجوبةٌ بالعدد** عمّن لا يملك قسم الصادر (G20 — ADR-053).</summary>
    int HiddenRepliesCount = 0);

/// <summary>رابطُ ردّ — كتابٌ في الطرف الآخر مع لحظة ربطه (ADR-045).</summary>
/// <remarks>
/// عقدٌ واحد للجهتين: في <see cref="IncomingDetail"/> يحمل الصادرَ الذي ردّ،
/// وفي <see cref="OutgoingDetail"/> يحمل الواردَ المردود عليه. **وشكلٌ واحد يمنع تباعد
/// الطرفين** عند أول تعديل.
/// </remarks>
public sealed record ReplyLinkDto(int BookId, string? Number, DateTime Date, string Subject, DateTime LinkedAt);

/// <summary>حركةٌ في سجلّ الصادر (ADR-056). <c>RelatedIncoming*</c> لمن يرى ذلك الوارد وحده — وإلا <c>null</c>.</summary>
public sealed record OutgoingMovementItem(
    int MovementId, string Action, string Description,
    int? RelatedIncomingId, string? RelatedIncomingNumber,
    string PerformedByUserName, DateTime PerformedAt,
    /// <summary>تفاصيل أسطراً — ما تغيّر في الجداول بالقديم والجديد (ADR-057).</summary>
    string? Details = null);

/// <summary>نوع الكتاب الصادر (ADR-057) — نظيرُ <c>DocumentTypeRequest</c>.</summary>
public sealed record OutgoingBookTypeRequest(int? CompanyId, string Name);
public sealed record OutgoingBookTypeResponse(int OutgoingBookTypeId, int CompanyId, string Name);

/// <summary>المبلغ بالحروف (ADR-057).</summary>
public sealed record NumberWordsResponse(string Words);

public sealed record MovementLogItem(
    int MovementId, string Action, string Description,
    string? FromDepartment, string? ToDepartment,
    string PerformedByUserName, DateTime PerformedAt);

// ----------------- Archive -----------------
public sealed record ArchiveRequest(
    int? CompanyId, string Title, string? BookNumber, DateTime? BookDate,
    int? FromEntityId, int? ToEntityId, int? DocumentTypeId,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate,
    string? Keywords, string? Notes, string? BodyHtml,
    int? DepartmentId = null);

public sealed record ArchiveListItem(
    int ArchiveId, string ArchiveNumber, string Title, string? BookNumber,
    DateTime? BookDate, int? DocumentTypeId, decimal? AmountInIqd, DateTime CreatedAt);

/// <summary>مصدر الصفّ في عدسة الأرشيف — يحدّد أي شاشة تُفتح عند النقر.</summary>
public enum ArchiveSource { Incoming, Paper }

/// <summary>نتيجة استيراد ملف واحد ضمن دفعة.</summary>
public sealed record BulkImportRow(string FileName, bool Ok, int? ArchiveId, string? Number, string? Title, bool NeedsTitle, string? Error);

/// <summary>حصيلة استيراد دفعة أرشيف ورقي.</summary>
/// <remarks>
/// ⚠️ **الفشل جزئي لا كلّي عمداً:** ملفٌ تالف أو بامتداد ممنوع لا يُبطل الدفعة كلها —
/// وإلا صار على المالك أن يعثر على الملف المخالف بين مئة ملف ويُعيد الرفع من الصفر.
/// كل صفّ يحمل نتيجته، و<see cref="NeedTitleCount"/> يقول له كم صفّاً يحتاج عنواناً.
/// </remarks>
public sealed record BulkImportResult(
    int Total, int Created, int Failed, int NeedTitleCount, List<BulkImportRow> Rows);

/// <summary>
/// صفٌّ في **عدسة الأرشيف**: عرض موحّد يجمع الوارد المؤرشف والأضابير الورقية القديمة.
/// </summary>
/// <remarks>
/// ⚠️ الكتاب الوارد **لا يُنقل ولا يُنسخ** عند الأرشفة — يبقى `IncomingBook` واحداً برقمه
/// الرسمي ومرفقاته وسجل حركته وربطه بالصادر. الأرشيف **عدسة قراءة** فوقه لا صندوق يبتلعه؛
/// فالنقل كان سيمنح الكتاب رقمين رسميين ويُنشئ نسختين من الحقيقة ويقطع شبكة مراجعه.
///
/// <see cref="DepartmentNames"/> قد تكون **فارغة**: الإحالة متاحة في حالتَي «جديد/قيد
/// المراجعة» فقط، فمسار (جديد ← مغلق ← مؤرشف) يُنتج كتاباً بلا قسم — وهذا واقع أغلب
/// المؤرشف في البيانات الحالية، لا حالة نادرة. ولهذا **المحور الأساسي للعرض السنة/الشهر
/// والقسم فلتر ثانوي**.
/// </remarks>
public sealed record ArchiveLensItem(
    ArchiveSource Source,
    int Id,
    string Number,
    string Title,
    DateTime ArchivedAt,
    int Year,
    int Month,
    string? EntityName,
    string? DocumentTypeName,
    List<string> DepartmentNames,
    string? Note,
    /// <summary>مقتطفٌ من حقلٍ غير معروض حول كلمة البحث (ADR-067).</summary>
    string? MatchHint = null);

public sealed record ArchiveDetail(
    int ArchiveId, int CompanyId, string ArchiveNumber, string Title, string? BookNumber, DateTime? BookDate,
    int? FromEntityId, int? ToEntityId, int? DocumentTypeId,
    decimal? Amount, Currency? Currency, decimal? ExchangeRate, decimal? AmountInIqd,
    string? Keywords, string? Notes, string? BodyHtml, DateTime CreatedAt,
    // Hint: الاسم يُحلّ في الخادم (كما في IncomingDetail) ليبقى العميل رفيعاً — كانت شاشة
    //       التفاصيل تعرض «مستند ذو نوع #3» لأن المعرّف وحده كان يصل إليها.
    string? DocumentTypeName = null,
    int? DepartmentId = null,
    string? DepartmentName = null);

public sealed record AttachmentResponse(int AttachmentId, string FileName, string FileType, long FileSize, DateTime UploadedAt);

// ----------------- Reports -----------------
public sealed record FinancialRowDto(string Source, string Number, DateTime Date, string EntityName, decimal? Amount, Currency? Currency, decimal? AmountInIqd);
public sealed record FinancialReportDto(DateTime? From, DateTime? To, List<FinancialRowDto> Rows, decimal TotalIqd, int Count);
/// <param name="Action">الفعل الخام (Create/Approve…) — يبقى ليُفلتَر به من الواجهة.</param>
/// <param name="ActionLabel">عربيّته للعرض. **الاثنان معاً** لأن العرض يحتاج العربية والفلترة تحتاج المفتاح.</param>
public sealed record ActivityRowDto(
    DateTime Timestamp, int? UserId, string UserName,
    string Action, string ActionLabel,
    string EntityType, string EntityLabel,
    string? EntityId, string? Details);

public sealed record CountRowDto(string Label, int Count);

/// <param name="TotalCount">العدد الكلّي قبل القصّ — ليعرف القارئ أنه يرى جزءاً.</param>
public sealed record ActivityReportDto(
    DateTime? From, DateTime? To, List<ActivityRowDto> Rows, int TotalCount,
    List<CountRowDto> ByAction, List<CountRowDto> ByUser);

/// <param name="Value">المفتاح الخام كما في السجلّ (يُرسَل في الفلتر).</param>
/// <param name="Label">عربيّته (تُعرض للمستخدم).</param>
public sealed record LabeledValueDto(string Value, string Label);

/// <summary>مفردات السجلّ المعروفة — يملأ بها العميلُ قائمتَي الفلترة بلا تخمين ولا تثبيتٍ يشيخ.</summary>
public sealed record AuditVocabularyDto(List<LabeledValueDto> Actions, List<LabeledValueDto> Entities);

// ----------------- تقرير الترقيم (ADR-070) -----------------
public sealed record NumberingRowDto(
    int From, int To, NumberingLineType Type, bool Reused, string Number, string Status,
    string? Title, string? EntityName, DateTime? Date, string? Who, DateTime? At, string? Note);

/// <param name="Total">كلُّ المطابق — وقد يزيد على <paramref name="Rows"/> المعروض.</param>
public sealed record NumberingReportDto(
    NumberingKind Kind, int Year, List<int> Years, NumberingSummary Summary, int Total, List<NumberingRowDto> Rows);

// ----------------- التقارير التفصيلية -----------------
public sealed record OutgoingDetailRowDto(
    int OutgoingId, string Number, DateTime Date, string Subject, string EntityName,
    BookStatus Status, string StatusLabel, string CreatedBy, string? ApprovedBy,
    DateTime? ApprovedAt, decimal? Amount, Currency? Currency, decimal? AmountInIqd);

/// <param name="Drafts">عدد المسودّات — **تُعدّ ولا تدخل المجموع** (درس ADR-029).</param>
/// <param name="ApprovedTotalIqd">مجموع **المعتمد وحده** بالدينار.</param>
public sealed record OutgoingDetailReportDto(
    List<OutgoingDetailRowDto> Rows, int Count, int Drafts, int Approved, decimal ApprovedTotalIqd);

public sealed record ArchiveDetailRowDto(
    bool IsIncoming, string SourceLabel, string Number, DateTime Date, string Title,
    string? EntityName, string? DocumentType, string Departments, decimal? AmountInIqd);

/// <param name="TotalIqd">مجموع **الأضابير وحدها** — الوارد المؤرشف بلا مبلغ (قرار 2026-07-25).</param>
public sealed record ArchiveDetailReportDto(
    List<ArchiveDetailRowDto> Rows, int Count, int IncomingCount, int PaperCount, decimal TotalIqd);

/// <param name="DaysOverdue">أيام التأخّر — **صفرٌ لغير المتأخّرة** (والعميل يعرضها «—»).</param>
public sealed record TaskDetailRowDto(
    int TaskId, string Number, string Title, string TypeLabel, string PriorityLabel,
    DmsTaskStatus Status, string StatusLabel, int ProgressPercent, DateTime DueDate,
    string DepartmentName, string AssignedTo, string CreatedBy,
    bool IsOverdue, int DaysOverdue, DateTime? CompletedDate);

/// <param name="AverageProgress">متوسّط إنجاز **النشِطة وحدها** — ضمُّ المكتملة يرفعه كذباً.</param>
public sealed record TaskDetailReportDto(
    List<TaskDetailRowDto> Rows, int Count, int Active, int Overdue, int Completed,
    int AverageProgress, List<CountRowDto> ByStatus);

// ----------------- Backup -----------------
/// <remarks><c>FileExists</c> (ADR-062): ملفّ النسخة على القرص — <c>false</c> ⟵ «الملف مفقود»: لا تنزيل ولا استعادة، والحذف مسموح.</remarks>
public sealed record BackupRecordDto(int BackupRecordId, DateTime CreatedAt, int? CreatedByUserId, string FileName, long SizeBytes, BackupType Type, BackupScope Scope, RetentionCategory Category, BackupStatus Status, string? Note, bool FileExists = true, bool Encrypted = false);

/// <summary>ملفُّ نسخةٍ على القرص لا يعرفه النظام (ADR-059).</summary>
public sealed record UnrecordedBackupDto(string FileName, long SizeBytes, DateTime ModifiedAtUtc, bool HasFiles,
    string? AppVersion, string? LastMigration, DateTime? CreatedAtUtc, string? Problem);

/// <summary>
/// تغطية النسخ الاحتياطي — عمر آخر نسخة **كاملة** ومدى إلحاح أخذ واحدة جديدة، **وصحّة النسخ ككلّ** (ADR-062).
/// </summary>
/// <remarks>
/// المجدولة صارت «قاعدة فقط» فهي لا تحمي المرفقات؛ الحماية من نسخة كاملة يدوية.
/// <paramref name="FullUrgency"/>: <c>Ok</c> · <c>Soon</c> (٣ أيام) · <c>Urgent</c> (يوم/يومان) ·
/// <c>Overdue</c> (تجاوزت الحدّ **أو لم تُؤخذ قط**).
/// <paramref name="Urgency"/> (ADR-062): **الأشدّ** بينه وبين تنبيهات الصحّة — الجدولة متوقّفة (Soon) ·
/// لا نسخة منذ أكثر من يومين (Urgent) · سجلّاتٌ ملفّها مفقود (Soon). و<paramref name="Warnings"/> نصوصُها
/// بالشدّة، و<paramref name="Message"/> أوّلُها (فيبقى العميل الأقدم صادقاً).
/// ⚠️ **والمفقود ملفُّه لا يُحسب نسخةً** في أيّ رقمٍ هنا.
/// </remarks>
public sealed record BackupCoverageDto(
    DateTime? LastFullBackupAt, int? DaysSinceFullBackup, int MaxAgeDays, string Urgency, string Message,
    string? FullUrgency = null, bool ScheduleEnabled = true, int? DaysSinceAnyBackup = null, int MissingFiles = 0,
    IReadOnlyList<string>? Warnings = null);

/// <summary>مسار المرآة — يُدخله المالك في كل مرة، **بلا افتراض** (قراره).</summary>
public sealed record MirrorRequest(string TargetPath);

/// <summary>استعادة من مرآة — تتطلب كلمة التأكيد نفسها («استعادة»).</summary>
public sealed record MirrorRestoreRequest(string SourcePath, string Confirmation);
public sealed record BackupScheduleDto(BackupFrequency Frequency, bool Enabled, int Hour, DateTime? LastRunAt, DateTime? NextRunAt);
public sealed record UpdateBackupScheduleRequest(BackupFrequency Frequency, bool Enabled, int Hour);
/// <summary>بدء رفع نسخةٍ من جهاز المستخدم (ADR-055).</summary>
public sealed record StartBackupUploadRequest(string FileName, long SizeBytes);

public sealed record RestoreBackupRequest(string Confirmation, string? Secret = null);

// ───────────── تشفير النسخ والفلاش (ADR-072) ─────────────
/// <param name="Problem">إعدادٌ تالف — النسخ تفشل حتى يُعاد إعداده.</param>
public sealed record BackupEncryptionDto(bool Active, DateTime? KeyCreatedAt, string? Problem);
public sealed record PrepareEncryptionRequest(string AccountPassword, string Password);
public sealed record PrepareEncryptionResponse(string RecoveryCode);
public sealed record ConfirmEncryptionRequest(string CodeTail);
public sealed record ChangeBackupPasswordRequest(string CurrentSecret, string NewPassword);
public sealed record BackupSecretRequest(string? Secret);
public sealed record BackupSecretKindDto(string Kind);
public sealed record DisableEncryptionRequest(string AccountPassword);
public sealed record FlashBackupRequest(string Root, bool Full);

// ----------------- Audit / Verify -----------------
public sealed record AuditResponse(long LogId, int? UserId, string Action, string EntityType, string? EntityId, string? Details, DateTime Timestamp);
/// <summary>نتيجة التحقق — و`Verdict` (Genuine · Withdrawn · Tampered) مع عنوانه وملاحظته بنصّ صفحة الهاتف العامّة نفسه (ADR-061).
/// الحقول الجديدة اختيارية فلا يتأثّر عميلٌ أقدم.</summary>
public sealed record VerifyResponse(bool IsValid, string Message, string? Number, string? Date, string? Entity, string? AmountInIqd, bool FoundInDb,
    string? Verdict = null, string? Title = null, string? Note = null, string? CompanyName = null, int? VersionNo = null);

// ═══════════════ البروفايل الشخصي (ADR-033) ═══════════════

/// <summary>هويّتي كما أراها — **قراءةٌ خالصة، ولا حقلَ تحريرٍ واحد**.</summary>
/// <remarks>
/// 🔴 **لا تُضَف هنا نقطةُ تعديلٍ للاسم** (قرار المالك 2026-08-10): لا اسم الحساب ولا
/// الاسم الرسمي. الاسم في الكتب الرسمية والإيصالات وسجلّ التدقيق، وتغييرُه بيد صاحبه
/// يفصل ما وُقّع باسمٍ عمّن يحمله اليوم. يبقى بيد السوبر أدمن ورئيس الشركة وصاحب صلاحية
/// إدارة الموظفين.
/// </remarks>
public sealed record MyProfileResponse(
    int UserId, string FullName, string Username, UserRole Role,
    string? CompanyName, string? DepartmentName,
    int? EmployeeId, string? EmployeeFullName, string? EmployeeFullNameEn,
    string? Position, DateTime? HireDate, string? NationalId, string? Phone,
    string? Address, bool HasPhoto,
    /// <summary>يغيّر صورته من بروفايله؟ — صاحبُ بطاقةٍ أو السوبر أدمن (ADR-056). والواجهة مرآةٌ له.</summary>
    bool CanChangePhoto = false)
{
    /// <summary>هل لحسابي بطاقةُ موظف في هذه الشركة؟ الواجهة تُخفي تبويبَي الإجازات والرواتب إن لا.</summary>
    public bool IsLinkedToEmployee => EmployeeId is not null;
}

/// <summary>طلب إجازةٍ لنفسي — **بلا <c>RequiresApproval</c> وبلا <c>DeductFromSalary</c>**.</summary>
/// <remarks>
/// 🔴 **غيابُ الحقلين هو الأمان نفسه لا نقصٌ في العقد**: لو قَبِل العقد <c>RequiresApproval</c>
/// لمنح الموظف نفسه إجازةً مقبولةً فور تسجيلها، ولو قَبِل <c>DeductFromSalary</c> لاختار
/// «بلا حسم» دائماً. الخادم يفرض الأولى <c>true</c>، والثانية قرارُ المراجع.
/// </remarks>
public sealed record MyLeaveRequest(
    LeaveType LeaveType, DateTime FromDate, DateTime ToDate, string? Notes);

/// <summary>شهرٌ من رواتبي — **مُسدَّدٌ حصراً**، وبتفصيلٍ يُفهم منه الرقم.</summary>
public sealed record MyPayslipResponse(
    int PeriodId, int Year, int Month, string MonthLabel,
    decimal BaseSalary, int EligibleDays, int WorkingDays, int AbsenceDays,
    decimal AbsenceDeduction, decimal? BonusAmount, decimal? DeductionAmount,
    decimal NetSalary, decimal NetSalaryIqd, Currency Currency,
    PayrollPaymentStatus PaymentStatus, string PaymentStatusLabel, DateTime? PaidAt);

/// <summary>حسابٌ صالح للربط ببطاقة موظف (ADR-033).</summary>
public sealed record LinkableUserResponse(int UserId, string FullName, string Username, UserRole Role);

public sealed record LinkUserRequest(int UserId);

// ----------------- Tasks (وحدة المهام — ADR-037) -----------------

/// <summary>إنشاء مهمة.</summary>
/// <remarks>
/// ⚠️ **<c>AssignedToUserId</c> اقتراحٌ لا أمر**: مَن لا يملك <c>CanManageTasks</c> يُسنَد
/// لنفسه **قسراً** ويُتجاهَل ما أرسله — لا يُرفض طلبُه. الرفضُ يُفشل النموذج بلا سببٍ مفهوم،
/// والقسر يُنتج مهمةً صحيحة هي بالضبط ما يستطيعه.
/// </remarks>
public sealed record CreateTaskRequest(
    string Title, string? Description,
    DmsTaskType TaskType, DmsTaskPriority Priority,
    DateTime DueDate, DateTime? StartDate,
    int? DepartmentId, int? AssignedToUserId,
    int? RelatedIncomingId, int? RelatedOutgoingId,
    bool IsRecurring = false, DmsRecurrencePattern? RecurrencePattern = null,
    int? RecurrenceInterval = null, DateTime? RecurrenceEndDate = null,
    string? Notes = null, int? CompanyId = null);

/// <summary>تعديل مهمة — **<c>RowVersion</c> نصٌّ base64** لا مصفوفةَ أرقام.</summary>
public sealed record UpdateTaskRequest(
    string Title, string? Description, DmsTaskPriority Priority,
    DateTime DueDate, DateTime? StartDate,
    int? DepartmentId, int? RelatedIncomingId, int? RelatedOutgoingId,
    string? Notes, string RowVersion,
    /// <summary>سبب التعديل — إلزاميّ عند تغيير العنوان أو الموعد أو الأولوية أو القسم.</summary>
    string? Reason = null);

public sealed record ChangeTaskStatusRequest(DmsTaskStatus NewStatus, string? Reason);
/// <param name="Reason">سبب **تقليل** النسبة — إلزاميّ عند التراجع، ويُتجاهل عند التقدّم.</param>
public sealed record TaskProgressRequest(int Percent, string? Comment, string? Reason = null);
/// <param name="KeepPreviousAsParticipant">
/// هل يبقى المسؤول السابق **مشاركاً يرى المهمة**؟ (ADR-037 — يُسأل صراحةً)
/// 🔴 **الافتراض `true`**: مَن عمل على مهمةٍ يبقى اسمُه في سجلّها، ونزعُ رؤيته يجعله يقرأ
/// اسمه في مكانٍ لا يبلغه. والنزع **قرارٌ يُتّخذ** لا سلوكٌ صامت.
/// </param>
public sealed record ReassignTaskRequest(int AssignedToUserId, bool KeepPreviousAsParticipant = true);

/// <summary>إضافة مشارك — **مستخدمٌ أو قسم، لا الاثنان**.</summary>
public sealed record AddParticipantRequest(int? UserId, int? DepartmentId, string? Note);

/// <summary>مشاركٌ في مهمة.</summary>
public sealed record TaskParticipantResponse(
    int ParticipantId,
    int? UserId, string? UserName,
    int? DepartmentId, string? DepartmentName,
    string DisplayName,
    string? Note,
    int AddedByUserId, string AddedByUserName, DateTime AddedAt,
    bool IsRemoved, DateTime? RemovedAt);
public sealed record ReopenTaskRequest(string Reason);
public sealed record TaskCommentRequest(string Text);

/// <summary>مهمة كاملة.</summary>
/// <remarks>
/// 🔴 **كل حقلٍ تحسبه الخدمة يعبر هنا** — <c>IsOverdue</c> و<c>DaysRemaining</c> والأسماء
/// المشتقّة. وسقوطُ حقلٍ محسوبٍ من العقد يجعله **فارغاً دائماً** عند العميل بلا خطأ بناء
/// ولا اختبارٍ يكشفه: وقع حرفياً في <c>PaidAt</c> فكلّف ميزةً ميتة أسبوعاً (ADR-026).
/// </remarks>
public sealed record TaskResponse(
    int TaskId, string? TaskNumber, string Title, string? Description,
    DmsTaskType TaskType, string TaskTypeLabel,
    DmsTaskPriority Priority, string PriorityLabel,
    DmsTaskStatus Status, string StatusLabel,
    int ProgressPercent,
    DateTime DueDate, DateTime? StartDate, DateTime? CompletedDate,
    bool IsOverdue, int DaysOverdue, int DaysRemaining,
    int? DepartmentId, string? DepartmentName,
    int? AssignedToUserId, string? AssignedToUserName,
    int CreatedByUserId, string CreatedByUserName,
    int? RelatedIncomingId, string? RelatedIncomingNumber,
    int? RelatedOutgoingId, string? RelatedOutgoingNumber,
    bool IsRecurring, DmsRecurrencePattern? RecurrencePattern, int? RecurrenceInterval,
    DateTime? RecurrenceEndDate, int? ParentRecurringTaskId,
    string? Notes, DateTime CreatedAt, DateTime? UpdatedAt,
    string RowVersion,
    /// <summary>الحالات المسموح الانتقال إليها — **من مصفوفة المجال** لا من تخمين الواجهة.</summary>
    List<DmsTaskStatus> NextStatuses,
    /// <summary>هل يملك الطالبُ تعديلَ هذه المهمة؟ — فلا تُعرض أزرارٌ تردّ 403.</summary>
    bool CanEdit);

/// <summary>صفٌّ في قائمة المهام — أخفُّ من <see cref="TaskResponse"/>.</summary>
public sealed record TaskListItemResponse(
    int TaskId, string? TaskNumber, string Title,
    DmsTaskType TaskType, DmsTaskPriority Priority, string PriorityLabel,
    DmsTaskStatus Status, string StatusLabel,
    int ProgressPercent, DateTime DueDate,
    bool IsOverdue, int DaysOverdue, int DaysRemaining,
    int? DepartmentId, string? DepartmentName,
    int? AssignedToUserId, string? AssignedToUserName,
    int AttachmentCount,

    /// <summary>الحالات المسموح الانتقال إليها — **من مصفوفة `TaskWorkflow` لا من العميل**.</summary>
    /// <remarks>
    /// 🔴 أُضيفت للوحة الكانبان (الدفعة ٧): اللوحة تُبرز **أعمدة الإفلات الصالحة وحدها**،
    /// ومعرفةُ ذلك تحتاج المصفوفة. ونسخُها في Dart كان يعني **مصفوفتين تتباعدان** — فأوّل
    /// تعديلٍ على الانتقالات يجعل اللوحة تَعِد بإفلاتٍ يرفضه الخادم.
    /// ⚠️ **وقائمةٌ فارغة تعني حالةً نهائية** (ملغاة) — لا «لم تُحسب بعد».
    /// </remarks>
    List<DmsTaskStatus> NextStatuses);

public sealed record TaskListResponse(List<TaskListItemResponse> Items, int Total, int Page, int PageSize);

/// <summary>قيدٌ في سجلّ المهمة الشاهد.</summary>
public sealed record TaskUpdateResponse(
    int UpdateId, DmsTaskUpdateType UpdateType, string Description,
    string? OldValue, string? NewValue, string? Comment,
    int UpdatedByUserId, string UpdatedByUserName, DateTime UpdatedAt);

public sealed record TaskSummaryResponse(
    int Total, int Active, int Overdue, int DueToday, int CompletedThisMonth, int MineActive);

/// <summary>مستخدمٌ يصلح مسؤولاً عن مهمة.</summary>
public sealed record AssignableUserResponse(int UserId, string FullName, string Username, UserRole Role);

// ----------------- Notifications (ADR-038) -----------------

/// <summary>إشعارٌ واحد — **بلا `RecipientUserId`**: كلُّ ما يصل العميلَ هو إشعاراتُه هو.</summary>
/// <remarks>
/// 🔐 **غيابُ الحقل جزءٌ من الأمان لا نقصٌ في العقد** (نظير `MyLeaveRequest` في ADR-033):
/// حقلٌ يحمل المستلِم يُغري بقبوله في الطلب يوماً ما — والقاعدة أن المستلِم **يُشتقّ من
/// الجلسة ولا يُقبل من العميل**.
/// </remarks>
public sealed record NotificationResponse(
    long NotificationId, string Title, string Body, string Category,
    string? EntityType, int? EntityId, NotificationPriority Priority,
    bool IsRead, DateTime? ReadAt, DateTime CreatedAt);

/// <summary>
/// عددُ غير المقروء في شركةٍ **غير الفعّالة** (ADR-046).
/// </summary>
/// <remarks>
/// 🔐 **عددٌ واسمُ شركةٍ فقط — بلا عنوانٍ ولا متنٍ ولا معرّف كيان.** الغرضُ **الإعلان عن
/// وجودها لا عرضُها**، نظير قاعدة «المحجوب بالعدد فقط» في المعاملات (ADR-045).
/// </remarks>
public sealed record CompanyUnreadResponse(int CompanyId, string CompanyName, int Unread);

public sealed record NotificationListResponse(
    List<NotificationResponse> Items, int Total, int Page, int PageSize,
    List<CompanyUnreadResponse> OtherCompanies);

// ----------------- العمليات الخلفية (حدّ Cloudflare ~100 ثانية) -----------------
/// <summary>حالة عمليةٍ طويلة — تُعاد عند بدئها (202) وعند كل سؤالٍ عن تقدّمها.</summary>
/// <param name="Result">حصيلة العملية عند نجاحها (سجلّ النسخة · نتيجة المرآة …).</param>
public sealed record JobResponse(
    Guid Id, string Kind, string Title, JobState State, string? Stage, int? Percent,
    string? Message, object? Result, DateTime StartedAt, DateTime? FinishedAt)
{
    public static JobResponse From(JobInfo j) => new(
        j.Id, j.Kind, j.Title, j.State, j.Stage, j.Percent, j.Message, j.Result, j.StartedAt, j.FinishedAt);
}


// ----------------- إيقاف النظام وشريط الإعلان (ADR-050) -----------------
/// <summary>حالة الإيقاف كما تُعرض — <c>ByName</c> للسوبر أدمن وحده.</summary>
public sealed record LockdownDto(bool Active, string? Message, DateTime? Since, string? ByName);

/// <summary>شريط الإعلان — لا يُرسَل إلا لطلبٍ مصادَق (قد يحمل نصّاً داخلياً).</summary>
public sealed record AnnouncementDto(bool Visible, string? Text, AnnouncementKind Kind, DateTime? UpdatedAt);

/// <summary>
/// ردّ <c>GET /api/system/status</c> — عامٌّ بلا مصادقة (ليعرف العميل متى يعود النظام).
/// </summary>
/// <param name="Maintenance">صيانة الاستعادة — تحجب **الجميع**.</param>
/// <param name="Announcement"><c>null</c> لغير المصادَق أو حين لا يوجد نصّ.</param>
public sealed record SystemStatusResponse(
    bool Maintenance, string? Reason, DateTime? Since,
    LockdownDto Lockdown, AnnouncementDto? Announcement,
    // 🔐 **إصدار الخادم للمصادَق وحده (ADR-054)** — النقطة مفتوحةٌ للعالم عبر الدومين، وكشفُ
    //    الإصدار للمجهول يدلّ المهاجم على ما يبحث عنه. وبه تنبّه الواجهةُ السوبرَ أدمن إلى تحديثٍ ناقص.
    string? Version = null,
    // قفل الشاشة عند الخمول (ADR-069) — للمصادَق وحده؛ 0 = متوقّف.
    int? IdleLockMinutes = null,
    // القائمة البيضاء (ADR-071): هل هذا الطالب ممنوعٌ بعنوانه؟ `null` = لا يُعرف (رمزٌ منتهٍ من خارج الشبكة).
    bool? NetworkBlocked = null, string? ClientAddress = null);

/// <summary>«حول النظام» — ما يعمل على الخادم الآن (ADR-054). للمصادَق وحده.</summary>
/// <param name="Version">الإصدار <c>0.9.0</c> — من `VERSION` عبر ملف التجميع.</param>
/// <param name="Commit">رمز الـcommit المختصر — أيُّ كودٍ بالضبط.</param>
/// <param name="LatestMigration">آخر مهاجرةٍ في الكود — و<paramref name="AppliedMigration"/> آخرُ ما طُبّق على القاعدة.</param>
public sealed record SystemAboutResponse(
    string Version, string? Commit, DateTime? BuiltAtUtc,
    string? LatestMigration, string? AppliedMigration, int MigrationCount);

/// <summary>لوحة التحكّم للسوبر أدمن: الحالتان والنصوص المحفوظة.</summary>
public sealed record SystemControlResponse(
    LockdownDto Lockdown, AnnouncementDto Announcement,
    IReadOnlyList<string> SavedLockdownTexts, IReadOnlyList<string> SavedAnnouncementTexts,
    int IdleLockMinutes);

public sealed record SetLockdownRequest(bool Active, string? Message);
public sealed record SetAnnouncementRequest(bool Visible, string? Text, AnnouncementKind Kind);
public sealed record SetNetworkRequest(NetworkMode Mode, List<NetworkEntry>? Entries, List<string>? RemoteUsers,
    bool? AutoOffice = null); // null = كما هو

/// <summary>شاشة القائمة البيضاء (ADR-071).</summary>
/// <param name="ClientAddress">عنوان مَن يسأل كما يراه الخادم، و<paramref name="Suggestion"/> ما يُضاف للسماح به.</param>
public sealed record NetworkAccessResponse(
    NetworkMode Mode, List<NetworkEntry> Entries, List<string> RemoteUsers,
    string ClientAddress, bool ClientListed, string? Suggestion,
    List<NetworkUserDto> Users, List<NetworkAttemptDto> Recent,
    bool AutoOffice, IReadOnlyList<string> OfficeAddresses, DateTime? OfficeChangedAt, DateTime? OfficeSeenAt,
    LanAccessDto? Lan);

/// <summary>الدخول المباشر من شبكة المكتب (ADR-073) — <c>ExpiresAt</c> فارغٌ حتى تصدر الشهادة.</summary>
public sealed record LanAccessDto(int Port, string Host, IReadOnlyList<string> Addresses, DateTime? ExpiresAt, string? LastError);
public sealed record NetworkUserDto(string Username, string FullName, UserRole Role);

/// <summary>عنوانٌ ليس في القائمة حاول أصحابُه الدخول. <c>Username</c> فارغٌ لمن لم يُعرف (دخولٌ فاشل).</summary>
public sealed record NetworkAttemptDto(string Address, string? Username, string? FullName, DateTime LastAt, int Days, bool Blocked);

public sealed record SetIdleLockRequest(int Minutes);
public sealed record UnlockRequest(string Password);
public sealed record SavedTextRequest(SavedTextKind Kind, string Text);

/// <summary>
/// طلب تصفير قاعدة البيانات بالكامل — محصور بالسوبر أدمن حصراً.
/// Hint: يتطلّب كلمة مرور السوبر أدمن الفعلية + كلمة التأكيد «تصفير» لمنع التنفيذ بالخطأ.
/// </summary>
public sealed record ResetDatabaseRequest(string Password, string Confirmation);