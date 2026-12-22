import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dms_app/core/api_client.dart';
import 'package:dms_app/core/idle_lock.dart';
import 'package:dms_app/core/session.dart';
import 'package:dms_app/core/system_status.dart';
import 'package:dms_app/models.dart';
import 'package:dms_app/widgets/idle_lock_layer.dart';
import 'package:dms_app/widgets/system_shell.dart';

/// حرّاس قفل الشاشة عند الخمول (ADR-069).
class _Store implements IdleStore {
  final m = <String, int>{};
  @override
  Future<int?> get(String key) async => m[key];
  @override
  Future<void> set(String key, int? value) async => value == null ? m.remove(key) : m[key] = value;
}

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://test', token: () => null, companyId: () => 1);
  @override
  Future<void> unlockScreen(String password) async {
    if (password != 'right') throw ApiException(400, 'كلمة المرور غير صحيحة.');
  }
}

class _Session extends SessionNotifier {
  _Session(this._s);
  final SessionState _s;
  @override
  SessionState build() => _s;
  void put(SessionState s) => state = s;
  @override
  Future<void> logout() async => state = const SessionState(loaded: true);
}

class _Status extends SystemStatusNotifier {
  _Status(this._v);
  final SystemView _v;
  @override
  SystemView build() => _v;
}

SessionState _user(int id) => SessionState(
      loaded: true,
      activeCompanyId: 1,
      auth: AuthResult(
        accessToken: 't', accessExpires: DateTime(2030), refreshToken: 'r', userId: id, fullName: 'أحمد', username: 'u',
        role: 'Employee', companyIds: const [1], mustChangePassword: false, companies: const [],
      ),
    );

const _min = 60000;

void main() {
  test('المدّة: اختيارُ المستخدم يقصّر ولا يطيل', () {
    expect(effectiveIdleMinutes(15, null), 15);
    expect(effectiveIdleMinutes(15, 5), 5);
    expect(effectiveIdleMinutes(15, 60), 15);
    expect(effectiveIdleMinutes(0, null), 0);
    expect(effectiveIdleMinutes(0, 10), 10, reason: 'العامّ متوقّف — ويبقى له أن يقفل لنفسه');
  });

  late _Store store;
  late int now;

  /// «نافذة متصفّح» — تشترك مع غيرها في التخزين والساعة.
  ProviderContainer window({SessionState? session, int? policy = 15}) {
    final c = ProviderContainer(overrides: [
      idleStoreProvider.overrideWithValue(store),
      idleClockProvider.overrideWithValue(() => now),
      apiClientProvider.overrideWithValue(_Api()),
      sessionProvider.overrideWith(() => _Session(session ?? _user(1))),
      systemStatusProvider.overrideWith(() => _Status(SystemView(idleLockMinutes: policy))),
    ]);
    addTearDown(c.dispose);
    c.listen(idleLockProvider, (_, _) {});
    return c;
  }

  Future<IdleView> tick(ProviderContainer c) async {
    await Future<void>.delayed(Duration.zero);
    await c.read(idleLockProvider.notifier).evaluate();
    await Future<void>.delayed(Duration.zero);
    return c.read(idleLockProvider);
  }

  setUp(() {
    store = _Store();
    now = DateTime(2026, 12, 22, 10).millisecondsSinceEpoch;
  });

  group('المحرّك', () {
    test('تنبيهٌ قبل دقيقة، ثم قفل — والنشاط يُلغي التنبيه', () async {
      final c = window();
      expect((await tick(c)).locked, isFalse);
      now += 14 * _min + 10000;
      expect((await tick(c)).secondsLeft, 50);
      c.read(idleLockProvider.notifier).activity();
      expect(c.read(idleLockProvider).secondsLeft, isNull);
      now += 14 * _min;
      expect((await tick(c)).locked, isFalse);
      now += _min;
      expect((await tick(c)).locked, isTrue);
    });

    test('🔴 أوّلُ حركةٍ بعد نوم الجهاز تُقفل ولا تجدّد المهلة', () async {
      final c = window();
      await tick(c);
      now += 8 * 60 * _min;
      c.read(idleLockProvider.notifier).activity(); // قبل دقّة المؤقّت
      expect((await tick(c)).locked, isTrue);
      c.read(idleLockProvider.notifier).activity();
      expect((await tick(c)).locked, isTrue, reason: 'الحركة لا تفتح المقفل');
    });

    test('🔴 تحديثُ الصفحة لا يتجاوز القفل، والشاشة مغطّاة حتى يُقرأ', () async {
      final a = window();
      await tick(a);
      await a.read(idleLockProvider.notifier).lockNow();
      final reloaded = window();
      expect(reloaded.read(idleLockProvider).covers(1), isTrue);
      expect((await tick(reloaded)).locked, isTrue);
    });

    test('إغلاقُ المتصفّح ساعاتٍ ثم فتحُه ⟵ مقفل', () async {
      await tick(window());
      now += 60 * _min;
      expect((await tick(window())).locked, isTrue);
    });

    test('نشاطُ نافذةٍ يُبقي أختها، وقفلُها وفتحُها يسريان عليها', () async {
      final a = window(), b = window();
      await tick(a);
      await tick(b);
      now += 14 * _min;
      a.read(idleLockProvider.notifier).activity();
      now += 5 * _min;
      expect((await tick(b)).locked, isFalse);
      await a.read(idleLockProvider.notifier).lockNow();
      expect((await tick(b)).locked, isTrue);
      now += 1000;
      await a.read(idleLockProvider.notifier).unlock('right');
      expect((await tick(b)).locked, isFalse);
    });

    test('🔴 خروجُ نافذةٍ لا يفتح أختها المقفلة', () async {
      final a = window(), b = window();
      await tick(a);
      await a.read(idleLockProvider.notifier).lockNow();
      await tick(b);
      await a.read(sessionProvider.notifier).logout();
      await tick(a);
      now += 5000;
      expect((await tick(b)).locked, isTrue);
    });

    test('دخولٌ جديد بعد قفلٍ وخروج ⟵ مفتوح، وتجديدُ الرمز لا يفتح', () async {
      final c = window();
      await tick(c);
      await c.read(idleLockProvider.notifier).lockNow();
      final s = c.read(sessionProvider.notifier) as _Session;
      s.put(_user(1)); // تجديد الرمز
      expect((await tick(c)).locked, isTrue);
      await s.logout();
      now += 1000;
      s.put(_user(1));
      expect((await tick(c)).locked, isFalse);
    });

    test('الكلمة الخاطئة تُبقي القفل، والصحيحة تفتح ولو رجعت ساعة الجهاز', () async {
      final c = window();
      await tick(c);
      await c.read(idleLockProvider.notifier).lockNow();
      await expectLater(c.read(idleLockProvider.notifier).unlock('x'), throwsA(isA<ApiException>()));
      expect((await tick(c)).locked, isTrue);
      now -= 30 * _min;
      await c.read(idleLockProvider.notifier).unlock('right');
      expect((await tick(c)).locked, isFalse);
      now += 15 * _min;
      expect((await tick(c)).locked, isTrue, reason: 'والمهلة تعمل بعد رجوع الساعة');
    });

    test('المتوقّف لا يُقفل، والاختيار الشخصي يسري فوراً، ولا يُرى لغير صاحبه', () async {
      final c = window(policy: 0);
      await tick(c);
      now += 300 * _min;
      expect((await tick(c)).locked, isFalse);
      c.read(idleLockProvider.notifier).activity();
      await c.read(idleLockProvider.notifier).setPersonal(5);
      now += 5 * _min;
      expect((await tick(c)).locked, isTrue);
      final other = window(session: _user(2), policy: 0);
      final v = await tick(other);
      expect(v.locked, isFalse);
      expect(v.personalMinutes, isNull);
    });

    test('المدّة المحفوظة تُستعمل قبل أن يجيب الخادم', () async {
      await tick(window(policy: 60));
      now += 20 * _min;
      expect((await tick(window(policy: null))).locked, isFalse);
    });
  });

  group('الشاشة', () {
    late TextEditingController form;
    late ProviderContainer c;

    Future<void> pump(WidgetTester t, {double width = 1000, SystemView view = const SystemView(idleLockMinutes: 15)}) async {
      t.view.physicalSize = Size(width, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      form = TextEditingController(text: 'كتابٌ لم يُحفظ');
      addTearDown(form.dispose);
      await t.pumpWidget(ProviderScope(
        overrides: [
          idleStoreProvider.overrideWithValue(store),
          idleClockProvider.overrideWithValue(() => now),
          apiClientProvider.overrideWithValue(_Api()),
          sessionProvider.overrideWith(() => _Session(_user(1))),
          systemStatusProvider.overrideWith(() => _Status(view)),
        ],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: Scaffold(body: TextField(controller: form)),
          builder: (_, ch) => Directionality(textDirection: TextDirection.rtl, child: SystemShell(child: ch!)),
        ),
      ));
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      c = ProviderScope.containerOf(t.element(find.byType(SystemShell)));
    }

    Future<void> lock(WidgetTester t) async {
      now += 16 * _min;
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.text('الشاشة مقفلة'), findsOneWidget);
    }

    testWidgets('🔴 القفل فوق النموذج لا بدله: خطأٌ ثم فتحٌ والنصّ باقٍ', (t) async {
      await pump(t);
      expect(find.byType(IdleLockScreen), findsNothing);
      await lock(t);
      await t.enterText(find.byKey(const Key('unlock-password')), 'wrong');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(find.text('كلمة المرور غير صحيحة.'), findsOneWidget);
      await t.pump();
      expect(t.testTextInput.hasAnyClients, isTrue, reason: 'المؤشّر يعود إلى الحقل');
      await t.enterText(find.byKey(const Key('unlock-password')), 'right');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      await t.pump();
      expect(find.byType(IdleLockScreen), findsNothing);
      expect(form.text, 'كتابٌ لم يُحفظ');
    });

    testWidgets('التنبيه يظهر ولا يمنع النقر، ولمسةٌ تُخفيه', (t) async {
      await pump(t);
      now += 14 * _min + 30000;
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.byType(IdleWarning), findsOneWidget);
      await t.tapAt(const Offset(300, 300));
      await t.pump();
      expect(find.byType(IdleWarning), findsNothing);
    });

    testWidgets('🔴 «خروج» من القفل يُغلق ما فُتح فوق الرئيسية', (t) async {
      await pump(t);
      appNavigatorKey.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('سرّ'))));
      await t.pumpAndSettle();
      await lock(t);
      await t.tap(find.byKey(const Key('unlock-logout')));
      await t.pumpAndSettle();
      expect(find.text('سرّ'), findsNothing);
      expect(c.read(sessionProvider).isLoggedIn, isFalse);
    });

    testWidgets('تحت طبقة الصيانة تبقى المقفلةُ مغطّاة', (t) async {
      await pump(t, view: const SystemView(phase: SystemPhase.unreachable, idleLockMinutes: 15));
      now += 16 * _min;
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.byType(IdleLockScreen), findsOneWidget);
      expect(find.byType(MaintenanceOverlay), findsOneWidget);
    });

    testWidgets('لا فيضَ على الهاتف', (t) async {
      await pump(t, width: 300);
      now += 14 * _min + 30000;
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(t.takeException(), isNull);
      await lock(t);
      expect(t.takeException(), isNull);
    });
  });
}
