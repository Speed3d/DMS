import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dms_app/core/api_client.dart';
import 'package:dms_app/core/session.dart';
import 'package:dms_app/core/system_status.dart';
import 'package:dms_app/models.dart';
import 'package:dms_app/screens/network_access_screen.dart';
import 'package:dms_app/widgets/system_shell.dart';

/// حرّاس القائمة البيضاء (ADR-071).
class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://test', token: () => null, companyId: () => 1);
  final saves = <String>[];
  String? failWith;
  String mode = 'Watch';
  List<NetworkEntryInfo> entries = const [NetworkEntryInfo('5.6.7.0/24', 'المكتب')];
  List<String> remote = [];
  bool office = false;
  Map<String, dynamic>? lan;

  NetworkAccessInfo get _info => NetworkAccessInfo.fromJson({
        'mode': mode,
        'entries': [for (final e in entries) {'value': e.value, 'note': e.note}],
        'remoteUsers': remote,
        'autoOffice': office, 'officeAddresses': office ? ['5.6.7.8'] : <String>[],
        'officeChangedAt': office ? '2026-12-22T09:00:00Z' : null, 'lan': lan,
        'clientAddress': '9.9.9.9', 'clientListed': false, 'suggestion': '9.9.9.9',
        'users': [
          {'username': 'admin', 'fullName': 'المالك', 'role': 'SuperAdmin'},
          {'username': 'ali', 'fullName': 'علي', 'role': 'Employee'},
        ],
        'recent': [
          {'address': '8.8.8.8', 'username': 'ali', 'fullName': 'علي', 'lastAt': '2026-12-22T09:00:00Z', 'days': 3, 'blocked': false},
          {'address': '7.7.7.7', 'username': null, 'lastAt': '2026-12-22T09:00:00Z', 'days': 1, 'blocked': true},
        ],
      });

  @override
  Future<NetworkAccessInfo> networkAccess() async => _info;

  @override
  Future<NetworkAccessInfo> setNetworkAccess(
      {required String mode, required List<NetworkEntryInfo> entries, required List<String> remoteUsers, bool? autoOffice}) async {
    saves.add('$mode|${entries.map((e) => e.value).join(',')}|${remoteUsers.join(',')}${autoOffice == null ? '' : '|office=$autoOffice'}');
    if (failWith != null) throw ApiException(400, failWith!);
    this.mode = mode;
    this.entries = entries;
    remote = remoteUsers;
    office = autoOffice ?? office;
    return _info;
  }
}

class _Status extends SystemStatusNotifier {
  _Status(this._v);
  final SystemView _v;
  @override
  SystemView build() => _v;
}

class _Session extends SessionNotifier {
  @override
  SessionState build() => SessionState(
        loaded: true,
        activeCompanyId: 1,
        auth: AuthResult(
          accessToken: 't', accessExpires: DateTime(2030), refreshToken: 'r', userId: 1, fullName: 'م', username: 'u',
          role: 'SuperAdmin', companyIds: const [1], mustChangePassword: false, companies: const [],
        ),
      );
  @override
  Future<void> logout() async => state = const SessionState(loaded: true);
}

void main() {
  group('الطور', () {
    SystemStatusInfo st({bool? net, bool lock = false, bool m = false}) =>
        SystemStatusInfo(maintenance: m, lockdown: LockdownInfo(active: lock), networkBlocked: net);

    test('الممنوع بعنوانه طورٌ مستقلّ، و«لا يُعرف» يُبقي ما كان', () {
      expect(phaseOf(st(net: true)), SystemPhase.networkBlocked);
      expect(phaseOf(st(net: true, m: true)), SystemPhase.restoring);
      expect(phaseOf(st()), SystemPhase.ok);
      expect(phaseOf(st(), wasBlocked: true), SystemPhase.networkBlocked);
      expect(phaseOf(st(net: false), wasBlocked: true), SystemPhase.ok);
    });

    test('🔴 يحجب الداخل ولو سوبر أدمن، ولا يحجب شاشة الدخول', () {
      const v = SystemView(phase: SystemPhase.networkBlocked);
      expect(blocksUser(v, loggedIn: true, isSuperAdmin: true), isTrue);
      expect(blocksUser(v, loggedIn: false, isSuperAdmin: false), isFalse);
    });
  });

  testWidgets('الطبقة: العنوان ظاهر، والنموذج باقٍ، و«خروج» يعمل', (t) async {
    final form = TextEditingController(text: 'لم يُحفظ');
    addTearDown(form.dispose);
    await t.pumpWidget(ProviderScope(
      overrides: [
        sessionProvider.overrideWith(_Session.new),
        systemStatusProvider.overrideWith(
            () => _Status(const SystemView(phase: SystemPhase.networkBlocked, clientAddress: '9.9.9.9'))),
      ],
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        home: Scaffold(body: TextField(controller: form)),
        builder: (_, ch) => Directionality(textDirection: TextDirection.rtl, child: SystemShell(child: ch!)),
      ),
    ));
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(find.textContaining('9.9.9.9'), findsOneWidget);
    expect(form.text, 'لم يُحفظ');
    final cover = t.widget<Material>(find.descendant(of: find.byType(MaintenanceOverlay), matching: find.byType(Material)).first);
    expect(cover.color!.a, 1, reason: '🔐 لا يُرى ما خلفها');
    await t.tap(find.byKey(const Key('network-logout')));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(MaintenanceOverlay), findsNothing);
  });

  group('الشاشة', () {
    Future<_Api> pump(WidgetTester t, {double width = 1000, Map<String, dynamic>? lan}) async {
      t.view.physicalSize = Size(width, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final a = _Api()..lan = lan;
      await t.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(a)],
        child: const MaterialApp(home: Directionality(textDirection: TextDirection.rtl, child: NetworkAccessScreen())),
      ));
      await t.pumpAndSettle();
      return a;
    }

    testWidgets('🔴 «منع» يُحذّر: لا سوبر أدمن من أيّ مكان، ومحاولاتٌ بلا معالجة', (t) async {
      final a = await pump(t);
      await t.tap(find.byKey(const Key('mode-Enforce')));
      await t.pumpAndSettle();
      expect(find.textContaining('لا سوبر أدمن'), findsOneWidget);
      expect(find.textContaining('لم تُعالَج بعد: 2'), findsOneWidget);
      expect(a.saves, isEmpty, reason: 'لا شيء قبل التأكيد');
      await t.tap(find.byKey(const Key('confirm-enforce')));
      await t.pumpAndSettle();
      expect(a.saves.single, startsWith('Enforce|'));
    });

    testWidgets('السماح من المحاولات، والمجهول بلا زرّ', (t) async {
      final a = await pump(t);
      expect(find.text('اسمح لصاحبه من أيّ مكان'), findsOneWidget, reason: '7.7.7.7 مجهولُ الصاحب');
      await t.tap(find.text('اسمح لصاحبه من أيّ مكان'));
      await t.pumpAndSettle();
      expect(a.saves.last, 'Watch|5.6.7.0/24|ali');
      expect(find.byKey(const Key('del-user-ali')), findsOneWidget);
      await t.tap(find.byKey(const Key('del-user-ali')));
      await t.pumpAndSettle();
      expect(a.saves.last, 'Watch|5.6.7.0/24|');
    });

    testWidgets('إضافة عنواني، وفشلُ الخادم يُعرض ويُبقي ما كان', (t) async {
      final a = await pump(t);
      await t.tap(find.byKey(const Key('add-mine')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('entry-save')));
      await t.pumpAndSettle();
      expect(a.saves.last, 'Watch|5.6.7.0/24,9.9.9.9|');
      a.failWith = 'لن يُحفظ هذا';
      await t.tap(find.byKey(const Key('del-9.9.9.9')));
      await t.pumpAndSettle();
      expect(find.text('لن يُحفظ هذا'), findsOneWidget);
      expect(find.byKey(const Key('del-9.9.9.9')), findsOneWidget);
    });

    testWidgets('المكتب بعنوانه المتغيّر: يُشغَّل ويُعرض، ولا يُرسَل مع حفظٍ آخر (ADR-073)', (t) async {
      final a = await pump(t);
      expect(find.byKey(const Key('office-now')), findsNothing);
      await t.tap(find.byKey(const Key('auto-office')));
      await t.pumpAndSettle();
      expect(a.saves.last, 'Watch|5.6.7.0/24||office=true');
      expect(find.textContaining('5.6.7.8'), findsOneWidget);
      await t.tap(find.byKey(const Key('del-5.6.7.0/24')));
      await t.pumpAndSettle();
      expect(a.saves.last, 'Watch||', reason: 'حفظٌ لا يخصّه لا يُطفئه ولا يُشغّله');
      expect(find.byKey(const Key('office-now')), findsOneWidget);
    });

    testWidgets('الدخول المباشر: غائبٌ ما لم يُشغَّل · وسببُ الفشل ظاهر · والعنوان للراوتر', (t) async {
      await pump(t);
      expect(find.byKey(const Key('lan-state')), findsNothing);
      await pump(t, lan: {'port': 443, 'host': 'dms.example.test', 'addresses': ['192.168.1.10'], 'lastError': 'DNS problem'});
      await t.pumpWidget(const SizedBox());
      await pump(t, lan: {'port': 443, 'host': 'dms.example.test', 'addresses': ['192.168.1.10'], 'lastError': 'DNS problem'});
      expect(find.textContaining('لم تصدر بعد'), findsOneWidget);
      expect(find.textContaining('DNS problem'), findsOneWidget);
      expect(find.textContaining('192.168.1.10'), findsOneWidget);
    });

    testWidgets('لا فيضَ على الهاتف', (t) async {
      await pump(t, width: 320, lan: {'port': 443, 'host': 'dms.example.test', 'addresses': ['192.168.1.10'], 'expiresAt': '2027-03-01T00:00:00Z'});
      expect(t.takeException(), isNull);
    });
  });
}
