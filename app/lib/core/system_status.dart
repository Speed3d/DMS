import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import 'form_drafts.dart';
import 'page_reload.dart';
import 'session.dart';

/// رقم بناء هذه الواجهة — يُخبَز عند البناء بـ`--dart-define=APP_BUILD=<رقم>`، ويساوي
/// `--build-number` نفسه فيحمله `version.json` (ADR-050). **فارغٌ في التطوير** فلا يُقارن شيء.
const String kAppBuild = String.fromEnvironment('APP_BUILD');

/// طور النظام كما تراه الواجهة.
enum SystemPhase {
  /// يعمل.
  ok,

  /// موقوفٌ يدوياً للصيانة — السوبر أدمن وحده يتصفّح.
  lockdown,

  /// استعادة نسخة — محجوبٌ عن الجميع.
  restoring,

  /// **عنوان هذا الجهاز خارج الشبكة المسموح لها** (ADR-071) — النظام يعمل لغيره.
  networkBlocked,

  /// الخادم لا يجيب (يُحدَّث · يُعاد تشغيله · لا إنترنت).
  unreachable,
}

/// حالة النظام — **لقطةٌ من آخر سؤال** للخادم.
class SystemView {
  final SystemPhase phase;
  final LockdownInfo lockdown;
  final AnnouncementInfo announcement;

  /// سبب صيانة الاستعادة (من الخادم).
  final String? restoreReason;

  const SystemView({
    this.phase = SystemPhase.ok,
    this.lockdown = LockdownInfo.off,
    this.announcement = AnnouncementInfo.hidden,
    this.restoreReason,
    this.serverVersion,
    this.idleLockMinutes,
    this.clientAddress,
    this.networkMessage,
  });

  /// عنوان الجهاز كما يراه الخادم — حين يكون ممنوعاً وحده.
  final String? clientAddress;

  /// رسالة الخادم للممنوع.
  final String? networkMessage;

  /// مدّة قفل الشاشة العامّة من آخر استطلاع (ADR-069) — `null` قبل الدخول.
  final int? idleLockMinutes;

  /// إصدار الخادم من آخر استطلاع — `null` قبل الدخول (ADR-054).
  final String? serverVersion;

  SystemView copyWith({SystemPhase? phase, String? networkMessage}) => SystemView(
      phase: phase ?? this.phase,
      lockdown: lockdown,
      announcement: announcement,
      restoreReason: restoreReason,
      serverVersion: serverVersion,
      idleLockMinutes: idleLockMinutes,
      clientAddress: clientAddress,
      networkMessage: networkMessage ?? this.networkMessage);
}

/// الطور من ردّ الخادم — **دالّةٌ نقيّة** تُختبر وحدها.
///
/// ⚠️ `networkBlocked == null` = الخادم لا يعرف مَن السائل بعد ⟵ **يبقى ما كان** ([wasBlocked]) حتى يُحسم.
SystemPhase phaseOf(SystemStatusInfo s, {bool wasBlocked = false}) => s.maintenance
    ? SystemPhase.restoring
    : s.networkBlocked ?? wasBlocked
        ? SystemPhase.networkBlocked
        : s.lockdown.active
            ? SystemPhase.lockdown
            : SystemPhase.ok;

/// هل تُحجب الشاشة عن هذا المستخدم؟ — **دالّةٌ نقيّة** (ADR-042: لا مزوّدَ يشتقّ من مزوّد).
///
/// 🔐 **السوبر أدمن لا يُحجب أثناء الإيقاف** — هو مَن يفحص التحديث (قرار المالك). لكنه
/// يُحجب أثناء الاستعادة وعند انقطاع الخادم لأن النظام معطّلٌ فعلاً.
///
/// ⚠️ **ومَن لم يدخل بعد لا يُحجب بالإيقاف** — شاشة الدخول نفسها تعرض رسالة الإيقاف مع رابط
/// «دخول المسؤول»؛ ولو غطّتها الطبقة لما دخل السوبر أدمن أصلاً.
bool blocksUser(SystemView v, {required bool loggedIn, required bool isSuperAdmin}) => switch (v.phase) {
      SystemPhase.ok => false,
      SystemPhase.lockdown => loggedIn && !isSuperAdmin,
      // شاشة الدخول تبقى: المصرّح له من أيّ مكان يدخل منها.
      SystemPhase.networkBlocked => loggedIn,
      SystemPhase.restoring || SystemPhase.unreachable => true,
    };

/// نبرةُ بطاقة الاتصال في الشريط الجانبيّ.
enum ConnectionTone { ok, attention, down }

/// ما تقوله بطاقة الاتصال — **من حالةٍ حقيقية لا نصٍّ ثابت**.
///
/// 🔴 **كانت بطاقة «وضع المزامنة» تقول دائماً «جميع البيانات محدّثة. آخر مزامنة قبل دقيقتين»**
/// بشريط تقدّمٍ ممتلئ — والخادم متوقّف، ومسوّداتٌ لم تُرسَل. **وطمأنةٌ كاذبة أسوأ من غيابها**:
/// تُقنع الموظف أن كتابه وصل وهو في جهازه. دالّةٌ نقيّة تُختبر (ADR-042).
({String title, String body, ConnectionTone tone}) connectionSummary(SystemPhase phase, int unsentDrafts) {
  final drafts = unsentDrafts == 0
      ? null
      : unsentDrafts == 1
          ? 'مسوّدةٌ لم تُرسَل — افتح «مسوّداتي».'
          : unsentDrafts == 2
              ? 'مسوّدتان لم تُرسَلا — افتح «مسوّداتي».'
              : '$unsentDrafts مسوّدات لم تُرسَل — افتح «مسوّداتي».';
  return switch (phase) {
    SystemPhase.unreachable => (
        title: 'لا اتصال بالخادم',
        body: 'ما تكتبه يُحفظ على هذا الجهاز ويُرسَل بعد عودة الاتصال.',
        tone: ConnectionTone.down,
      ),
    SystemPhase.networkBlocked => (
        title: 'خارج الشبكة المسموح لها',
        body: 'ما تكتبه يُحفظ على هذا الجهاز.',
        tone: ConnectionTone.down,
      ),
    SystemPhase.restoring => (
        title: 'جارٍ استعادة نسخة',
        body: 'النظام متوقّف مؤقتاً حتى تنتهي.',
        tone: ConnectionTone.down,
      ),
    SystemPhase.lockdown => (
        title: 'النظام موقوف للصيانة',
        body: drafts ?? 'المستخدمون محجوبون — أنت وحدك تتصفّح.',
        tone: ConnectionTone.attention,
      ),
    SystemPhase.ok => drafts == null
        ? (title: 'متصل', body: 'كلُّ ما كتبته وصل إلى النظام.', tone: ConnectionTone.ok)
        : (title: 'متصل', body: drafts, tone: ConnectionTone.attention),
  };
}

/// مفتاح الملّاح الجذريّ — لحوارات تُفتح من فوق الملّاح (الشريط في `MaterialApp.builder`
/// لا يملك ملّاحاً فوقه).
final appNavigatorKey = GlobalKey<NavigatorState>();

/// يستطلع حالة النظام — **كل 30 ثانية** وهو سليم (قرار المالك)، و**كل 5 ثوانٍ** وهو متوقّف
/// لتختفي الطبقة سريعاً عند عودته، **وفوراً** حين يعود طلبٌ بصيانة أو انقطاع (`ping`).
class SystemStatusNotifier extends Notifier<SystemView> {
  static const healthyInterval = Duration(seconds: 30);
  static const troubledInterval = Duration(seconds: 5);

  /// فشلان متتاليان قبل إعلان «لا يجيب» — فانقطاعٌ لحظيّ لا يُغطّي الشاشة.
  static const failuresBeforeUnreachable = 2;

  Timer? _timer;
  bool _checking = false;
  int _failures = 0;

  @override
  SystemView build() {
    ref.onDispose(() => _timer?.cancel());
    Future.microtask(check);
    return const SystemView();
  }

  /// سؤالٌ فوريّ — يُنادى من عميل الـAPI عند 503 أو انقطاع.
  void ping() {
    if (!_checking) unawaited(check());
  }

  /// ردّ الخادم طلباً لأن عنوان الجهاز خارج الشبكة المسموح لها (ADR-071).
  void networkBlocked(String message) {
    if (state.phase == SystemPhase.networkBlocked) return;
    state = state.copyWith(phase: SystemPhase.networkBlocked, networkMessage: message);
    _schedule(troubledInterval);
  }

  Future<void> check() async {
    if (_checking) return;
    _checking = true;
    final before = state.phase;
    try {
      final s = await ref.read(apiClientProvider).systemStatus();
      _failures = 0;
      state = SystemView(
        phase: phaseOf(s, wasBlocked: before == SystemPhase.networkBlocked),
        clientAddress: s.clientAddress,
        networkMessage: state.networkMessage,
        lockdown: s.lockdown,
        announcement: s.announcement,
        restoreReason: s.reason,
        serverVersion: s.serverVersion,
        idleLockMinutes: s.idleLockMinutes ?? state.idleLockMinutes,
      );
    } catch (_) {
      if (++_failures >= failuresBeforeUnreachable) {
        state = state.copyWith(phase: SystemPhase.unreachable);
      } else {
        // فشلٌ أوّل — أعِد السؤال بعد قليل بدل انتظار الدورة كاملة.
        _schedule(troubledInterval);
        return;
      }
    } finally {
      _checking = false;
    }

    // عاد النظام بعد توقّف ⇒ لعلّ الواجهة نفسها تحدّثت أثناءه.
    if (before != SystemPhase.ok && state.phase == SystemPhase.ok) {
      unawaited(reloadIfNewBuild());
    }
    _schedule(state.phase == SystemPhase.ok ? healthyInterval : troubledInterval);
  }

  void _schedule(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, check);
  }
}

final systemStatusProvider =
    NotifierProvider<SystemStatusNotifier, SystemView>(SystemStatusNotifier.new);

/// يُعيد تحميل الصفحة **مرّةً واحدة** إن نُشر إصدارٌ أحدث من الذي يعمل (ADR-050).
///
/// 🔴 **لماذا؟** مَن ترك الصفحة مفتوحةً أثناء التحديث يبقى على الإصدار القديم يكلّم خادماً
/// جديداً — وتلك وصفةُ أعطالٍ غريبة لا تتكرّر عند أحدٍ غيره.
/// ⚠️ **ولا يحدث شيء بلا `APP_BUILD`** (التطوير) أو إن تعذّرت قراءة `version.json`.
Future<void> reloadIfNewBuild({
  String current = kAppBuild,
  Future<String?> Function() fetch = fetchDeployedBuild,
  void Function() reload = reloadPage,
}) async {
  if (!shouldReload(current, await fetch())) return;
  // 🔴 **يُفرَغ كلُّ نموذجٍ مفتوح قبل إعادة التحميل** (ADR-051) — وإلا ضاع ما كُتب منذ آخر
  //    حفظٍ تلقائيّ (حتى 3 ثوانٍ). وبعد التحميل يُنبَّه صاحبه إلى مسوّدته.
  await DraftAutosaver.flushAll();
  reload();
}

/// القرار وحده — **دالّةٌ نقيّة** تُختبر.
bool shouldReload(String current, String? deployed) =>
    current.isNotEmpty && deployed != null && deployed.isNotEmpty && deployed != current;
