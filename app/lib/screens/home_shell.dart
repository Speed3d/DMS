import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/idle_lock.dart';
import '../core/company_providers.dart';
import '../core/form_drafts.dart';
import '../core/session.dart';
import '../core/system_status.dart';
import '../core/outgoing_providers.dart';
import '../core/incoming_providers.dart';
import '../core/notification_providers.dart';
import '../core/case_file_providers.dart';
import '../core/task_providers.dart';
import '../widgets/sidebar.dart';
import '../widgets/topbar.dart';

import 'change_password_screen.dart';
import 'archive_list_screen.dart';
import 'dashboard_screen.dart';
import 'my_drafts_screen.dart';
import 'outgoing_list_screen.dart';
import 'incoming_list_screen.dart';
import 'reports_screen.dart';
import 'settings_screen.dart';
import 'users_screen.dart';
import 'backup_screen.dart';
import 'employee_list_screen.dart';
import 'payroll_years_screen.dart';
import 'profile_screen.dart';
import 'recycle_bin_screen.dart';
import 'case_files_screen.dart';
import 'task_board_screen.dart';
import 'task_list_screen.dart';


/// Hint: الهيكل الرئيسي للتطبيق (Shell) الذي يجمع القائمة الجانبية والشريط العلوي مع محتوى الشاشات
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});
  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;
  bool _isSidebarOpen = true;
  bool _initialized = false;
  bool _wasMobile = false;

  @override
  void initState() {
    super.initState();
    // عند فتح التطبيق (أو بعد إعادة تحميل الصفحة إثر تحديث) ⇒ تنبيهٌ إن بقي ما لم يُرسَل.
    WidgetsBinding.instance.addPostFrameCallback((_) => _notifyUnsentDrafts());
  }

  /// «لديك N مسوّدة لم تُرسَل — مراجعة» (ADR-051، قرار المالك: تنبيهٌ ومراجعة لا إرسالٌ صامت).
  void _notifyUnsentDrafts() {
    if (!mounted) return;
    final s = ref.read(sessionProvider);
    final userId = s.auth?.userId;
    if (userId == null) return;
    final count = splitByCompany(draftsOf(ref.read(formDraftStoreProvider).all(), userId), s.effectiveCompanyId)
        .here
        .length;
    if (count == 0) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const Key('unsent-drafts-snack'),
        duration: const Duration(seconds: 10),
        content: Text(draftsNoticeText(count)),
        action: SnackBarAction(label: 'مراجعة', onPressed: () => setState(() => _index = 1)),
      ));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isMobile = MediaQuery.of(context).size.width < 900;
    if (!_initialized) {
      _isSidebarOpen = !isMobile;
      _wasMobile = isMobile;
      _initialized = true;
    } else if (isMobile && !_wasMobile) {
      _isSidebarOpen = false;
      _wasMobile = true;
    } else if (!isMobile && _wasMobile) {
      _isSidebarOpen = true;
      _wasMobile = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final auth = session.auth!;

    // عاد النظام بعد توقّفٍ أو انقطاع ⇒ نبّه إلى ما لم يُرسَل (`listen` لا `watch` — لا اشتقاق).
    ref.listen<SystemView>(systemStatusProvider, (prev, next) {
      if (prev != null && prev.phase != SystemPhase.ok && next.phase == SystemPhase.ok) {
        // 🔴 **ما فشل تحميلُه أثناء الغياب يُعاد** — وإلا بقي اسمُ الشركة «جاري التحميل...»
        //    والقوائم رسائلَ خطأ حتى يضغط المستخدم «تحديث» بنفسه (كُشف حيّاً 2026-09-24).
        //    ⚠️ إبطالُ مزوّدٍ غير معروض لا يكلّف شيئاً — يُجلب ما على الشاشة وحده.
        ref.invalidate(activeCompanyProvider);
        invalidateOutgoing(ref);
        invalidateIncoming(ref);
        invalidateTasks(ref);
        invalidateCaseFiles(ref);
        invalidateNotifications(ref);
        _notifyUnsentDrafts();
      }
    });
    final canManageUsers = const ['SuperAdmin', 'President', 'Manager'].contains(auth.role);
    final isSuper = auth.isSuperAdmin;

    // قائمة ثابتة المؤشرات (0..10) — الإظهار/الإخفاء يُدار في الـ Sidebar حسب صلاحيات الأقسام.
    //
    // 🔴 **الوحدات الجديدة تُلحَق في آخر القائمة ولا تُدرَج في وسطها** مهما بدا موضعها
    //    الطبيعي أنسب: المؤشرات مرجعيةٌ ثابتة يعتمد عليها `_isIndexAllowed` وعناوين الشاشات
    //    و`Sidebar`، **و`dashboard_screen` ينادي `onNavigate(2)` و`(3)` برقم حرفي**. إدراج
    //    بندٍ في الوسط يُزيح كل ما بعده فيفتح زرٌّ شاشةً غير التي يَعِد بها.
    //    الترتيب **البصري** يحدّده الشريط الجانبي وحده، لا ترتيب هذه القائمة.
    final pages = <Widget>[
      DashboardScreen(onNavigate: (i) => setState(() => _index = i)),
      const MyDraftsScreen(),         // 1  — مسوّداتي (ADR-051؛ كانت «أوفلاين»)
      const OutgoingListScreen(),
      const IncomingListScreen(),
      const ArchiveListScreen(),
      const ReportsScreen(),
      const SettingsScreen(),
      const UsersScreen(),
      const BackupScreen(),
      const EmployeeListScreen(),   // 9  — الموظفون
      const PayrollYearsScreen(),   // 10 — الرواتب
      const ProfileScreen(),        // 11 — الملف الشخصي (ADR-033)
      const TaskListScreen(),       // 12 — المهام (ADR-037)
      const TaskBoardScreen(),      // 13 — لوحة المهام (الدفعة ٧)
      const CaseFilesScreen(),      // 14 — المعاملات (ADR-045)
      const RecycleBinScreen(),     // 15 — سلة المحذوفات (ADR-068)
    ];

    if (_index >= pages.length) _index = 0;
    // إن كان القسم الحالي غير مسموح، عُد للرئيسية.
    if (!_isIndexAllowed(_index, session, canManageUsers, isSuper)) _index = 0;

    final screenWidth = MediaQuery.of(context).size.width;
    final isMobileLayout = screenWidth < 900;
    final isSmallScreen = screenWidth < 600;

    final sidebarWidget = AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      width: _isSidebarOpen ? 266 : 0,
      child: ClipRect(
        child: OverflowBox(
          minWidth: 266,
          maxWidth: 266,
          alignment: Alignment.centerRight,
          child: Sidebar(
            selectedIndex: _index,
            onSelected: (i) => setState(() {
              _index = i;
              if (isMobileLayout) _isSidebarOpen = false;
            }),
            onClose: isMobileLayout ? () => setState(() => _isSidebarOpen = false) : null,
            canManageUsers: canManageUsers,
            isSuperAdmin: isSuper,
            modules: session.modules,
            canSeeEmployees: session.canSeeEmployees,
            canSeePayroll: session.canSeePayroll,
            canSeeTasks: session.canSeeTasks,
          ),
        ),
      ),
    );

    final mainContent = Column(
      children: [
        Consumer(
          builder: (context, ref, child) {
            final company = ref.watch(activeCompanyProvider).value;
            final companyName = company?.name ?? 'جاري التحميل...';
            final logoUrl = companyLogoUrl(company);
            final pageTitle = _getPageTitle(_index, canManageUsers, isSuper);
            return Topbar(
              title: isSmallScreen ? pageTitle : '$pageTitle - $companyName',
              subtitle: _getPageSubtitle(_index, canManageUsers, isSuper),
              logoUrl: logoUrl,
              onProfileTap: _showProfileMenu,
              onMenuTap: () => setState(() => _isSidebarOpen = !_isSidebarOpen),
              onNavigate: (i) => setState(() => _index = i),
            );
          },
        ),
        Expanded(
          child: ClipRect( // لمنع المحتوى من التجاوز
            child: Consumer(
              builder: (context, ref, child) {
                final session = ref.watch(sessionProvider);
                return KeyedSubtree(
                  key: ValueKey(session.effectiveCompanyId),
                  child: pages[_index],
                );
              }
            ),
          ),
        ),
      ],
    );

    return PopScope(
      canPop: !(isMobileLayout && _isSidebarOpen),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _isSidebarOpen) {
          setState(() => _isSidebarOpen = false);
        }
      },
      child: Scaffold(
        body: isMobileLayout
            ? Stack(
                children: [
                  Positioned.fill(child: mainContent),
                  if (_isSidebarOpen)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() => _isSidebarOpen = false),
                        child: Container(color: Colors.black54),
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: sidebarWidget,
                  ),
                ],
              )
            : Row(
                children: [
                  sidebarWidget,
                  Expanded(child: mainContent),
                ],
              ),
      ),
    );
  }

  /// 🔴 **القائمة تُرسى على الزرّ نفسه** (بلاغ المالك 2026-08-20).
  ///
  /// كان الموضع مكتوباً أرقاماً ثابتة `RelativeRect.fromLTRB(26, 70, 26, 0)` — و`L`/`R`
  /// هناك **فيزيائيّان لا منطقيّان**، فبقيت القائمة في يسار الشاشة بينما الزرّ في
  /// يمينها بواجهةٍ من اليمين لليسار. الآن تُشتقّ من مستطيل الزرّ فتلتصق به مهما
  /// تغيّر عرض النافذة أو اتجاهها.
  void _showProfileMenu(BuildContext anchorContext) {
    final auth = ref.read(sessionProvider).auth!;
    final button = anchorContext.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(anchorContext).context.findRenderObject() as RenderBox?;

    // ⚠️ الاحتياط ليس تجميلاً: `findRenderObject` تعود فارغةً إن نُودي قبل التخطيط.
    final position = (button == null || overlay == null)
        ? const RelativeRect.fromLTRB(26, 70, 26, 0)
        : RelativeRect.fromRect(
            Rect.fromPoints(
              button.localToGlobal(Offset.zero, ancestor: overlay),
              button.localToGlobal(
                  button.size.bottomRight(Offset.zero), ancestor: overlay),
            ),
            Offset.zero & overlay.size,
          );

    showMenu<String>(
      context: context,
      position: position,
      items: [
        const PopupMenuItem(value: 'profile', child: Text('الملف الشخصي')),
        const PopupMenuItem(value: 'password', child: Text('تغيير كلمة المرور')),
        if (auth.isSuperAdmin || auth.companyIds.length > 1) const PopupMenuItem(value: 'switch', child: Text('تبديل الشركة')),
        const PopupMenuItem(value: 'lock', child: Text('قفل الشاشة')),
        const PopupMenuItem(value: 'logout', child: Text('تسجيل الخروج', style: TextStyle(color: Colors.red))),
      ],
    ).then((v) {
      if (!mounted) return;
      if (v == 'profile') {
        // ⚠️ **مؤشّرٌ في القشرة لا شاشةٌ مدفوعة**: الشاشة المدفوعة تفقد الشريط العلوي
        //    والجانبي، فيبدو البروفايل نافذةً معلّقة خارج النظام.
        setState(() => _index = 11);
      } else if (v == 'password') {
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChangePasswordScreen()));
      } else if (v == 'switch') {
        _switchCompany();
      } else if (v == 'lock') {
        ref.read(idleLockProvider.notifier).lockNow();
      } else if (v == 'logout') {
        ref.read(sessionProvider.notifier).logout();
      }
    });
  }

  void _switchCompany() async {
    final api = ref.read(apiClientProvider);
    final companies = await api.companies();
    if (!mounted) return;
    if (!context.mounted) return;
    
    // ignore: use_build_context_synchronously
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('اختر الشركة'),
        children: companies
            .map((c) => SimpleDialogOption(
                  onPressed: () {
                    ref.read(sessionProvider.notifier).setActiveCompany(c.companyId);
                    // إبطال مزوّدات الشركة ليُعاد جلبها فوراً بالشركة الجديدة
                    // (يمنع ظهور إشعارات/بيانات الشركة السابقة).
                    //
                    // 🔴 **والإشعارات صراحةً** (ADR-046): التعليق كان يَعِد بمنع إشعارات
                    //    الشركة السابقة **ولا يُبطلها** — ونجا الأمر لأن مزوّديها يراقبان
                    //    الجلسة فيُعادان ضمناً. **ووعدٌ يُنفَّذ بالصدفة يسقط عند أول تعديل**،
                    //    فصار الإبطال صريحاً كنظرائه.
                    invalidateOutgoing(ref);
                    invalidateIncoming(ref);
                    invalidateNotifications(ref);
                    ref.invalidate(activeCompanyProvider);
                    Navigator.pop(ctx);
                    setState(() {});
                  },
                  child: Text('${c.name} (${c.prefix})'),
                ))
            .toList(),
      ),
    );
  }

  bool _isIndexAllowed(int index, SessionState session, bool canManageUsers, bool isSuper) => switch (index) {
        0 || 1 => true,
        2 => session.hasModule('Outgoing'),
        3 => session.hasModule('Incoming'),
        4 => session.hasModule('Archive'),
        5 => session.hasModule('Reports'),
        6 => canManageUsers && session.hasModule('Settings'),
        7 => canManageUsers && session.hasModule('Users'),
        8 => isSuper && session.hasModule('Backup'),
        // ⚠️ **كل مؤشّر بحارسه** (ADR-025): فتحُ قسمٍ لا يفتح الآخر، ولو جُمعا هنا
        //    لفتح قسمُ الموظفين شاشةَ الرواتب — وهو ما جاء الفصل ليمنعه.
        9 => session.canSeeEmployees,
        10 => session.canSeePayroll,
        // 🔴 **بلا حارس عمداً** (ADR-033): البروفايل بياناتُ صاحب الجلسة نفسه، والخادم
        //    يشتقّها من التوكن. حارسٌ هنا كان سيمنع مَن يحقّ له لا مَن لا يحقّ — والقارئ
        //    داخلٌ كغيره، فحدّ «فوق القارئ» يحمي بيانات الغير لا بيانات المرء عن نفسه.
        11 => true,
        // ⚠️ **الحدّان معاً** (ADR-037): القسم **ودورٌ فوق القارئ** — مرآةُ
        //    `[RequireGrantedModule]`، فبندٌ يقود إلى شاشة تردّ 403 أسوأ من إخفائه.
        12 => session.canSeeTasks,
        // اللوحة عرضٌ آخر للمهام — **حارسُها هو حارسُها** لا حارسٌ أضعف.
        13 => session.canSeeTasks,
        // ⚠️ **أحد القسمين لا كلاهما** (ADR-045): المعاملة تجمع نوعين، ومَن يملك الصادر
        //    وحده له فيها معاملاتٌ كلُّ كتبها صادر. ومرآتُه في الخادم `RequireReadAccess`.
        14 => session.hasModule('Incoming') || session.hasModule('Outgoing'),
        15 => canSeeRecycleBin(canManageUsers, session.modules),
        _ => false,
      };

  String _getPageTitle(int index, bool canManageUsers, bool isSuper) => switch (index) {
        15 => 'سلة المحذوفات',
        14 => 'المعاملات',
        0 => 'الرئيسية',
        1 => 'مسوّداتي',
        2 => 'الصادر',
        3 => 'الوارد',
        4 => 'الأرشيف',
        5 => 'التقارير المالية',
        6 => 'الإعدادات والقوالب',
        7 => 'المستخدمون',
        8 => 'النسخ الاحتياطي',
        9 => 'الموظفون',
        10 => 'الرواتب',
        11 => 'الملف الشخصي',
        12 => 'المهام',
        13 => 'لوحة المهام',
        _ => '',
      };

  String _getPageSubtitle(int index, bool canManageUsers, bool isSuper) => switch (index) {
        15 => 'ما حُذف من الكتب والمستندات والمهام — واستعادتُه',
        14 => 'خيوطُ المراسلات — الوارد والصادر في قضيةٍ واحدة',
        0 => 'نظرة عامة على نشاط الشركة',
        1 => 'ما كتبته ولم يُرسَل بعد — يُحفظ تلقائياً على هذا الجهاز',
        2 => 'إدارة الكتب الصادرة والاعتمادات',
        3 => 'إدارة الكتب الواردة الواردة إلى الشركة',
        4 => 'أرشفة الوثائق السابقة والبحث فيها',
        5 => 'إحصائيات مالية للصادر والوارد',
        6 => 'إدارة إعدادات النظام وقوالب الطباعة',
        7 => 'إدارة صلاحيات وحسابات الموظفين',
        8 => 'أخذ نسخ احتياطية واستعادتها',
        9 => 'بطاقات الموظفين وشروط عملهم في هذه الشركة',
        10 => 'كشوف الرواتب الشهرية وإيصالات الاستلام',
        11 => 'بياناتك وإجازاتك ورواتبك',
        12 => 'متابعة المهام والتكليفات ومواعيدها',
        13 => 'اسحب المهمة بين الحالات — والأعمدة المسموحة وحدها تُبرَز',
        _ => '',
      };
}
