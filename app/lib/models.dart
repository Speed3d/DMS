// نماذج البيانات (DTOs) المطابقة لعقود الـ API.

// نماذج وحدة الموظفين والرواتب في ملف مستقلّ (الملف هنا تجاوز الألف سطر)، وتُعاد
// تصديرها فيصل إليها كل من يستورد `models.dart` كالمعتاد بلا استيراد ثانٍ.
export 'models_hr.dart';
export 'models_tasks.dart';
export 'models_system.dart';

/// يقرأ **لحظةً زمنية** من الخادم بوصفها UTC صريحاً.
///
/// 🔴 **عطلٌ بلّغ عنه المالك (2026-08-12): الأوقات متأخّرة ثلاث ساعات، والتاريخ يتأخّر يوماً.**
///
/// السبب في حرفٍ واحد: الخادم يرسل `"2026-08-11T21:31:00.846"` **بلا `Z`** — لأن EF يقرأ
/// `datetime2` من SQL Server بـ`Kind = Unspecified`، و`System.Text.Json` لا يضيف علامة
/// منطقةٍ لما لا يعرف منطقته. والقيمة **UTC فعلاً**، لكن `DateTime.parse` في Dart يقرأ نصّاً
/// بلا منطقةٍ على أنه **محليّ** — فيصير `toLocal()` بلا أثر، ويُعرض وقتُ غرينتش على أنه وقت
/// بغداد. (سُجّل الحدث 21:31 UTC وعُرض 21:31 والساعة عند المالك 00:31 من اليوم التالي.)
///
/// ⚠️ **ولا يُستعمل هذا للتواريخ التقويمية** (`Date` · `BookDate` · `HireDate`): تلك **أيامٌ
/// لا لحظات**، وتحويلُها بالمنطقة الزمنية يُنقص يوماً من كتابٍ مؤرَّخ في الأول من الشهر.
/// **التفريق بين اللحظة واليوم هو كلُّ الأمر هنا** — وخلطهما ينتج عطلاً معكوساً.
DateTime parseInstant(String? raw) {
  if (raw == null || raw.isEmpty) return DateTime.now().toUtc();
  // نصٌّ يحمل منطقته (Z أو ±hh:mm) يُقرأ كما هو؛ وما لا يحملها فهو UTC من خادمنا.
  final hasZone = raw.endsWith('Z') ||
      RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(raw);
  return (DateTime.tryParse(hasZone ? raw : '${raw}Z') ?? DateTime.now()).toUtc();
}

/// قيمةُ منسدلةٍ **مضمونٌ وجودها بين خياراتها** — أو `null`.
///
/// 🔴 **عطلٌ بلّغ عنه المالك (2026-08-12):**
/// `There should be exactly one item with [DropdownButton]'s value: 7` — شاشة الوارد تسقط
/// عند فتحها.
///
/// السبب: قيمة المرشِّح **محفوظةٌ في مزوّد يعيش أطول من الشاشة**، وقائمةُ خياراتها تُجلب
/// **غير متزامنة**. ففي أول إطارٍ بعد إعادة التحميل تكون القيمة 7 والقائمة **فارغة بعد** —
/// وMaterial يؤكّد وجودَ عنصرٍ واحدٍ بالضبط بقيمة المنسدلة، فيرمي.
/// ويقع الأمر نفسه إن **حُذف** القسم أو النوع المحفوظ: قيمةٌ لا خيار لها إلى الأبد.
///
/// ⚠️ **علاجٌ بالعرض لا بالحالة**: لا نمسّ المزوّد هنا — تعديلُ مزوّد أثناء البناء رمى
/// `Tried to modify a provider while the widget tree was building` في بلاغٍ سابق (2026-08-06).
/// فتُعرض «الكل» ريثما تصل القائمة، وتعود القيمة للظهور من تلقائها حين تصل.
///
/// 🔴 **وهذه عائلةٌ لا حالة**: ثلاث منسدلات في المستودع تشترك في النمط (قسمُ الوارد ·
/// نوعُ المستند · قسمُ الأرشيف) — وقد أُصلح نظيرُها في 2026-07-26 **في موضعٍ واحد فقط**،
/// فبقي الاثنان الآخران ينتظران بلاغاً. دالّةٌ واحدة تخدمها كلها.
T? safeDropdownValue<T>(T? value, Iterable<T> allowed) =>
    value != null && allowed.contains(value) ? value : null;

class AuthResult {
  final String accessToken;
  final DateTime accessExpires;
  final String refreshToken;
  final int userId;
  final String fullName;
  final String username;
  final String role;
  final List<int> companyIds;
  final bool mustChangePassword;

  /// وصول المستخدم **في كل شركة على حدة** (ADR-017) — تحتاجه القائمة الجانبية لتتبدّل
  /// مع تبديل الشركة بلا إعادة دخول.
  final List<CompanyAccess> companies;

  AuthResult({
    required this.accessToken,
    required this.accessExpires,
    required this.refreshToken,
    required this.userId,
    required this.fullName,
    required this.username,
    required this.role,
    required this.companyIds,
    required this.mustChangePassword,
    required this.companies,
  });

  bool get isSuperAdmin => role == 'SuperAdmin';

  /// الأدوار المعفاة من تقييد الأقسام — وصول كامل في كل شركاتها (مرآة لقاعدة الباك-إند).
  bool get _isExempt => role == 'SuperAdmin' || role == 'President';

  CompanyAccess? accessIn(int? companyId) {
    if (companyId == null) return null;
    for (final c in companies) {
      if (c.companyId == companyId) return c;
    }
    return null;
  }

  /// أقسام النظام المسموحة في الشركة الفعّالة.
  ///
  /// Hint: المعفَون يرون كل شيء حتى لو كانوا بلا إسناد أصلاً (السوبر أدمن قد يكون بلا شركة).
  List<String> modulesIn(int? companyId) {
    if (_isExempt) return kAllModules;
    return accessIn(companyId)?.modules ?? const [];
  }

  /// هل يملك المستخدم صلاحية الوصول للقسم في الشركة الفعّالة؟
  bool hasModule(String module, int? companyId) => modulesIn(companyId).contains(module);

  /// صلاحية اعتماد الصادر في الشركة الفعّالة.
  bool canApproveIn(int? companyId) => _isExempt || (accessIn(companyId)?.canApprove ?? false);

  /// صلاحية **كتابة** بطاقات الموظفين في الشركة الفعّالة (ADR-025).
  ///
  /// المعفَون (سوبر أدمن/رئيس) يملكونها بحكم دورهم — نظير ما يفعله `HttpCurrentUser`
  /// في الباك-إند، فالسوبر أدمن قد يكون بلا إسناد لأي شركة أصلاً.
  bool canManageEmployeesIn(int? companyId) =>
      _isExempt || (accessIn(companyId)?.canManageEmployees ?? false);

  /// صلاحية **كتابة** كشوف الرواتب — علَمٌ مستقلّ (ADR-025).
  bool canManagePayrollIn(int? companyId) =>
      _isExempt || (accessIn(companyId)?.canManagePayroll ?? false);

  /// صلاحية **إدارة مهام الآخرين** — علَمٌ مستقلّ (ADR-037).
  bool canManageTasksIn(int? companyId) =>
      _isExempt || (accessIn(companyId)?.canManageTasks ?? false);

  /// صلاحية **إدارة الوارد** — الربط بالصادر وفكّه وتغيير الحالات (ADR-045).
  ///
  /// 🔴 **كان العلَم مفكوكاً من JSON منذ ADR-015 وبلا قارئٍ هنا إطلاقاً**، فكانت الشاشة
  /// تحرس الربط **بمقارنة الدور** (مدير فأعلى) — فيُخفى الزرّ عن موظفٍ يملك الصلاحية فعلاً
  /// والخادم يقبل طلبه. **حارسُ واجهةٍ أضيق من حارس الخادم يُخفي ما هو مسموح.**
  ///
  /// ⚠️ **والإعفاء بالدور إلزاميّ هنا**: السوبر أدمن قد يكون **بلا إسناد لأيّ شركة** فلا
  /// يحمل توكنه خريطة العلَم أصلاً. ونظيرُ هذا في الخادم `HttpCurrentUser` **يفتقده**،
  /// فيُعوَّض هناك بفحص الدور في الخدمة (`IncomingService`) لا بالعلَم وحده.
  bool canManageIncomingIn(int? companyId) =>
      _isExempt || (accessIn(companyId)?.canManageIncoming ?? false);

  factory AuthResult.fromJson(Map<String, dynamic> j) => AuthResult(
        accessToken: j['accessToken'],
        accessExpires: DateTime.tryParse(j['accessExpires'] ?? '') ?? DateTime.now(),
        refreshToken: j['refreshToken'],
        userId: j['userId'],
        fullName: j['fullName'] ?? '',
        username: j['username'] ?? '',
        role: j['role'] ?? 'Reader',
        companyIds: j['companyIds'] != null ? List<int>.from(j['companyIds']) : [],
        mustChangePassword: j['mustChangePassword'] ?? false,
        companies: j['companies'] != null
            ? (j['companies'] as List).map((e) => CompanyAccess.fromJson(e)).toList()
            : const [],
      );

  Map<String, dynamic> toJson() => {
        'accessToken': accessToken,
        'accessExpires': accessExpires.toIso8601String(),
        'refreshToken': refreshToken,
        'userId': userId,
        'fullName': fullName,
        'username': username,
        'role': role,
        'companyIds': companyIds,
        'mustChangePassword': mustChangePassword,
        'companies': companies.map((c) => c.toJson()).toList(),
      };
}

/// أقسام النظام العشرة — مصدر واحد بدل تكرار القائمة في الشاشات.
///
/// ⚠️ **مرآةٌ لمصفوفة `AppModuleExtensions.Individual` في الباك-إند** — قسمٌ ناقص هنا لا يظهر
/// مربّعه في شاشة المستخدمين، فتموت صلاحيته بصمت (نمط «ميزة بلا مدخل»).
const List<String> kAllModules = [
  'Outgoing', 'Incoming', 'Archive', 'Reports', 'Users', 'Settings', 'Backup',
  'Employees', 'Payroll', 'Tasks',
];

/// الأقسام التي تُؤشَّر **افتراضياً** لإسنادٍ جديد — مرآةُ `AppModule.All = 127`.
///
/// 🔴 **الفرق عن [kAllModules] هو جوهر ADR-025، لا تفصيلٌ تجميلي.** «الموظفون» و«الرواتب»
/// **و«المهام»** (ADR-037) خارج هذه القائمة عمداً: تُمنح صراحةً أو لا تُمنح، والرواتب أحسّ
/// بيانات في النظام.
///
/// ⚠️ **وكان العيب هنا حيّاً:** الشاشة كانت تُهيّئ كل إسنادٍ جديد بـ[kAllModules]، فيبدأ
/// مربّعا الموظفين والرواتب **مؤشَّرَين**. والخادم يقبل ما يُرسله العميل (`ResolveModules`
/// لا يجرّد إلا القارئ) ⇒ فكلُّ مستخدمٍ يُسنَد لشركة كان ينال رواتبها ما لم ينتبه المسؤول
/// ويُلغِ التأشير. وحارسُ `All = 127` في الخادم يحمي المسار الذي **لا يرسل فيه العميل
/// شيئاً** — والواجهة ترسل كل شيء دائماً، فالتفّت عليه.
///
/// ⇒ **كل قسمٍ يُضاف مستقبلاً خارج `AppModule.All` يجب أن يبقى خارج هذه القائمة أيضاً.**
const List<String> kDefaultModules = [
  'Outgoing', 'Incoming', 'Archive', 'Reports', 'Users', 'Settings', 'Backup',
];

const Map<String, String> kModuleLabels = {
  'Outgoing': 'الصادر',
  'Incoming': 'الوارد',
  'Archive': 'الأرشيف',
  'Reports': 'التقارير',
  'Users': 'المستخدمون',
  'Settings': 'الإعدادات',
  'Backup': 'النسخ الاحتياطي',
  'Employees': 'الموظفون',
  'Payroll': 'الرواتب',
  'Tasks': 'المهام',
};

class Company {
  final int companyId;
  final String name;
  final String prefix;
  final bool isActive;
  final String? defaultSignatoryName;
  final String? defaultSignatoryTitle;
  final String? logoImageKey;

  const Company({
    required this.companyId,
    required this.name,
    required this.prefix,
    required this.isActive,
    this.defaultSignatoryName,
    this.defaultSignatoryTitle,
    this.logoImageKey,
  });

  factory Company.fromJson(Map<String, dynamic> json) => Company(
        companyId: json['companyId'],
        name: json['name'] ?? '',
        prefix: json['prefix'] ?? '',
        isActive: json['isActive'] ?? true,
        defaultSignatoryName: json['defaultSignatoryName'],
        defaultSignatoryTitle: json['defaultSignatoryTitle'],
        logoImageKey: json['logoImageKey'],
      );
}

/// بيانُ ما سيُحذف مع الشركة (ADR-047).
///
/// 🔑 **«لا تحذف ما لا تراه»** — هذه الأرقام تُعرض قبل أن يكتب المالك اسم الشركة.
/// ⚠️ **والمحذوف ناعماً مذكورٌ منفصلاً**: لا يمنع الحذف (قرار المالك) **لكنه يُمحى معه**،
/// فإخفاؤه يعني موافقةً على ما لا يُرى.
class CompanyDeletePreview {
  final int companyId;
  final String name;
  final String prefix;
  final bool isActive;

  final int liveOutgoing, deletedOutgoing;
  final int liveIncoming, deletedIncoming;
  final int archive, employees, tasks, caseFiles;
  final int users, soleCompanyUsers;
  final int departments, entities, templates;
  final int willBeErased;

  /// المحذوف ناعماً في بقية الأنواع — **يُمحى فيُعلَن** (G23 — ADR-053).
  final int deletedArchive, deletedTasks, deletedCaseFiles, deletedEmployees;

  /// هل يجوز الحذف الآن؟ — **يُحسب في الخادم** والواجهة مرآةٌ له.
  final bool canDelete;
  final String blockReason;
  final String? blockMessage;

  const CompanyDeletePreview({
    required this.companyId,
    required this.name,
    required this.prefix,
    required this.isActive,
    required this.liveOutgoing,
    required this.deletedOutgoing,
    required this.liveIncoming,
    required this.deletedIncoming,
    required this.archive,
    required this.employees,
    required this.tasks,
    required this.caseFiles,
    required this.users,
    required this.soleCompanyUsers,
    required this.departments,
    required this.entities,
    required this.templates,
    required this.willBeErased,
    required this.canDelete,
    required this.blockReason,
    this.blockMessage,
    this.deletedArchive = 0,
    this.deletedTasks = 0,
    this.deletedCaseFiles = 0,
    this.deletedEmployees = 0,
  });

  factory CompanyDeletePreview.fromJson(Map<String, dynamic> j) => CompanyDeletePreview(
        companyId: j['companyId'] ?? 0,
        name: j['name'] ?? '',
        prefix: j['prefix'] ?? '',
        isActive: j['isActive'] ?? true,
        liveOutgoing: j['liveOutgoing'] ?? 0,
        deletedOutgoing: j['deletedOutgoing'] ?? 0,
        liveIncoming: j['liveIncoming'] ?? 0,
        deletedIncoming: j['deletedIncoming'] ?? 0,
        archive: j['archive'] ?? 0,
        employees: j['employees'] ?? 0,
        tasks: j['tasks'] ?? 0,
        caseFiles: j['caseFiles'] ?? 0,
        users: j['users'] ?? 0,
        soleCompanyUsers: j['soleCompanyUsers'] ?? 0,
        departments: j['departments'] ?? 0,
        entities: j['entities'] ?? 0,
        templates: j['templates'] ?? 0,
        willBeErased: j['willBeErased'] ?? 0,
        canDelete: j['canDelete'] ?? false,
        blockReason: j['blockReason'] ?? '',
        blockMessage: j['blockMessage'],
        deletedArchive: j['deletedArchive'] ?? 0,
        deletedTasks: j['deletedTasks'] ?? 0,
        deletedCaseFiles: j['deletedCaseFiles'] ?? 0,
        deletedEmployees: j['deletedEmployees'] ?? 0,
      );

  /// الأسطر التي تُعرض في البيان — **ما فيه صفرٌ لا يُذكر**.
  List<(String, int, bool)> get rows => [
        ('صادر', liveOutgoing, false),
        ('صادر محذوف', deletedOutgoing, true),
        ('وارد', liveIncoming, false),
        ('وارد محذوف', deletedIncoming, true),
        ('أرشيف', archive, false),
        ('أرشيف محذوف', deletedArchive, true),
        ('موظفون مُسنَدون', employees, false),
        ('إسنادات موظفين مفكوكة', deletedEmployees, true),
        ('مهام', tasks, false),
        ('مهام محذوفة', deletedTasks, true),
        ('معاملات', caseFiles, false),
        ('معاملات محذوفة', deletedCaseFiles, true),
        ('مستخدمون مُسنَدون', users, false),
        ('أقسام', departments, false),
        ('جهات', entities, false),
        ('قوالب', templates, false),
      ].where((r) => r.$2 > 0).toList();
}

class EntityModel {
  final int entityId;
  final int companyId;
  final String name;
  final String kind;
  final String? notes;
  EntityModel(this.entityId, this.companyId, this.name, this.kind, this.notes);
  factory EntityModel.fromJson(Map<String, dynamic> j) => EntityModel(
      j['entityId'], j['companyId'], j['name'] ?? '', j['kind'] ?? 'Both', j['notes']);
  Map<String, dynamic> toJson() => {
        'entityId': entityId,
        'companyId': companyId,
        'name': name,
        'kind': kind,
        'notes': notes,
      };
}

class TemplateModel {
  final int templateId;
  final int companyId;
  final String name;
  final int watermarkOpacity;
  final int marginTop, marginRight, marginBottom, marginLeft;
  final String pageSize;
  final String fontFamily;
  final bool isActive;
  final bool hasHeader, hasFooter, hasWatermark;

  /// موضع «صفحة X من Y» (بلاغ المالك 2026-10-05): `right` · `center` · `left` — وإزاحةٌ بالمليمتر (يميناً · للأعلى موجبة).
  final String pageNumberAlign;
  final int pageNumberOffsetX, pageNumberOffsetY;
  TemplateModel({
    required this.templateId,
    required this.companyId,
    required this.name,
    required this.watermarkOpacity,
    required this.marginTop,
    required this.marginRight,
    required this.marginBottom,
    required this.marginLeft,
    required this.pageSize,
    required this.fontFamily,
    required this.isActive,
    required this.hasHeader,
    required this.hasFooter,
    required this.hasWatermark,
    this.pageNumberAlign = 'center',
    this.pageNumberOffsetX = 0,
    this.pageNumberOffsetY = 0,
  });
  factory TemplateModel.fromJson(Map<String, dynamic> j) => TemplateModel(
        templateId: j['templateId'],
        companyId: j['companyId'],
        name: j['name'] ?? '',
        watermarkOpacity: j['watermarkOpacity'] ?? 10,
        marginTop: j['marginTop'] ?? 24,
        marginRight: j['marginRight'] ?? 40,
        marginBottom: j['marginBottom'] ?? 24,
        marginLeft: j['marginLeft'] ?? 40,
        pageSize: j['pageSize'] ?? 'A4',
        fontFamily: j['fontFamily'] ?? 'Amiri',
        isActive: j['isActive'] ?? true,
        hasHeader: j['hasHeader'] ?? false,
        hasFooter: j['hasFooter'] ?? false,
        hasWatermark: j['hasWatermark'] ?? false,
        pageNumberAlign: j['pageNumberAlign'] ?? 'center',
        pageNumberOffsetX: j['pageNumberOffsetX'] ?? 0,
        pageNumberOffsetY: j['pageNumberOffsetY'] ?? 0,
      );
  Map<String, dynamic> toJson() => {
        'templateId': templateId,
        'companyId': companyId,
        'name': name,
        'watermarkOpacity': watermarkOpacity,
        'marginTop': marginTop,
        'marginRight': marginRight,
        'marginBottom': marginBottom,
        'marginLeft': marginLeft,
        'pageSize': pageSize,
        'fontFamily': fontFamily,
        'isActive': isActive,
        'hasHeader': hasHeader,
        'hasFooter': hasFooter,
        'hasWatermark': hasWatermark,
        'pageNumberAlign': pageNumberAlign,
        'pageNumberOffsetX': pageNumberOffsetX,
        'pageNumberOffsetY': pageNumberOffsetY,
      };
}

class ExchangeRateModel {
  final int exchangeRateId;
  final String currency;
  final num rate;
  final DateTime effectiveDate;
  ExchangeRateModel(this.exchangeRateId, this.currency, this.rate, this.effectiveDate);
  factory ExchangeRateModel.fromJson(Map<String, dynamic> j) => ExchangeRateModel(
      j['exchangeRateId'], j['currency'] ?? 'USD', j['rate'] ?? 0,
      DateTime.tryParse(j['effectiveDate'] ?? '') ?? DateTime.now());
}

class UserModel {
  final int userId;
  final String fullName;
  final String username;
  final String role;
  final List<int> companyIds;
  final bool isActive;
  final bool mustChangePassword;

  /// صلاحيات المستخدم وقسمه **في كل شركة على حدة** (ADR-017).
  final List<CompanyAccess> companies;

  UserModel({
    required this.userId,
    required this.fullName,
    required this.username,
    required this.role,
    required this.companyIds,
    required this.isActive,
    required this.mustChangePassword,
    required this.companies,
  });

  /// وصول المستخدم في شركة بعينها، أو `null` إن لم يكن مُسنَداً لها.
  CompanyAccess? accessIn(int? companyId) {
    if (companyId == null) return null;
    for (final c in companies) {
      if (c.companyId == companyId) return c;
    }
    return null;
  }

  factory UserModel.fromJson(Map<String, dynamic> j) => UserModel(
        userId: j['userId'],
        fullName: j['fullName'] ?? '',
        username: j['username'] ?? '',
        role: j['role'] ?? 'Reader',
        companyIds: j['companyIds'] != null ? List<int>.from(j['companyIds']) : [],
        isActive: j['isActive'] ?? true,
        mustChangePassword: j['mustChangePassword'] ?? false,
        companies: j['companies'] != null
            ? (j['companies'] as List).map((e) => CompanyAccess.fromJson(e)).toList()
            : const [],
      );
}

/// صلاحيات المستخدم وقسمه في شركة واحدة (ADR-017).
///
/// Hint: كانت هذه القيم واحدة تسري على كل شركات المستخدم، فتعذّر أن يدير الصادر في شركة
/// والتقارير في أخرى، أو أن يكون في «المالية» هنا و«الإدارة» هناك.
class CompanyAccess {
  final int companyId;
  final List<String> modules;
  final int? departmentId;
  final bool canApprove;
  final bool canManageIncoming;

  /// **يرى كل الوارد والأرشيف في هذه الشركة — متجاوزاً حدود القسم.**
  ///
  /// ⚠️ استثناء مقصود لا توسعة عامة: تُلغي عزل الأقسام لمن تُمنح له. **قراءة خالصة**
  /// — الإحالة وتغيير الحالة تبقيان محكومتين بـ[canManageIncoming].
  final bool canViewAllIncoming;

  /// **يدير بطاقات الموظفين في هذه الشركة** (ADR-025).
  ///
  /// قسم `Employees` يفتح **الرؤية**، وهذا العلَم يفتح **الكتابة**.
  final bool canManageEmployees;

  /// **يدير كشوف الرواتب في هذه الشركة** — علَمٌ مستقلّ (ADR-025).
  ///
  /// ⚠️ مفصولٌ عن [canManageEmployees] عمداً: مَن يُدخل بيانات الموظفين ليس بالضرورة
  /// مَن يصرف رواتبهم.
  final bool canManagePayroll;

  /// **يعدّل شهراً مُسدَّداً** — علَمٌ **فوق** [canManagePayroll] لا بديلٌ عنه (ADR-026).
  ///
  /// ⚠️ التسديد قرارٌ نهائيّ يُقفل الشهر، وفتحُه ثانيةً أخطر من تحرير مسودّة.
  final bool canAmendPaidPayroll;

  /// **يدير مهام الآخرين في هذه الشركة** — إسناداً وتعديلاً وإعادةَ فتح (ADR-037).
  ///
  /// ⚠️ ليس شرطاً لرؤية الوحدة: قسم `Tasks` يفتح مهامّه ومهامّ قسمه، وهذا العلَم يفتح
  /// **الإسناد لغيره**. والموظف بلا العلَم يُنشئ مهامّاً لنفسه ويحدّثها.
  final bool canManageTasks;

  const CompanyAccess({
    required this.companyId,
    required this.modules,
    this.departmentId,
    this.canApprove = false,
    this.canManageIncoming = false,
    this.canViewAllIncoming = false,
    this.canManageEmployees = false,
    this.canManagePayroll = false,
    this.canAmendPaidPayroll = false,
    this.canManageTasks = false,
  });

  factory CompanyAccess.fromJson(Map<String, dynamic> j) => CompanyAccess(
        companyId: j['companyId'],
        modules: j['modules'] != null ? List<String>.from(j['modules']) : const [],
        departmentId: j['departmentId'],
        canApprove: j['canApprove'] ?? false,
        canManageIncoming: j['canManageIncoming'] ?? false,
        canViewAllIncoming: j['canViewAllIncoming'] ?? false,
        canManageEmployees: j['canManageEmployees'] ?? false,
        canManagePayroll: j['canManagePayroll'] ?? false,
        canAmendPaidPayroll: j['canAmendPaidPayroll'] ?? false,
        canManageTasks: j['canManageTasks'] ?? false,
      );

  Map<String, dynamic> toJson() => {
        'companyId': companyId,
        'modules': modules,
        'departmentId': departmentId,
        'canApprove': canApprove,
        'canManageIncoming': canManageIncoming,
        'canViewAllIncoming': canViewAllIncoming,
        'canManageEmployees': canManageEmployees,
        'canManagePayroll': canManagePayroll,
        'canAmendPaidPayroll': canAmendPaidPayroll,
        'canManageTasks': canManageTasks,
      };

  CompanyAccess copyWith({
    List<String>? modules,
    int? departmentId,
    bool clearDepartment = false,
    bool? canApprove,
    bool? canManageIncoming,
    bool? canViewAllIncoming,
    bool? canManageEmployees,
    bool? canManagePayroll,
    bool? canAmendPaidPayroll,
    bool? canManageTasks,
  }) =>
      CompanyAccess(
        companyId: companyId,
        modules: modules ?? this.modules,
        departmentId: clearDepartment ? null : (departmentId ?? this.departmentId),
        canApprove: canApprove ?? this.canApprove,
        canManageIncoming: canManageIncoming ?? this.canManageIncoming,
        canViewAllIncoming: canViewAllIncoming ?? this.canViewAllIncoming,
        canManageEmployees: canManageEmployees ?? this.canManageEmployees,
        canManagePayroll: canManagePayroll ?? this.canManagePayroll,
        canAmendPaidPayroll: canAmendPaidPayroll ?? this.canAmendPaidPayroll,
        canManageTasks: canManageTasks ?? this.canManageTasks,
      );
}

/// قسم داخل الشركة (وجهة إحالة الوارد ومكان عمل الموظف).
class DepartmentModel {
  final int departmentId;
  final int companyId;
  final String name;
  final bool isActive;
  DepartmentModel(this.departmentId, this.companyId, this.name, this.isActive);
  factory DepartmentModel.fromJson(Map<String, dynamic> j) => DepartmentModel(
      j['departmentId'], j['companyId'], j['name'] ?? '', j['isActive'] ?? true);
}

class DelegationModel {
  final int delegationId;
  final int fromUserId;
  final int toUserId;
  final DateTime startDate;
  final DateTime? endDate;
  final bool isActive;
  DelegationModel(this.delegationId, this.fromUserId, this.toUserId, this.startDate,
      this.endDate, this.isActive);
  factory DelegationModel.fromJson(Map<String, dynamic> j) => DelegationModel(
        j['delegationId'], j['fromUserId'], j['toUserId'],
        DateTime.tryParse(j['startDate'] ?? '') ?? DateTime.now(),
        j['endDate'] == null ? null : DateTime.tryParse(j['endDate']),
        j['isActive'] ?? true,
      );
}

class OutgoingListItem {
  final int outgoingId;
  final String? number;
  final DateTime date;
  final String subject;
  final String entityName;
  final String status;
  final num? amountInIqd;

  /// معرّف المعاملة — شارةٌ في صفّ القائمة، و`null` لمن لا معاملة له (ADR-045).
  final int? caseFileId;

  /// نوع الكتاب (كتاب رسمي · فاتورة · عرض سعر …) — ADR-057.
  final int? bookTypeId;
  final String? bookTypeName;

  /// مقتطفٌ من المتن حين تكون كلمة البحث فيه لا في الأعمدة المعروضة (ADR-067).
  final String? matchHint;

  OutgoingListItem(this.outgoingId, this.number, this.date, this.subject,
      this.entityName, this.status, this.amountInIqd, [this.caseFileId, this.bookTypeId, this.bookTypeName, this.matchHint]);
  factory OutgoingListItem.fromJson(Map<String, dynamic> j) => OutgoingListItem(
        j['outgoingId'],
        j['number'],
        DateTime.tryParse(j['date'] ?? '') ?? DateTime.now(),
        j['subject'] ?? '',
        j['entityName'] ?? '',
        j['status'] ?? 'Draft',
        j['amountInIqd'],
        j['caseFileId'],
        j['outgoingBookTypeId'],
        j['outgoingBookTypeName'],
        j['matchHint'],
      );
}

class BackupScheduleModel {
  final String frequency; // Off/Daily/Weekly
  final bool enabled;
  final int hour;
  final DateTime? lastRunAt;
  final DateTime? nextRunAt;
  BackupScheduleModel(this.frequency, this.enabled, this.hour, this.lastRunAt, this.nextRunAt);
  factory BackupScheduleModel.fromJson(Map<String, dynamic> j) => BackupScheduleModel(
        j['frequency'] ?? 'Off', j['enabled'] ?? false, j['hour'] ?? 2,
        j['lastRunAt'] != null ? DateTime.tryParse(j['lastRunAt']) : null,
        j['nextRunAt'] != null ? DateTime.tryParse(j['nextRunAt']) : null);
}

/// كلمة التأكيد المطلوبة لاستعادة نسخة احتياطية.
/// Hint: يجب أن تطابق `BackupService.RestoreConfirmation` في الباك-إند حرفياً وإلا رُفض الطلب بـ 400.
const String kRestoreConfirmation = 'استعادة';

/// الاسم العربي لنطاق النسخة (ماذا تتضمّن).
String backupScopeLabel(String scope) => switch (scope) {
      'DbOnly' => 'قاعدة البيانات فقط',
      'Full' => 'كاملة (قاعدة + ملفات)',
      _ => scope,
    };

/// الاسم العربي لتصنيف الاحتفاظ.
String backupCategoryLabel(String category) => switch (category) {
      'Manual' => 'يدوية',
      'Daily' => 'يومية',
      'Weekly' => 'أسبوعية',
      'Monthly' => 'شهرية',
      _ => category,
    };

/// نوعُ النسخة للعرض — **المرفوعة من جهازٍ آخر تُميَّز** (ADR-055): لم يأخذها هذا الخادم.
String backupKindLabel(BackupRecordModel r) =>
    r.type == 'Uploaded' ? 'مرفوعة من جهاز' : backupCategoryLabel(r.category);

/// أنواع الفلترة في قائمة النسخ — `null` = الكل.
const Map<String?, String> kBackupKindFilters = {
  null: 'الكل',
  'Manual': 'يدوية',
  'Daily': 'يومية',
  'Weekly': 'أسبوعية',
  'Monthly': 'شهرية',
  'Uploaded': 'مرفوعة',
};

/// فلترة قائمة النسخ — **دالّةٌ نقيّة** تُختبر (ADR-042: لا مزوّدَ يشتقّ من مزوّد).
///
/// [kind]: تصنيفُ الاحتفاظ، أو `'Uploaded'` للمرفوعة (وهي «يدوية» في الاحتفاظ فتُستثنى منها
/// كي لا تظهر في الاثنين). [query]: في اسم الملف والملاحظة.
List<BackupRecordModel> filterBackups(
  List<BackupRecordModel> all, {
  String? kind,
  String? scope,
  bool? succeeded,
  String query = '',
}) {
  final q = query.trim().toLowerCase();
  return all.where((r) {
    if (kind == 'Uploaded' && r.type != 'Uploaded') return false;
    if (kind != null && kind != 'Uploaded' && (r.category != kind || r.type == 'Uploaded')) return false;
    if (scope != null && r.scope != scope) return false;
    if (succeeded != null && (r.status == 'Success') != succeeded) return false;
    if (q.isNotEmpty &&
        !r.fileName.toLowerCase().contains(q) &&
        !(r.note ?? '').toLowerCase().contains(q)) {
      return false;
    }
    return true;
  }).toList();
}

/// رفعٌ بدأ — معرّفه وحجم القطعة الذي ينتظره الخادم (ADR-055).
class BackupUploadSession {
  final String uploadId;
  final int chunkSize;
  final int receivedBytes;
  final int nextIndex;
  const BackupUploadSession(this.uploadId, this.chunkSize, this.receivedBytes, this.nextIndex);
  factory BackupUploadSession.fromJson(Map<String, dynamic> j) => BackupUploadSession(
        j['uploadId'] as String,
        (j['chunkSize'] as num?)?.toInt() ?? 32 * 1024 * 1024,
        (j['receivedBytes'] as num?)?.toInt() ?? 0,
        (j['nextIndex'] as num?)?.toInt() ?? 0,
      );
}

class BackupRecordModel {
  final int id;
  final DateTime createdAt;
  final String fileName;
  final int sizeBytes;
  final String type;
  /// نطاق النسخة: DbOnly / Full (Hint: اليومية المجدولة قاعدة فقط — أخفّ للرفع السحابي).
  final String scope;
  /// تصنيف الاحتفاظ: Manual / Daily / Weekly / Monthly.
  final String category;
  final String status;
  final String? note;

  /// ملفّ النسخة على القرص (ADR-062) — `false` ⟵ «الملف مفقود»: لا تنزيل ولا استعادة، والحذف مسموح.
  /// ⚠️ الخادم الأقدم لا يرسله ⟵ `true` (لا نُعلن فقداً لم يُقَس).
  final bool fileExists;
  BackupRecordModel(this.id, this.createdAt, this.fileName, this.sizeBytes, this.type,
      this.scope, this.category, this.status, this.note, {this.fileExists = true, this.encrypted = false});

  /// مقفلةٌ بكلمة مرور النسخ (ADR-072) — استعادتُها تطلبها.
  final bool encrypted;
  factory BackupRecordModel.fromJson(Map<String, dynamic> j) => BackupRecordModel(
        j['backupRecordId'], parseInstant(j['createdAt']),
        j['fileName'] ?? '', j['sizeBytes'] ?? 0, j['type'] ?? 'Manual',
        j['scope'] ?? 'Full', j['category'] ?? 'Manual',
        j['status'] ?? 'Success', j['note'],
        fileExists: j['fileExists'] ?? true,
        encrypted: j['encrypted'] == true);

  /// تُنزَّل وتُستعاد؟ — ناجحةٌ **وملفّها موجود**.
  bool get isUsable => status == 'Success' && fileExists;
}

/// تشفير النسخ (ADR-072).
class BackupEncryptionInfo {
  final bool active;
  final DateTime? keyCreatedAt;

  /// إعدادٌ تالف على السيرفر — النسخ تفشل حتى يُعاد.
  final String? problem;
  BackupEncryptionInfo.fromJson(Map<String, dynamic> j)
      : active = j['active'] == true,
        keyCreatedAt = j['keyCreatedAt'] == null ? null : parseInstant(j['keyCreatedAt']),
        problem = j['problem'];
}

/// قرصٌ موصولٌ بالسيرفر يصلح لنسخة الفلاش.
class BackupDriveInfo {
  final String root, label;
  final bool removable;
  final int freeBytes, totalBytes, backups;
  final DateTime? lastBackupAt;
  final bool? lastIsFull;
  BackupDriveInfo.fromJson(Map<String, dynamic> j)
      : root = j['root'], label = j['label'] ?? '', removable = j['removable'] == true,
        freeBytes = j['freeBytes'] ?? 0, totalBytes = j['totalBytes'] ?? 0, backups = j['backups'] ?? 0,
        lastBackupAt = j['lastBackupAtUtc'] == null ? null : parseInstant(j['lastBackupAtUtc']),
        lastIsFull = j['lastIsFull'];
}

String backupSize(int b) => b >= 1 << 30
    ? '${(b / (1 << 30)).toStringAsFixed(1)} GB'
    : b >= 1 << 20
        ? '${(b / (1 << 20)).toStringAsFixed(1)} MB'
        : '${(b / 1024).toStringAsFixed(0)} KB';

/// ملفُّ نسخةٍ على القرص **لا يعرفه النظام** (ADR-059) — بعد استعادة نسخةٍ قديمة تختفي سجلّات ما أُخذ بعدها، فقد يكون
/// نسخةً حقيقية. [problem] غير فارغ ⟵ أرشيفٌ لا يُستعاد (تالف أو بلا قاعدة).
class UnrecordedBackupModel {
  final String fileName;
  final int sizeBytes;
  final DateTime modifiedAt;
  final DateTime? createdAt;
  final bool hasFiles;
  final String? appVersion;
  final String? problem;
  UnrecordedBackupModel(this.fileName, this.sizeBytes, this.modifiedAt, this.createdAt, this.hasFiles, this.appVersion, this.problem);
  factory UnrecordedBackupModel.fromJson(Map<String, dynamic> j) => UnrecordedBackupModel(
        j['fileName'] ?? '',
        j['sizeBytes'] ?? 0,
        parseInstant(j['modifiedAtUtc']),
        j['createdAtUtc'] == null ? null : parseInstant(j['createdAtUtc']),
        j['hasFiles'] ?? false,
        j['appVersion'],
        j['problem'],
      );

  /// لحظة النسخة كما كتبتها في نفسها — وإلا آخر تعديلٍ للملف.
  DateTime get when => createdAt ?? modifiedAt;
}

class FinancialRow {
  final String source;
  final String number;
  final DateTime date;
  final String entityName;
  final num? amount;
  final String? currency;
  final num? amountInIqd;
  FinancialRow(this.source, this.number, this.date, this.entityName, this.amount, this.currency, this.amountInIqd);
  factory FinancialRow.fromJson(Map<String, dynamic> j) => FinancialRow(
        j['source'] ?? '', j['number'] ?? '',
        DateTime.tryParse(j['date'] ?? '') ?? DateTime.now(),
        j['entityName'] ?? '', j['amount'], j['currency'], j['amountInIqd']);
}

class FinancialReport {
  final List<FinancialRow> rows;
  final num totalIqd;
  final int count;
  FinancialReport(this.rows, this.totalIqd, this.count);
  factory FinancialReport.fromJson(Map<String, dynamic> j) => FinancialReport(
        ((j['rows'] ?? []) as List).map((e) => FinancialRow.fromJson(e)).toList(),
        j['totalIqd'] ?? 0, j['count'] ?? 0);
}

// ══════════════════ تقرير النشاط (ADR-031) ══════════════════

/// سطر نشاط من سجلّ التدقيق.
///
/// ⚠️ **المفتاح الخام والعربية معاً**: `action` للفلترة و`actionLabel` للعرض. وفعلٌ لم
/// تُضَف ترجمته يصل خاماً من الخادم **ولا يُخفى** — سجلٌّ أمنيّ لا يُنقَص منه (ADR-031).
class ActivityRow {
  final DateTime timestamp;
  final int? userId;
  final String userName;
  final String action;
  final String actionLabel;
  final String entityType;
  final String entityLabel;
  final String? entityId;
  final String? details;
  ActivityRow(this.timestamp, this.userId, this.userName, this.action, this.actionLabel,
      this.entityType, this.entityLabel, this.entityId, this.details);
  factory ActivityRow.fromJson(Map<String, dynamic> j) => ActivityRow(
        parseInstant(j['timestamp']),
        j['userId'], j['userName'] ?? '—',
        j['action'] ?? '', j['actionLabel'] ?? '',
        j['entityType'] ?? '', j['entityLabel'] ?? '',
        j['entityId'], j['details']);
}

class CountRow {
  final String label;
  final int count;
  CountRow(this.label, this.count);
  factory CountRow.fromJson(Map<String, dynamic> j) => CountRow(j['label'] ?? '—', j['count'] ?? 0);
}

class ActivityReport {
  final List<ActivityRow> rows;

  /// العدد الكلّي **قبل القصّ** — «رأيتَ 500 من 12,340» معلومة، و«رأيتَ 500» تضليل.
  final int totalCount;
  final List<CountRow> byAction;
  final List<CountRow> byUser;
  ActivityReport(this.rows, this.totalCount, this.byAction, this.byUser);
  factory ActivityReport.fromJson(Map<String, dynamic> j) => ActivityReport(
        ((j['rows'] ?? []) as List).map((e) => ActivityRow.fromJson(e)).toList(),
        j['totalCount'] ?? 0,
        ((j['byAction'] ?? []) as List).map((e) => CountRow.fromJson(e)).toList(),
        ((j['byUser'] ?? []) as List).map((e) => CountRow.fromJson(e)).toList());
}

/// عنصر فلترة: مفتاحُه الخام يُرسَل، وعربيّته تُعرض.
class LabeledValue {
  final String value;
  final String label;
  LabeledValue(this.value, this.label);
  factory LabeledValue.fromJson(Map<String, dynamic> j) =>
      LabeledValue(j['value'] ?? '', j['label'] ?? '');
}

class AuditVocabulary {
  final List<LabeledValue> actions;
  final List<LabeledValue> entities;
  AuditVocabulary(this.actions, this.entities);
  factory AuditVocabulary.fromJson(Map<String, dynamic> j) => AuditVocabulary(
        ((j['actions'] ?? []) as List).map((e) => LabeledValue.fromJson(e)).toList(),
        ((j['entities'] ?? []) as List).map((e) => LabeledValue.fromJson(e)).toList());
}

// ══════════════════ التقارير التفصيلية ══════════════════

class OutgoingDetailRow {
  final int outgoingId;
  final String number;
  final DateTime date;
  final String subject;
  final String entityName;

  /// ⚠️ نصٌّ لا رقم — الخادم يسلسل الـenums بأسمائها (`"Draft"`/`"Final"`).
  final String status;
  final String statusLabel;
  final String createdBy;
  final String? approvedBy;
  final num? amount;
  final String? currency;
  final num? amountInIqd;
  OutgoingDetailRow(this.outgoingId, this.number, this.date, this.subject, this.entityName,
      this.status, this.statusLabel, this.createdBy, this.approvedBy,
      this.amount, this.currency, this.amountInIqd);
  factory OutgoingDetailRow.fromJson(Map<String, dynamic> j) => OutgoingDetailRow(
        j['outgoingId'] ?? 0, j['number'] ?? '',
        DateTime.tryParse(j['date'] ?? '') ?? DateTime.now(),
        j['subject'] ?? '', j['entityName'] ?? '',
        '${j['status'] ?? ''}', j['statusLabel'] ?? '',
        j['createdBy'] ?? '—', j['approvedBy'],
        j['amount'], j['currency'], j['amountInIqd']);
}

/// ⚠️ `approvedTotalIqd` **للمعتمد وحده**، و`drafts` رقمٌ بجانبه لا داخله (درس ADR-029).
class OutgoingDetailReport {
  final List<OutgoingDetailRow> rows;
  final int count;
  final int drafts;
  final int approved;
  final num approvedTotalIqd;
  OutgoingDetailReport(this.rows, this.count, this.drafts, this.approved, this.approvedTotalIqd);
  factory OutgoingDetailReport.fromJson(Map<String, dynamic> j) => OutgoingDetailReport(
        ((j['rows'] ?? []) as List).map((e) => OutgoingDetailRow.fromJson(e)).toList(),
        j['count'] ?? 0, j['drafts'] ?? 0, j['approved'] ?? 0, j['approvedTotalIqd'] ?? 0);
}

class ArchiveDetailRow {
  final bool isIncoming;
  final String sourceLabel;
  final String number;
  final DateTime date;
  final String title;
  final String? entityName;
  final String? documentType;
  final String departments;
  final num? amountInIqd;
  ArchiveDetailRow(this.isIncoming, this.sourceLabel, this.number, this.date, this.title,
      this.entityName, this.documentType, this.departments, this.amountInIqd);
  factory ArchiveDetailRow.fromJson(Map<String, dynamic> j) => ArchiveDetailRow(
        j['isIncoming'] == true, j['sourceLabel'] ?? '', j['number'] ?? '',
        DateTime.tryParse(j['date'] ?? '') ?? DateTime.now(),
        j['title'] ?? '', j['entityName'], j['documentType'],
        j['departments'] ?? '—', j['amountInIqd']);
}

/// ⚠️ `totalIqd` مجموع **الأضابير وحدها** — الوارد المؤرشف بلا مبلغ (قرار 2026-07-25).
class ArchiveDetailReport {
  final List<ArchiveDetailRow> rows;
  final int count;
  final int incomingCount;
  final int paperCount;
  final num totalIqd;
  ArchiveDetailReport(this.rows, this.count, this.incomingCount, this.paperCount, this.totalIqd);
  factory ArchiveDetailReport.fromJson(Map<String, dynamic> j) => ArchiveDetailReport(
        ((j['rows'] ?? []) as List).map((e) => ArchiveDetailRow.fromJson(e)).toList(),
        j['count'] ?? 0, j['incomingCount'] ?? 0, j['paperCount'] ?? 0, j['totalIqd'] ?? 0);
}

class ArchiveListItem {
  final int archiveId;
  final String archiveNumber;
  final String title;
  final String? bookNumber;
  final DateTime? bookDate;
  final num? amountInIqd;
  final DateTime createdAt;
  ArchiveListItem(this.archiveId, this.archiveNumber, this.title, this.bookNumber,
      this.bookDate, this.amountInIqd, this.createdAt);
  factory ArchiveListItem.fromJson(Map<String, dynamic> j) => ArchiveListItem(
        j['archiveId'], j['archiveNumber'] ?? '', j['title'] ?? '', j['bookNumber'],
        j['bookDate'] == null ? null : DateTime.tryParse(j['bookDate']),
        j['amountInIqd'],
        parseInstant(j['createdAt']),
      );
}

class ArchiveDetail {
  final int archiveId;
  final String archiveNumber;
  final String title;
  final String? bookNumber;
  final DateTime? bookDate;
  final int? fromEntityId, toEntityId, documentTypeId;
  final num? amount;
  final String? currency;
  final num? exchangeRate;
  final num? amountInIqd;
  final String? keywords, notes, bodyHtml;
  /// اسم نوع المستند كما يحلّه الخادم — بدونه كانت الشاشة تعرض «مستند ذو نوع #3».
  final String? documentTypeName;
  /// القسم الذي تخصّه الأضبارة — اختياري (يحدّد من يراها ويُفلتَر به في الأرشيف).
  final int? departmentId;
  ArchiveDetail({
    required this.archiveId, required this.archiveNumber, required this.title,
    required this.bookNumber, required this.bookDate,
    required this.fromEntityId, required this.toEntityId, required this.documentTypeId,
    required this.amount, required this.currency, required this.exchangeRate, required this.amountInIqd,
    required this.keywords, required this.notes, required this.bodyHtml,
    this.documentTypeName,
    this.departmentId,
  });
  factory ArchiveDetail.fromJson(Map<String, dynamic> j) => ArchiveDetail(
        archiveId: j['archiveId'], archiveNumber: j['archiveNumber'] ?? '', title: j['title'] ?? '',
        bookNumber: j['bookNumber'],
        bookDate: j['bookDate'] == null ? null : DateTime.tryParse(j['bookDate']),
        fromEntityId: j['fromEntityId'], toEntityId: j['toEntityId'], documentTypeId: j['documentTypeId'],
        amount: j['amount'], currency: j['currency'], exchangeRate: j['exchangeRate'], amountInIqd: j['amountInIqd'],
        keywords: j['keywords'], notes: j['notes'], bodyHtml: j['bodyHtml'],
        documentTypeName: j['documentTypeName'],
        departmentId: j['departmentId'],
      );
}

/// صفٌّ في **عدسة الأرشيف** — عرض موحّد يجمع الوارد المؤرشف والأضابير الورقية.
///
/// ⚠️ الكتاب المؤرشف **لا يُنقل ولا يُنسخ**؛ يبقى كتاباً وارداً برقمه ومرفقاته وسجل
/// حركته، والأرشيف عدسةُ قراءة فوقه. لذلك [source] يحدّد أي شاشة تُفتح عند النقر.
class ArchiveLensItem {
  /// 'Incoming' = كتاب وارد مؤرشف · 'Paper' = أضبارة ورقية قديمة.
  final String source;
  final int id;
  final String number;
  final String title;
  final DateTime archivedAt;
  final int year, month;
  final String? entityName, documentTypeName, note;

  /// مقتطفٌ من حقلٍ غير معروض حول كلمة البحث (ADR-067).
  final String? matchHint;

  /// قد تكون **فارغة**: الإحالة متاحة في «جديد/قيد المراجعة» فقط، فكتابٌ مرّ
  /// (جديد ← مغلق ← مؤرشف) لا قسم له — وهذا واقع أغلب المؤرشف لا حالة نادرة.
  final List<String> departmentNames;

  ArchiveLensItem({
    required this.source, required this.id, required this.number, required this.title,
    required this.archivedAt, required this.year, required this.month,
    required this.departmentNames,
    this.entityName, this.documentTypeName, this.note, this.matchHint,
  });

  bool get isIncoming => source == 'Incoming';

  factory ArchiveLensItem.fromJson(Map<String, dynamic> j) => ArchiveLensItem(
        source: j['source']?.toString() ?? 'Paper',
        id: j['id'],
        number: j['number'] ?? '—',
        title: j['title'] ?? '',
        archivedAt: DateTime.tryParse(j['archivedAt'] ?? '') ?? DateTime.now(),
        year: j['year'] ?? 0,
        month: j['month'] ?? 0,
        entityName: j['entityName'],
        documentTypeName: j['documentTypeName'],
        departmentNames:
            j['departmentNames'] != null ? List<String>.from(j['departmentNames']) : const [],
        note: j['note'],
        matchHint: j['matchHint'],
      );
}

/// نتيجة استيراد ملف واحد ضمن دفعة أرشيف.
class BulkImportRow {
  final String fileName;
  final bool ok;
  final int? archiveId;
  final String? number, title, error;

  /// اسم الملف كان بلا معنى (`IMG_0234`) — يحتاج عنواناً يدوياً لاحقاً.
  final bool needsTitle;

  BulkImportRow({
    required this.fileName, required this.ok, required this.needsTitle,
    this.archiveId, this.number, this.title, this.error,
  });

  factory BulkImportRow.fromJson(Map<String, dynamic> j) => BulkImportRow(
        fileName: j['fileName'] ?? '',
        ok: j['ok'] ?? false,
        needsTitle: j['needsTitle'] ?? false,
        archiveId: j['archiveId'],
        number: j['number'],
        title: j['title'],
        error: j['error'],
      );
}

/// حصيلة استيراد دفعة — **الفشل جزئي**: ملف تالف لا يُبطل الدفعة كلها.
class BulkImportResult {
  final int total, created, failed, needTitleCount;
  final List<BulkImportRow> rows;

  BulkImportResult({
    required this.total, required this.created, required this.failed,
    required this.needTitleCount, required this.rows,
  });

  factory BulkImportResult.fromJson(Map<String, dynamic> j) => BulkImportResult(
        total: j['total'] ?? 0,
        created: j['created'] ?? 0,
        failed: j['failed'] ?? 0,
        needTitleCount: j['needTitleCount'] ?? 0,
        rows: (j['rows'] as List? ?? []).map((e) => BulkImportRow.fromJson(e)).toList(),
      );
}

/// تغطية النسخ الاحتياطي — عمر آخر نسخة **كاملة** ومدى إلحاح أخذ واحدة.
class BackupCoverage {
  final DateTime? lastFullBackupAt;
  final int? daysSince;
  final int maxAgeDays;

  /// `Ok` · `Soon` · `Urgent` · `Overdue` — وتصاعدها يُحدّد لون التنبيه.
  /// (ADR-062) **الأشدّ** بين عمر النسخة الكاملة ([fullUrgency]) وتنبيهات الصحّة.
  final String urgency;
  final String message;

  /// درجة عمر النسخة الكاملة وحده — الخادم الأقدم لا يرسله ⟵ [urgency].
  final String fullUrgency;

  /// نصوص التنبيهات بالشدّة (الجدولة متوقّفة · لا نسخة منذ أيام · ملفاتٌ مفقودة · عمر الكاملة).
  final List<String> warnings;
  final bool scheduleEnabled;
  final int missingFiles;

  BackupCoverage({
    required this.urgency, required this.message, required this.maxAgeDays,
    this.lastFullBackupAt, this.daysSince, String? fullUrgency,
    this.warnings = const [], this.scheduleEnabled = true, this.missingFiles = 0,
  }) : fullUrgency = fullUrgency ?? urgency;

  bool get isOk => urgency == 'Ok';
  bool get isOverdue => urgency == 'Overdue';

  /// شارة القائمة: **عدد أيام الكاملة حين تكون هي السبب** — وإلا «!» (فلا يُقرأ «3» تأخّراً
  /// والسبب جدولةٌ متوقّفة).
  String get badge => (fullUrgency != 'Ok' && daysSince != null) ? '$daysSince' : '!';

  /// كل التنبيهات سطراً سطراً — أو الرسالة وحدها من خادمٍ أقدم.
  String get details => warnings.isEmpty ? message : warnings.join('\n');

  factory BackupCoverage.fromJson(Map<String, dynamic> j) => BackupCoverage(
        urgency: j['urgency'] ?? 'Overdue',
        message: j['message'] ?? '',
        maxAgeDays: j['maxAgeDays'] ?? 30,
        lastFullBackupAt: j['lastFullBackupAt'] == null ? null : DateTime.tryParse(j['lastFullBackupAt']),
        daysSince: j['daysSinceFullBackup'],
        fullUrgency: j['fullUrgency'],
        warnings: [for (final w in (j['warnings'] as List? ?? const [])) '$w'],
        scheduleEnabled: j['scheduleEnabled'] ?? true,
        missingFiles: j['missingFiles'] ?? 0,
      );
}

/// حصيلة تشغيل المرآة.
class MirrorResult {
  final String targetPath;
  final int copied, skipped;
  final num copiedBytes, totalBytes;
  final bool databaseOk;
  final String? note;

  MirrorResult({
    required this.targetPath, required this.copied, required this.skipped,
    required this.copiedBytes, required this.totalBytes, required this.databaseOk, this.note,
  });

  factory MirrorResult.fromJson(Map<String, dynamic> j) => MirrorResult(
        targetPath: j['targetPath'] ?? '',
        copied: j['copied'] ?? 0,
        skipped: j['skipped'] ?? 0,
        copiedBytes: j['copiedBytes'] ?? 0,
        totalBytes: j['totalBytes'] ?? 0,
        databaseOk: j['databaseOk'] ?? false,
        note: j['note'],
      );
}

class AttachmentModel {
  final int attachmentId;
  final String fileName;
  final String fileType;
  final int fileSize;
  final DateTime uploadedAt;
  AttachmentModel(this.attachmentId, this.fileName, this.fileType, this.fileSize, this.uploadedAt);
  factory AttachmentModel.fromJson(Map<String, dynamic> j) => AttachmentModel(
        j['attachmentId'], j['fileName'] ?? '', j['fileType'] ?? '', j['fileSize'] ?? 0,
        parseInstant(j['uploadedAt']));
}

class DocumentTypeModel {
  final int documentTypeId;
  final int companyId;
  final String name;
  DocumentTypeModel(this.documentTypeId, this.companyId, this.name);
  factory DocumentTypeModel.fromJson(Map<String, dynamic> j) =>
      DocumentTypeModel(j['documentTypeId'], j['companyId'], j['name'] ?? '');
}

/// نوع الكتاب الصادر (ADR-057) — قائمةٌ لكل شركة، منفصلةٌ عن «أنواع المستندات» (للوارد).
class OutgoingBookTypeModel {
  final int outgoingBookTypeId;
  final int companyId;
  final String name;
  OutgoingBookTypeModel(this.outgoingBookTypeId, this.companyId, this.name);
  factory OutgoingBookTypeModel.fromJson(Map<String, dynamic> j) =>
      OutgoingBookTypeModel(j['outgoingBookTypeId'], j['companyId'], j['name'] ?? '');
}

/// في أيّ صفحاتٍ يُطبع التوقيع والختم (ADR-057) — **الموضع والحجم ثابتان**، والخيار يحدّد الصفحات وحدها.
enum SignaturePlacement {
  /// في الصفحة الأخيرة وحدها — الافتراضي (قرار المالك).
  lastPage('LastPage', 'في الصفحة الأخيرة وحدها'),
  stampEveryPage('StampEveryPage', 'الختم في كل صفحة والتوقيع في الأخيرة'),
  everyPage('EveryPage', 'الاثنان في كل صفحة');

  const SignaturePlacement(this.wire, this.label);
  final String wire;
  final String label;

  /// قيمةٌ مجهولة (خادمٌ أحدث) ⟵ الافتراض، لا انهيار.
  static SignaturePlacement parse(String? v) =>
      values.firstWhere((x) => x.wire == v, orElse: () => lastPage);
}

class VersionModel {
  final int versionNo;
  final DateTime changedAt;
  final int changedByUserId;
  final String? changeNote;
  VersionModel(this.versionNo, this.changedAt, this.changedByUserId, this.changeNote);
  factory VersionModel.fromJson(Map<String, dynamic> j) => VersionModel(
        j['versionNo'], parseInstant(j['changedAt']),
        j['changedByUserId'] ?? 0, j['changeNote']);
}

class OutgoingDetail {
  final int outgoingId;
  final int companyId;
  final String? number;
  final DateTime date;
  final int entityId;
  final String entityName;
  final int templateId;
  final String? headerPhrase;
  final String? signatoryName;
  final String? signatoryTitle;
  final String subject;
  final String bodyHtml;
  final String status;
  final num? amount;
  final String? currency;
  final num? exchangeRate;
  final num? amountInIqd;
  final String? qrContent;
  final bool hasPdf;
  final String rowVersion;
  final bool canApprove;
  final String? bodyJson;
  /// الكتب الواردة التي يردّ عليها هذا الصادر — **قائمة** منذ ADR-045.
  final List<ReplyLink> repliesTo;
  /// واردٌ يجيبه هذا الصادر **ولا يراه الطالب** — بالعدد وحده (G20 — ADR-053).
  final int hiddenRepliesCount;

  // ── ADR-057: نوع الكتاب وخيارات الطباعة (وغيابُها — خادمٌ أقدم — هو الافتراض) ──
  final int? bookTypeId;
  final String? bookTypeName;
  final bool printEntity;
  final bool printSubject;
  final bool pageNumbers;
  final SignaturePlacement signaturePlacement;
  OutgoingDetail({
    required this.outgoingId,
    required this.companyId,
    required this.number,
    required this.date,
    required this.entityId,
    required this.entityName,
    required this.templateId,
    required this.headerPhrase,
    required this.signatoryName,
    required this.signatoryTitle,
    required this.subject,
    required this.bodyHtml,
    required this.status,
    required this.amount,
    required this.currency,
    required this.exchangeRate,
    required this.amountInIqd,
    required this.qrContent,
    required this.hasPdf,
    required this.rowVersion,
    this.canApprove = false,
    this.bodyJson,
    this.repliesTo = const [],
    this.hiddenRepliesCount = 0,
    this.bookTypeId,
    this.bookTypeName,
    this.printEntity = true,
    this.printSubject = true,
    this.pageNumbers = true,
    this.signaturePlacement = SignaturePlacement.lastPage,
  });
  bool get isFinal => status == 'Final';
  factory OutgoingDetail.fromJson(Map<String, dynamic> j) => OutgoingDetail(
        outgoingId: j['outgoingId'],
        companyId: j['companyId'],
        number: j['number'],
        date: DateTime.tryParse(j['date'] ?? '') ?? DateTime.now(),
        entityId: j['entityId'],
        entityName: j['entityName'] ?? '',
        templateId: j['templateId'],
        headerPhrase: j['headerPhrase'],
        signatoryName: j['signatoryName'],
        signatoryTitle: j['signatoryTitle'],
        subject: j['subject'] ?? '',
        bodyHtml: j['bodyHtml'] ?? '',
        status: j['status'] ?? 'Draft',
        amount: j['amount'],
        currency: j['currency'],
        exchangeRate: j['exchangeRate'],
        amountInIqd: j['amountInIqd'],
        qrContent: j['qrContent'],
        hasPdf: j['hasPdf'] ?? false,
        rowVersion: j['rowVersion'] ?? '',
        canApprove: j['canApprove'] ?? false,
        bodyJson: j['bodyJson'],
        repliesTo: ReplyLink.listFrom(j['repliesTo']),
        hiddenRepliesCount: j['hiddenRepliesCount'] ?? 0,
        bookTypeId: j['outgoingBookTypeId'],
        bookTypeName: j['outgoingBookTypeName'],
        printEntity: j['printEntity'] ?? true,
        printSubject: j['printSubject'] ?? true,
        pageNumbers: j['pageNumbers'] ?? true,
        signaturePlacement: SignaturePlacement.parse(j['signaturePlacement']),
      );
}

/// رابطُ ردّ — الكتابُ في الطرف الآخر مع لحظة ربطه (ADR-045).
///
/// عقدٌ واحد للجهتين: في [OutgoingDetail] يحمل الواردَ المردود عليه، وفي [IncomingDetail]
/// يحمل الصادرَ الذي ردّ. **وشكلٌ واحد يمنع تباعد الطرفين** عند أول تعديل.
class ReplyLink {
  final int bookId;
  final String? number;

  /// 📅 **يومٌ تقويميّ لا لحظة** — تاريخ الكتاب يُقرأ بـ`DateTime.parse` لا `parseInstant`،
  /// وتحويلُه بالمنطقة الزمنية يُنقصه يوماً (ADR-032).
  final DateTime date;
  final String subject;

  /// ⏱️ **لحظةٌ لا يوم** — تمرّ بـ`parseInstant` (الخادم يرسلها بلا `Z`).
  final DateTime linkedAt;

  ReplyLink({
    required this.bookId,
    required this.number,
    required this.date,
    required this.subject,
    required this.linkedAt,
  });

  factory ReplyLink.fromJson(Map<String, dynamic> j) => ReplyLink(
        bookId: j['bookId'] ?? 0,
        number: j['number'],
        date: DateTime.parse(j['date']),
        subject: j['subject'] ?? '',
        linkedAt: parseInstant(j['linkedAt']),
      );

  /// ⚠️ **الغياب قائمةٌ فارغة لا استثناء**: عقدٌ أقدم أو ردٌّ بلا روابط يجب ألّا يُسقط الشاشة.
  static List<ReplyLink> listFrom(dynamic raw) => raw is List
      ? raw.map((e) => ReplyLink.fromJson(Map<String, dynamic>.from(e))).toList()
      : const [];
}

// ──────────────────── ثوابت الوارد (مرآة لـ enums الباك-إند) ────────────────────

/// طرق استلام الكتاب الوارد.
/// Hint: المفاتيح تطابق حرفياً enum `ReceiveMethod` في الباك-إند — أي اختلاف يجعل الحفظ يفشل بـ 400.
const Map<String, String> kReceiveMethods = {
  'Manual': 'تسليم باليد',
  'Mail': 'بريد عادي',
  'Email': 'بريد إلكتروني',
};

/// طريقة الاستلام الافتراضية عند تسجيل كتاب جديد.
const String kDefaultReceiveMethod = 'Manual';

/// حالات الكتاب الوارد.
/// Hint: المفاتيح تطابق حرفياً enum `IncomingStatus` في الباك-إند.
const Map<String, String> kIncomingStatuses = {
  'New': 'جديد',
  'InReview': 'قيد المراجعة',
  'Replied': 'تم الرد',
  'Closed': 'مغلق',
  'Archived': 'مؤرشف',
};

/// الانتقالات المسموحة بين الحالات.
/// Hint: نسخة مطابقة لمصفوفة `AllowedTransitions` في `IncomingService` بالباك-إند —
/// تُستخدم لعرض الخيارات المتاحة فقط بدل ترك المستخدم يصطدم برسالة رفض من الخادم.
/// مرآة لمصفوفة الانتقالات في الباك-إند (`IncomingWorkflow.Transitions`).
///
/// ⚠️ **الباك-إند هو مصدر الحقيقة** — هذه نسخة للعرض فقط تُحدَّد أي أزرار تظهر.
/// أي تعديل هنا بلا تعديل هناك يُنتج زرّاً يفشل عند الضغط، والعكس يُخفي إجراءً مسموحاً.
const Map<String, List<String>> kIncomingTransitions = {
  'New': ['InReview', 'Closed'],
  'InReview': ['Replied', 'Closed'],
  'Replied': ['Closed'],
  'Closed': ['Archived'],
  // فكّ الأرشفة — للمدير فأعلى بسبب إلزامي (قرار المالك 2026-07-28، يُعدّل ADR-013).
  'Archived': ['Closed'],
};

/// الاسم العربي للحالة (Hint: يعيد المفتاح نفسه إن كانت الحالة غير معروفة بدل إظهار فراغ).
String incomingStatusLabel(String status) => kIncomingStatuses[status] ?? status;

/// الاسم العربي لطريقة الاستلام.
String receiveMethodLabel(String method) => kReceiveMethods[method] ?? method;

class IncomingListItem {
  final int incomingId;
  final String? incomingNumber;
  final String? externalNumber;
  final DateTime receivedDate;
  final String subject;
  final String entityName;
  final String status;

  /// أسماء الأقسام المُحال إليها الكتاب — قد تكون أكثر من واحد (ADR-018).
  final List<String> departmentNames;
  final num? amountInIqd;

  /// معرّف المعاملة — شارةٌ في صفّ القائمة، و`null` لمن لا معاملة له (ADR-045).
  /// ⚠️ **المعرّف لا العنوان**: العنوان قد يحمل موضوع كتابٍ محجوبٍ عن الناظر.
  final int? caseFileId;

  /// مقتطفٌ من الملاحظات أو الكلمات المفتاحية حول كلمة البحث (ADR-067).
  final String? matchHint;

  IncomingListItem({
    required this.incomingId,
    required this.incomingNumber,
    required this.externalNumber,
    required this.receivedDate,
    required this.subject,
    required this.entityName,
    required this.status,
    required this.departmentNames,
    required this.amountInIqd,
    this.caseFileId,
    this.matchHint,
  });

  factory IncomingListItem.fromJson(Map<String, dynamic> j) => IncomingListItem(
        incomingId: j['incomingId'],
        incomingNumber: j['incomingNumber'],
        externalNumber: j['externalNumber'],
        receivedDate: DateTime.tryParse(j['receivedDate'] ?? '') ?? DateTime.now(),
        subject: j['subject'] ?? '',
        entityName: j['entityName'] ?? '',
        status: j['status'] ?? 'New',
        departmentNames:
            j['departmentNames'] != null ? List<String>.from(j['departmentNames']) : const [],
        amountInIqd: j['amountInIqd'],
        caseFileId: j['caseFileId'],
        matchHint: j['matchHint'],
      );
}

/// إسناد كتاب وارد إلى قسم — بملاحظته الخاصة ومَن أحاله ومتى (ADR-018).
class IncomingAssignment {
  final int departmentId;
  final String name;
  final String? note;
  final String assignedByUserName;
  final DateTime assignedAt;

  const IncomingAssignment({
    required this.departmentId,
    required this.name,
    this.note,
    required this.assignedByUserName,
    required this.assignedAt,
  });

  factory IncomingAssignment.fromJson(Map<String, dynamic> j) => IncomingAssignment(
        departmentId: j['departmentId'],
        name: j['name'] ?? '—',
        note: j['note'],
        assignedByUserName: j['assignedByUserName'] ?? '—',
        assignedAt: parseInstant(j['assignedAt']),
      );
}

class IncomingDetail {
  final int incomingId;
  final int companyId;
  final String? incomingNumber;
  final int? year;
  final int? serialNo;
  final String? externalNumber;
  final DateTime? externalDate;
  final DateTime receivedDate;
  final String? receivedTime;
  final int entityId;
  final String entityName;
  final String subject;
  final int? documentTypeId;
  final String? documentTypeName;
  final String receiveMethod;
  final int receivedByUserId;
  final String receivedByUserName;
  final String status;

  /// الأقسام المُحال إليها مع ملاحظة كل قسم ومَن أحاله (ADR-018).
  final List<IncomingAssignment> departments;
  final String? lastAction;
  final String? keywords;
  final String? notes;
  final num? amount;
  final String? currency;
  final num? exchangeRate;
  final num? amountInIqd;
  /// الكتب الصادرة التي ردّت على هذا الوارد — **قائمة** منذ ADR-045.
  final List<ReplyLink> replies;
  /// ردودٌ صادرة **محجوبةٌ بالعدد** عمّن لا يملك قسم الصادر (G20 — ADR-053).
  final int hiddenRepliesCount;
  final DateTime createdAt;

  IncomingDetail({
    required this.incomingId, required this.companyId, this.incomingNumber, this.year, this.serialNo,
    this.externalNumber, this.externalDate, required this.receivedDate, this.receivedTime,
    required this.entityId, required this.entityName, required this.subject, this.documentTypeId, this.documentTypeName,
    required this.receiveMethod, required this.receivedByUserId, required this.receivedByUserName,
    required this.status, this.departments = const [], this.lastAction, this.keywords, this.notes,
    this.amount, this.currency, this.exchangeRate, this.amountInIqd,
    this.replies = const [], required this.createdAt, this.hiddenRepliesCount = 0,
  });

  /// هل رُدَّ عليه بكتابٍ صادر — **المحجوب يُحسب**: ردٌّ لا يراه الطالب ما زال ردّاً.
  bool get hasReplies => replies.isNotEmpty || hiddenRepliesCount > 0;

  factory IncomingDetail.fromJson(Map<String, dynamic> j) => IncomingDetail(
        incomingId: j['incomingId'],
        companyId: j['companyId'],
        incomingNumber: j['incomingNumber'],
        year: j['year'],
        serialNo: j['serialNo'],
        externalNumber: j['externalNumber'],
        externalDate: j['externalDate'] != null ? DateTime.tryParse(j['externalDate']) : null,
        receivedDate: DateTime.tryParse(j['receivedDate'] ?? '') ?? DateTime.now(),
        receivedTime: j['receivedTime'],
        entityId: j['entityId'],
        entityName: j['entityName'] ?? '',
        subject: j['subject'] ?? '',
        documentTypeId: j['documentTypeId'],
        documentTypeName: j['documentTypeName'],
        receiveMethod: j['receiveMethod'] ?? kDefaultReceiveMethod,
        receivedByUserId: j['receivedByUserId'] ?? 0,
        receivedByUserName: j['receivedByUserName'] ?? '',
        status: j['status'] ?? 'New',
        departments: j['departments'] != null
            ? (j['departments'] as List).map((e) => IncomingAssignment.fromJson(e)).toList()
            : const [],
        lastAction: j['lastAction'],
        keywords: j['keywords'],
        notes: j['notes'],
        amount: j['amount'],
        currency: j['currency'],
        exchangeRate: j['exchangeRate'],
        amountInIqd: j['amountInIqd'],
        replies: ReplyLink.listFrom(j['replies']),
        createdAt: parseInstant(j['createdAt']),
        hiddenRepliesCount: j['hiddenRepliesCount'] ?? 0,
      );
}

class MovementLogItem {
  final int movementId;
  final String action;
  final String description;
  final String? fromDepartment;
  final String? toDepartment;
  final String performedByUserName;
  final DateTime performedAt;

  MovementLogItem({
    required this.movementId, required this.action, required this.description,
    this.fromDepartment, this.toDepartment,
    required this.performedByUserName, required this.performedAt,
  });

  factory MovementLogItem.fromJson(Map<String, dynamic> j) => MovementLogItem(
        movementId: j['movementId'],
        action: j['action'] ?? '',
        description: j['description'] ?? '',
        fromDepartment: j['fromDepartment'],
        toDepartment: j['toDepartment'],
        performedByUserName: j['performedByUserName'] ?? '',
        performedAt: parseInstant(j['performedAt']),
      );
}

/// حركةٌ في سجلّ الصادر (ADR-056). [relatedIncomingNumber] يصل لمن يرى ذلك الوارد وحده.
class OutgoingMovementItem {
  final int movementId;
  final String action;
  final String description;
  final int? relatedIncomingId;
  final String? relatedIncomingNumber;
  final String performedByUserName;
  final DateTime performedAt;

  /// تفاصيل أسطراً — ما تغيّر في الجداول بالقديم والجديد (ADR-057).
  final String? details;

  const OutgoingMovementItem({
    required this.movementId, required this.action, required this.description,
    this.relatedIncomingId, this.relatedIncomingNumber,
    required this.performedByUserName, required this.performedAt,
    this.details,
  });

  factory OutgoingMovementItem.fromJson(Map<String, dynamic> j) => OutgoingMovementItem(
        movementId: j['movementId'] ?? 0,
        action: j['action'] ?? '',
        description: j['description'] ?? '',
        relatedIncomingId: j['relatedIncomingId'],
        relatedIncomingNumber: j['relatedIncomingNumber'],
        performedByUserName: j['performedByUserName'] ?? '',
        performedAt: parseInstant(j['performedAt']),
        details: j['details'],
      );
}

/// نتيجة التحقق من ختم QR — `POST /api/verify` (ADR-043).
///
/// ⚠️ **حكمان لا واحد**: [isValid] يقول إن **التوقيع** سليم، و[foundInDb] يقول إن الكتاب
/// **ما زال في السجلّ**. وتوقيعٌ صحيحٌ لكتابٍ مسحوب حالةٌ حقيقية — ودمجُهما يُخفيها.
class VerifyResult {
  final bool isValid;
  final String message;
  final String? number;
  final String? date;
  final String? entity;
  final String? amountInIqd;
  final bool foundInDb;

  /// الحكم بنصّ صفحة الهاتف العامّة (ADR-061): `Genuine` · `Withdrawn` · `Tampered` — وخادمٌ أقدم بلا الحقل يُشتقّ حكمه.
  final String? verdictCode;
  final String? title;
  final String? note;
  final String? companyName;

  /// رقم الإصدار — أكبر من 1 يعني أن الكتاب عُدِّل بعد اعتماده.
  final int? versionNo;

  VerifyResult({
    required this.isValid, required this.message, required this.foundInDb,
    this.number, this.date, this.entity, this.amountInIqd,
    this.verdictCode, this.title, this.note, this.companyName, this.versionNo,
  });

  String get verdict => verdictCode ?? (!isValid ? 'Tampered' : foundInDb ? 'Genuine' : 'Withdrawn');

  factory VerifyResult.fromJson(Map<String, dynamic> j) => VerifyResult(
        isValid: j['isValid'] ?? false,
        message: j['message'] ?? '',
        number: j['number'],
        date: j['date'],
        entity: j['entity'],
        amountInIqd: j['amountInIqd'],
        foundInDb: j['foundInDb'] ?? false,
        verdictCode: j['verdict'],
        title: j['title'],
        note: j['note'],
        companyName: j['companyName'],
        versionNo: (j['versionNo'] as num?)?.toInt(),
      );
}

// ─────────────────────── المعاملات (ADR-045) ───────────────────────

/// نوع الكتاب داخل المعاملة — مرآةُ `CaseMemberKind` في الخادم.
enum CaseMemberKind { incoming, outgoing }

extension CaseMemberKindX on CaseMemberKind {
  /// القيمة كما يقرؤها الخادم (‏`JsonStringEnumConverter` بحساسيةٍ للحروف الكبيرة).
  String get wire => this == CaseMemberKind.incoming ? 'Incoming' : 'Outgoing';
  String get label => this == CaseMemberKind.incoming ? 'وارد' : 'صادر';

  static CaseMemberKind parse(String? raw) =>
      (raw ?? '').toLowerCase() == 'outgoing' ? CaseMemberKind.outgoing : CaseMemberKind.incoming;
}

/// سطرٌ في قائمة المعاملات.
class CaseFileListItem {
  final int caseFileId;
  final String title;
  final int visibleCount;

  /// 🔐 **عددٌ بلا أيّ تفصيل** (قرار المالك): كتبٌ في المعاملة خارج صلاحية الناظر.
  /// ⚠️ **ووجودُه ليس تسريباً بل ضدَّه**: من لا يعرف أن الخيط ناقص يبني قراراً على نصف صورة.
  final int hiddenCount;
  final DateTime createdAt;

  CaseFileListItem({
    required this.caseFileId,
    required this.title,
    required this.visibleCount,
    required this.hiddenCount,
    required this.createdAt,
  });

  factory CaseFileListItem.fromJson(Map<String, dynamic> j) => CaseFileListItem(
        caseFileId: j['caseFileId'] ?? 0,
        title: j['title'] ?? '',
        visibleCount: j['visibleCount'] ?? 0,
        hiddenCount: j['hiddenCount'] ?? 0,
        createdAt: parseInstant(j['createdAt']),
      );
}

/// كتابٌ عضوٌ في معاملة.
class CaseMember {
  final CaseMemberKind kind;
  final int bookId;
  final String? number;

  /// 📅 **يومٌ تقويميّ لا لحظة** — `DateTime.parse` لا `parseInstant` (ADR-032).
  final DateTime date;
  final String subject;
  final String status;

  CaseMember({
    required this.kind,
    required this.bookId,
    required this.number,
    required this.date,
    required this.subject,
    required this.status,
  });

  factory CaseMember.fromJson(Map<String, dynamic> j) => CaseMember(
        kind: CaseMemberKindX.parse(j['kind']),
        bookId: j['bookId'] ?? 0,
        number: j['number'],
        date: DateTime.parse(j['date']),
        subject: j['subject'] ?? '',
        status: j['status'] ?? '',
      );
}

/// معاملةٌ بأعضائها المرئيّين.
class CaseFileDetail {
  final int caseFileId;
  final String title;
  final String? notes;
  final DateTime createdAt;
  final List<CaseMember> members;
  final int hiddenCount;

  CaseFileDetail({
    required this.caseFileId,
    required this.title,
    required this.notes,
    required this.createdAt,
    required this.members,
    required this.hiddenCount,
  });

  factory CaseFileDetail.fromJson(Map<String, dynamic> j) => CaseFileDetail(
        caseFileId: j['caseFileId'] ?? 0,
        title: j['title'] ?? '',
        notes: j['notes'],
        createdAt: parseInstant(j['createdAt']),
        // ⚠️ **الغياب قائمةٌ فارغة لا استثناء** — معاملةٌ فارغة لتوّها لا تُسقط الشاشة.
        members: j['members'] is List
            ? (j['members'] as List)
                .map((e) => CaseMember.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : const [],
        hiddenCount: j['hiddenCount'] ?? 0,
      );
}

/// فحص توفر تسلسل يدوي قبل الاعتماد (ADR-064).
class CheckSerialModel {
  final int serial;
  final String formattedNumber;
  final int currentCounter;
  final bool isAvailable;
  final String? existingBookSubject;
  final DateTime? existingBookDate;
  final String status;

  CheckSerialModel({
    required this.serial,
    required this.formattedNumber,
    required this.currentCounter,
    required this.isAvailable,
    this.existingBookSubject,
    this.existingBookDate,
    required this.status,
  });

  factory CheckSerialModel.fromJson(Map<String, dynamic> j) => CheckSerialModel(
        serial: j['serial'] ?? 0,
        formattedNumber: j['formattedNumber'] ?? '',
        currentCounter: j['currentCounter'] ?? 0,
        isAvailable: j['isAvailable'] ?? false,
        existingBookSubject: j['existingBookSubject'],
        existingBookDate: j['existingBookDate'] != null ? DateTime.tryParse(j['existingBookDate']) : null,
        status: j['status'] ?? '',
      );
}

/// معلومات الترقيم الحالي والتسلسل التلقائي المقترح (ADR-064).
class NumberingInfoModel {
  final int currentCounter;
  final int nextSerial;
  final String nextFormattedNumber;
  final int year;
  final String companyPrefix;

  NumberingInfoModel({
    required this.currentCounter,
    required this.nextSerial,
    required this.nextFormattedNumber,
    required this.year,
    required this.companyPrefix,
  });

  factory NumberingInfoModel.fromJson(Map<String, dynamic> j) => NumberingInfoModel(
        currentCounter: j['currentCounter'] ?? 0,
        nextSerial: j['nextSerial'] ?? 0,
        nextFormattedNumber: j['nextFormattedNumber'] ?? '',
        year: j['year'] ?? 0,
        companyPrefix: j['companyPrefix'] ?? '',
      );
}

// ─────────────── تقرير الترقيم (ADR-070) ───────────────

class NumberingRow {
  /// `Used` · `Gap` · `Deleted` · `Former`.
  final String type;
  final bool reused;
  final String number, status;
  final String? title, entityName, who, note;
  final DateTime? date; // تقويميّ — لا يُحوَّل
  final DateTime? at;

  NumberingRow.fromJson(Map<String, dynamic> j)
      : type = j['type'] ?? '', reused = j['reused'] == true, number = j['number'] ?? '', status = j['status'] ?? '',
        title = j['title'], entityName = j['entityName'], who = j['who'], note = j['note'],
        date = j['date'] == null ? null : DateTime.tryParse(j['date']),
        at = j['at'] == null ? null : parseInstant(j['at']);
}

class NumberingReport {
  final int year;
  final List<int> years;
  final int? first, last;
  final int counter, used, gaps, deleted, reused, manual;

  /// كلُّ المطابق — وقد يزيد على [rows] المعروض.
  final int total;
  final List<NumberingRow> rows;

  NumberingReport.fromJson(Map<String, dynamic> j)
      : year = j['year'], years = List<int>.from(j['years'] ?? const []),
        first = j['summary']['first'], last = j['summary']['last'], counter = j['summary']['counter'] ?? 0,
        used = j['summary']['used'] ?? 0, gaps = j['summary']['gaps'] ?? 0, deleted = j['summary']['deleted'] ?? 0,
        reused = j['summary']['reused'] ?? 0, manual = j['summary']['manual'] ?? 0,
        total = j['total'] ?? 0,
        rows = [for (final r in (j['rows'] as List? ?? const [])) NumberingRow.fromJson(r)];
}

// ─────────────── سلة المحذوفات (ADR-068) ───────────────

class RecycleItem {
  final String kind; // Outgoing · Incoming · Archive · Task
  final int id;
  final String? number, entityName;
  final String title, deletedBy;
  final DateTime deletedAt;

  /// ما سيتغيّر عند الاستعادة (رقمٌ أخذه كتابٌ آخر).
  final String? note;

  /// سببُ منع هذا المستخدم من استعادته، أو `null`.
  final String? blocked;

  RecycleItem({
    required this.kind, required this.id, required this.title, required this.deletedBy, required this.deletedAt,
    this.number, this.entityName, this.note, this.blocked,
  });

  factory RecycleItem.fromJson(Map<String, dynamic> j) => RecycleItem(
        kind: j['kind'] ?? '', id: j['id'], number: j['number'], title: j['title'] ?? '',
        entityName: j['entityName'], deletedBy: j['deletedBy'] ?? '—',
        deletedAt: parseInstant(j['deletedAt']), note: j['note'], blocked: j['blocked'],
      );
}

class RecyclePage {
  final String kind;
  final List<({String kind, int count})> counts;
  final int total;
  final List<RecycleItem> items;
  RecyclePage(this.kind, this.counts, this.total, this.items);

  factory RecyclePage.fromJson(Map<String, dynamic> j) => RecyclePage(
        j['kind'] ?? '',
        [for (final c in (j['counts'] as List? ?? const [])) (kind: c['kind'] as String, count: c['count'] as int)],
        j['total'] ?? 0,
        [for (final i in (j['items'] as List? ?? const [])) RecycleItem.fromJson(i)],
      );
}
