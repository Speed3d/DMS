import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dms_app/core/api_client.dart';
import 'package:dms_app/core/session.dart';
import 'package:dms_app/models.dart';
import 'package:dms_app/screens/recycle_bin_screen.dart';

/// حرّاس سلة المحذوفات (ADR-068).
class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://test', token: () => null, companyId: () => 1);
  final calls = <String>[];
  String? failWith;
  int total = 2;

  @override
  Future<RecyclePage> recycleBin({String? kind, String? search}) async {
    calls.add('list:$kind:${search ?? ''}');
    return RecyclePage.fromJson({
      'kind': kind ?? 'Outgoing',
      'counts': [
        {'kind': 'Outgoing', 'count': 2},
        {'kind': 'Incoming', 'count': 0},
      ],
      'total': kind == 'Incoming' ? 0 : total,
      'items': kind == 'Incoming'
          ? []
          : [
              {
                'kind': 'Outgoing', 'id': 5, 'number': 'DEN-2026-00012', 'title': 'عقد تأمين', 'entityName': 'وزارة النقل',
                'deletedAt': '2026-12-22T09:00:00Z', 'deletedBy': 'أحمد', 'note': 'الرقم أخذه كتابٌ آخر', 'blocked': null,
              },
              {
                'kind': 'Outgoing', 'id': 6, 'number': null, 'title': 'ممنوع', 'entityName': null,
                'deletedAt': '2026-12-22T09:00:00Z', 'deletedBy': '—', 'note': null, 'blocked': 'يستعيده السوبر أدمن وحده.',
              },
            ],
    });
  }

  @override
  Future<String> restoreDeleted(String kind, int id, String reason) async {
    calls.add('restore:$kind:$id:$reason');
    if (failWith != null) throw ApiException(409, failWith!);
    return 'عاد الكتاب مسودّةً بلا رقم.';
  }
}

void main() {
  Future<_Api> pump(WidgetTester t, {double width = 1000, _Api? api}) async {
    t.view.physicalSize = Size(width, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final a = api ?? _Api();
    await t.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(a)],
      child: const MaterialApp(
          home: Directionality(textDirection: TextDirection.rtl, child: Scaffold(body: RecycleBinScreen()))),
    ));
    await t.pumpAndSettle();
    return a;
  }

  test('🔐 مَن يرى البند — مرآةُ الخادم', () {
    expect(canSeeRecycleBin(true, ['Outgoing']), isTrue);
    expect(canSeeRecycleBin(true, ['Tasks']), isTrue);
    expect(canSeeRecycleBin(false, ['Outgoing']), isFalse, reason: 'الموظف 403 في الخادم');
    expect(canSeeRecycleBin(true, ['Reports', 'Users']), isFalse, reason: 'لا قسمَ له سلة');
  });

  testWidgets('التنبيه يظهر قبل الاستعادة، والممنوع بلا زرّ وبسببه', (t) async {
    await pump(t);
    expect(find.text('الرقم أخذه كتابٌ آخر'), findsOneWidget);
    expect(find.byKey(const Key('restore-Outgoing-5')), findsOneWidget);
    expect(find.byKey(const Key('restore-Outgoing-6')), findsNothing);
    expect(find.text('يستعيده السوبر أدمن وحده.'), findsOneWidget);
  });

  testWidgets('🔴 لا استعادة بلا سبب، والتنبيه يُعاد في الحوار، ثم تُحدَّث القائمة', (t) async {
    final api = await pump(t);
    await t.tap(find.byKey(const Key('restore-Outgoing-5')));
    await t.pumpAndSettle();
    expect(find.text('الرقم أخذه كتابٌ آخر'), findsNWidgets(2));
    FilledButton confirm() => t.widget<FilledButton>(find.byKey(const Key('restore-confirm')));
    expect(confirm().onPressed, isNull);
    await t.enterText(find.byKey(const Key('restore-reason')), '  ab ');
    await t.pump();
    expect(confirm().onPressed, isNull);
    await t.enterText(find.byKey(const Key('restore-reason')), ' حُذف خطأً ');
    await t.pump();
    await t.tap(find.byKey(const Key('restore-confirm')));
    await t.pumpAndSettle();
    expect(api.calls, ['list:null:', 'restore:Outgoing:5:حُذف خطأً', 'list:null:']);
    expect(find.text('عاد الكتاب مسودّةً بلا رقم.'), findsOneWidget);
  });

  testWidgets('فشلُ الخادم يُعرض بنصّه وتُحدَّث القائمة', (t) async {
    final api = await pump(t, api: _Api()..failWith = 'استعاد غيرُك هذا الكتاب للتوّ.');
    await t.tap(find.byKey(const Key('restore-Outgoing-5')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('restore-reason')), 'سبب كافٍ');
    await t.pump();
    await t.tap(find.byKey(const Key('restore-confirm')));
    await t.pumpAndSettle();
    expect(find.text('استعاد غيرُك هذا الكتاب للتوّ.'), findsOneWidget);
    expect(api.calls.last, 'list:null:');
  });

  testWidgets('التبديل بين الأقسام والقسم الفارغ', (t) async {
    final api = await pump(t);
    await t.tap(find.byKey(const Key('bin-Incoming')));
    await t.pumpAndSettle();
    expect(api.calls.last, 'list:Incoming:');
    expect(find.text('لا شيء محذوف في هذا القسم.'), findsOneWidget);
  });

  testWidgets('ما لا يُعرض يُعلَن بالعدد', (t) async {
    await pump(t, api: _Api()..total = 340);
    expect(find.textContaining('أحدث 2 من 340'), findsOneWidget);
  });

  testWidgets('لا فيضَ على الهاتف', (t) async {
    for (final w in [320.0, 375.0, 600.0]) {
      await pump(t, width: w);
      expect(t.takeException(), isNull, reason: 'عرض $w');
    }
  });
}
