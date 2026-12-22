import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dms_app/core/api_client.dart';
import 'package:dms_app/core/session.dart';
import 'package:dms_app/models.dart';
import 'package:dms_app/screens/reports_numbering_tab.dart';

/// حرّاس تبويب الترقيم (ADR-070).
SessionState _s(String role, List<String> modules) => SessionState(
      loaded: true,
      activeCompanyId: 1,
      auth: AuthResult(
        accessToken: 't', accessExpires: DateTime(2030), refreshToken: 'r', userId: 1, fullName: 'م', username: 'u',
        role: role, companyIds: const [1], mustChangePassword: false,
        companies: [CompanyAccess(companyId: 1, modules: modules)],
      ),
    );

class _Session extends SessionNotifier {
  _Session(this._v);
  final SessionState _v;
  @override
  SessionState build() => _v;
}

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://test', token: () => null, companyId: () => 1);
  final calls = <String>[];
  bool empty = false;
  int total = 2;
  String title = 'عقد';

  @override
  Future<NumberingReport> numberingReport({required String kind, int? year, String show = 'Attention'}) async {
    calls.add('$kind/$year/$show');
    return NumberingReport.fromJson({
      'kind': kind, 'year': year ?? 2026, 'years': [2026, 2025], 'total': empty ? 0 : total,
      'summary': {'first': 1, 'last': 47, 'counter': 47, 'used': 40, 'gaps': 1234, 'deleted': 1, 'reused': 0, 'manual': 3},
      'rows': empty
          ? []
          : [
              {'type': 'Gap', 'number': 'من 00012 إلى 00018', 'status': 'فجوة', 'note': '7 أرقام بلا كتاب'},
              {
                'type': 'Deleted', 'number': 'DEN-2026-00020', 'status': 'محذوف', 'title': title, 'entityName': 'وزارة',
                'date': '2026-12-01T00:00:00', 'who': 'حذفه أحمد', 'at': '2026-12-22T09:00:00Z',
              },
            ],
    });
  }
}

void main() {
  test('🔐 مرآةُ الخادم: المدير فأعلى مع التقارير وقسم النوع', () {
    expect(_s('Manager', ['Reports', 'Outgoing']).numberingKinds, ['Outgoing']);
    expect(_s('Manager', ['Reports', 'Incoming', 'Outgoing']).numberingKinds, ['Outgoing', 'Incoming']);
    expect(_s('Manager', ['Outgoing']).canSeeNumberingReport, isFalse);
    expect(_s('Manager', ['Reports', 'Archive']).canSeeNumberingReport, isFalse);
    expect(_s('Employee', ['Reports', 'Outgoing', 'Incoming']).canSeeNumberingReport, isFalse);
    expect(_s('President', const []).numberingKinds, hasLength(2));
  });

  Future<_Api> pump(WidgetTester t, {double width = 1200, _Api? api, List<String> modules = const ['Reports', 'Outgoing', 'Incoming']}) async {
    t.view.physicalSize = Size(width, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final a = api ?? _Api();
    await t.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(a),
        sessionProvider.overrideWith(() => _Session(_s('Manager', modules))),
      ],
      child: const MaterialApp(
          home: Directionality(textDirection: TextDirection.rtl, child: Scaffold(body: NumberingReportTab()))),
    ));
    await t.pumpAndSettle();
    return a;
  }

  testWidgets('الملخّص والسطور والفلاتر تصل الخادم', (t) async {
    final api = await pump(t);
    expect(find.text('من 00012 إلى 00018'), findsOneWidget);
    expect(find.text('فجوات (1,234)'), findsOneWidget);
    expect(find.textContaining('حذفه أحمد'), findsOneWidget);
    await t.tap(find.byKey(const Key('show-Manual')));
    await t.pumpAndSettle();
    // 🔴 «اليدوي» للصادر وحده — والانتقال إلى الوارد لا يحمله معه.
    await t.tap(find.byKey(const Key('kind-Incoming')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('show-Manual')), findsNothing);
    expect(api.calls, ['Outgoing/null/Attention', 'Outgoing/null/Manual', 'Incoming/null/Attention']);
  });

  testWidgets('🔴 موضوعٌ طويل لا يُخرج الملاحظة من الشاشة', (t) async {
    await pump(t, api: _Api()..title = 'موضوعٌ طويل جداً ' * 30);
    final note = t.getRect(find.text('7 أرقام بلا كتاب'));
    expect(note.left, greaterThanOrEqualTo(0));
    expect(note.right, lessThanOrEqualTo(1200));
  });

  testWidgets('السليم يُقال صراحةً، والقصُّ يُعلَن', (t) async {
    await pump(t, api: _Api()..empty = true);
    expect(find.textContaining('الترقيم متّصل'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await pump(t, api: _Api()..total = 5000);
    expect(find.textContaining('أوّل 2 من 5,000'), findsOneWidget);
  });

  testWidgets('مَن يملك الوارد وحده يبدأ به، ولا فيضَ على الهاتف', (t) async {
    final api = await pump(t, width: 340, modules: ['Reports', 'Incoming']);
    expect(api.calls.single, startsWith('Incoming/'));
    expect(find.byKey(const Key('kind-Outgoing')), findsNothing);
    expect(t.takeException(), isNull);
  });
}
