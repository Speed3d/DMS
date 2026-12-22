import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'form_drafts.dart';
import 'session.dart';
import 'system_status.dart';

/// قفل الشاشة عند الخمول (ADR-069).
///
/// 🔐 **قفلٌ في الواجهة**: يحمي حاسبةً تُركت مفتوحة مِن الجالس أمامها، لا مِن خبيرٍ يصل إلى
/// ملفات المتصفّح. فقفلُ ويندوز يبقى مطلوباً.

/// الخيارات بالدقائق — **مطابقةٌ لـ`IdleLock.Options` في الخادم** (واختبارٌ يطابقهما).
const kIdleLockOptions = [5, 10, 15, 30, 60];
const kIdleLockDefault = 15;

/// كم ثانيةً قبل القفل يظهر التنبيه.
const kIdleWarnSeconds = 60;

String idleMinutesLabel(int m) => m <= 0 ? 'متوقّف' : '$m ${m <= 10 ? 'دقائق' : 'دقيقة'}';

/// المدّة النافذة بالدقائق (`0` = لا قفل). **اختيارُ المستخدم يقصّر ولا يطيل.**
int effectiveIdleMinutes(int policy, int? personal) {
  final own = personal ?? 0;
  if (own <= 0) return math.max(policy, 0);
  return policy <= 0 ? own : math.min(policy, own);
}

/// تخزينٌ **تشترك فيه نوافذ المتصفّح** ويبقى بعد إعادة التحميل. خلف واجهةٍ ليُختبر.
abstract class IdleStore {
  Future<int?> get(String key);
  Future<void> set(String key, int? value);
}

/// `SharedPreferencesAsync` عمداً لا `SharedPreferences`: الثانية تحفظ نسخةً في ذاكرة كل نافذة،
/// فلا ترى نافذةٌ نشاطَ أختها ولا قفلَها.
class PrefsIdleStore implements IdleStore {
  final _memory = <String, int>{}; // تخزينٌ معطَّل ⟵ يبقى القفل يعمل في هذه النافذة

  @override
  Future<int?> get(String key) async {
    try {
      return await SharedPreferencesAsync().getInt(key) ?? _memory[key];
    } catch (_) {
      return _memory[key];
    }
  }

  @override
  Future<void> set(String key, int? value) async {
    value == null ? _memory.remove(key) : _memory[key] = value;
    try {
      final p = SharedPreferencesAsync();
      value == null ? await p.remove(key) : await p.setInt(key, value);
    } catch (_) {}
  }
}

final idleStoreProvider = Provider<IdleStore>((_) => PrefsIdleStore());

/// الساعة — تُستبدل في الاختبار.
final idleClockProvider = Provider<int Function()>((_) => () => DateTime.now().millisecondsSinceEpoch);

class IdleView {
  /// المستخدم الذي فُحصت حالتُه. **ومَن لم تُفحص حالتُه بعد تُغطّى شاشتُه** — وإلا كشف تحديثُ
  /// الصفحة محتواها لحظةً قبل أن يُقرأ أنها مقفلة.
  final int? userId;
  final bool locked;

  /// الثواني الباقية — حين يحين التنبيه وحده.
  final int? secondsLeft;

  /// اختيارُ المستخدم على هذا الجهاز.
  final int? personalMinutes;

  const IdleView({this.userId, this.locked = false, this.secondsLeft, this.personalMinutes});

  bool covers(int? sessionUserId) => sessionUserId != null && (userId != sessionUserId || locked);

  @override
  bool operator ==(Object other) =>
      other is IdleView &&
      other.userId == userId &&
      other.locked == locked &&
      other.secondsLeft == secondsLeft &&
      other.personalMinutes == personalMinutes;

  @override
  int get hashCode => Object.hash(userId, locked, secondsLeft, personalMinutes);
}

class IdleLockNotifier extends Notifier<IdleView> {
  static const _writeEveryMs = 3000;

  int? _uid;
  int _activity = 0, _lastWrite = 0, _lockedAt = 0, _unlockedAt = 0, _limit = 0;
  int? _personal;
  bool _evaluating = false;

  IdleStore get _store => ref.read(idleStoreProvider);
  int get _now => ref.read(idleClockProvider)();

  static String _k(String what, int uid) => 'dms_idle_${what}_$uid';
  static const _kPolicy = 'dms_idle_policy';

  @override
  IdleView build() {
    final timer = Timer.periodic(const Duration(seconds: 1), (_) => evaluate());
    ref.onDispose(timer.cancel);
    // `listen` لا `watch`: حدثٌ يُعالَج لا سلسلةُ اشتقاق (ADR-042).
    ref.listen(sessionProvider, _onSession);
    final s = ref.read(sessionProvider);
    _uid = s.loaded ? s.auth?.userId : null;
    Future.microtask(evaluate);
    return const IdleView();
  }

  void _onSession(SessionState? before, SessionState now) {
    final uid = now.loaded ? now.auth?.userId : null;
    if (uid == _uid) return; // تجديدُ الرمز وتبديلُ الشركة
    _uid = uid;
    _activity = _lastWrite = _lockedAt = _unlockedAt = _limit = 0;
    _personal = null;
    if (uid == null) {
      // 🔴 الخروج **لا يمحو** ختم القفل: نافذةٌ أخرى مقفلةٌ بالحساب نفسه كانت ستُفتح به بلا كلمة.
      state = const IdleView();
      return;
    }
    if (before?.loaded == true) {
      // دخولٌ بكلمة المرور الآن ⟵ مفتوح.
      state = IdleView(userId: uid);
      _open(uid);
    } else {
      evaluate(); // جلسةٌ محفوظة (تحديث الصفحة) ⟵ يُسأل التخزين أوّلاً
    }
  }

  /// يُثبت أن صاحب الجلسة كتب كلمته الآن.
  Future<void> _open(int uid) async {
    _activity = _lastWrite = _now;
    // أحدثُ من آخر قفلٍ ولو رجعت ساعة الجهاز إلى الوراء.
    _unlockedAt = math.max(_now, _lockedAt + 1);
    final stored = await _store.get(_k('locked', uid)) ?? 0;
    if (uid != _uid) return;
    _unlockedAt = math.max(_unlockedAt, stored + 1);
    await _store.set(_k('activity', uid), _activity);
    await _store.set(_k('unlocked', uid), _unlockedAt);
  }

  /// يقرأ ما كتبته النوافذ كلُّها ثم يحكم. **بالساعة لا بعدّ الدقّات** — المؤقّت يبطؤ في نافذةٍ
  /// مخفيّة ويتوقّف وجهازُها نائم.
  Future<void> evaluate() async {
    final uid = _uid;
    if (uid == null || _evaluating) return;
    _evaluating = true;
    try {
      final v = await Future.wait([
        _store.get(_k('activity', uid)),
        _store.get(_k('locked', uid)),
        _store.get(_k('unlocked', uid)),
        _store.get(_k('personal', uid)),
        _store.get(_kPolicy),
      ]);
      if (uid != _uid) return;

      final now = _now;
      _activity = math.max(_activity, v[0] ?? 0);
      if (_activity == 0 || _activity > now) {
        // أوّل مرّة · أو رجعت الساعة — **ويُحفظ**: وإلا أُغلق المتصفّح بلا حركة ففُتح غداً بلا قفل.
        _activity = _lastWrite = now;
        unawaited(_store.set(_k('activity', uid), now));
      }
      _lockedAt = math.max(_lockedAt, v[1] ?? 0);
      _unlockedAt = math.max(_unlockedAt, v[2] ?? 0);
      _personal = v[3];

      final server = ref.read(systemStatusProvider).idleLockMinutes;
      if (server != null && server != v[4]) unawaited(_store.set(_kPolicy, server));
      _limit = effectiveIdleMinutes(server ?? v[4] ?? kIdleLockDefault, _personal) * 60000;

      if (_lockedAt <= _unlockedAt && _limit > 0 && now - _activity >= _limit) {
        await _lock(uid);
        return;
      }
      _publish();
    } finally {
      _evaluating = false;
    }
  }

  void _publish() {
    final locked = _lockedAt > _unlockedAt;
    final left = _limit <= 0 ? null : ((_limit - (_now - _activity)) / 1000).ceil();
    final next = IdleView(
      userId: _uid,
      locked: locked,
      secondsLeft: !locked && left != null && left <= kIdleWarnSeconds ? math.max(left, 0) : null,
      personalMinutes: _personal,
    );
    if (next != state) state = next;
  }

  /// حركةُ فأرةٍ أو ضغطةُ مفتاح أو لمسة.
  void activity() {
    final uid = _uid;
    if (uid == null || state.userId != uid || state.locked) return;
    final now = _now;
    if (_limit > 0 && now - _activity >= _limit) {
      // 🔴 **أوّلُ حركةٍ بعد المهلة لا تجدّدها**: جهازٌ استيقظ من نومه تصل حركتُه قبل دقّة
      //    المؤقّت — فلو سُجّلت نشاطاً لما أُقفلت شاشته أبداً. والحُكم للتخزين (نافذةٌ أخرى قد تكون نشطة).
      evaluate();
      return;
    }
    _activity = now;
    if (state.secondsLeft != null) _publish();
    if (now - _lastWrite >= _writeEveryMs) {
      _lastWrite = now;
      unawaited(_store.set(_k('activity', uid), now));
    }
  }

  /// «قفل الشاشة» من قائمة الحساب.
  Future<void> lockNow() async {
    if (_uid case final uid?) await _lock(uid);
  }

  Future<void> _lock(int uid) async {
    _lockedAt = math.max(_now, _unlockedAt + 1);
    _publish();
    await _store.set(_k('locked', uid), _lockedAt);
    await DraftAutosaver.flushAll(); // قد يُغلق المتصفّح وهو مقفل
  }

  /// يرمي `ApiException` إن كانت الكلمة خاطئة أو الحساب مقفلاً — وتبقى الشاشة مقفلة.
  Future<void> unlock(String password) async {
    final uid = _uid;
    if (uid == null) return;
    await ref.read(apiClientProvider).unlockScreen(password);
    if (uid != _uid) return;
    final opened = _open(uid);
    _publish();
    await opened;
  }

  Future<void> setPersonal(int? minutes) async {
    final uid = _uid;
    if (uid == null) return;
    await _store.set(_k('personal', uid), minutes);
    _personal = minutes;
    await evaluate();
  }
}

final idleLockProvider = NotifierProvider<IdleLockNotifier, IdleView>(IdleLockNotifier.new);
