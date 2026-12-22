import 'dart:convert';
import 'dart:io';

import 'package:dms_app/core/arabic_search.dart';
import 'package:dms_app/widgets/highlighted_text.dart';
import 'package:dms_app/widgets/search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// حرّاس البحث العربي في الواجهة (ADR-067) — **بالأمثلة نفسها** التي يقرؤها اختبار الخادم وSQL.
void main() {
  final vectors = jsonDecode(File('../backend/Dms.Tests/Fixtures/arabic-search-vectors.json').readAsStringSync())
      as Map<String, dynamic>;

  test('التوحيد كالخادم', () {
    for (final v in vectors['fold'] as List) {
      expect(foldArabic(v[0]), v[1], reason: '«${v[0]}»');
    }
  });

  test('الكلمات كالخادم', () {
    for (final v in vectors['terms'] as List) {
      expect(searchTerms(v[0]), v[1], reason: '«${v[0]}»');
    }
  });

  test('التلوين يقع على الأصل بتشكيله', () {
    for (final v in vectors['highlight'] as List) {
      final text = v[0] as String;
      expect([for (final r in searchRanges(text, searchTerms(v[1]))) text.substring(r.start, r.end)], v[2],
          reason: '«$text» ← «${v[1]}»');
    }
  });

  // 🔴 جدولُ حروفٍ في ملفين: حرفٌ يُضاف في الخادم وحده يُظهر نتائج بلا تلوين.
  test('جدول الحروف مطابقٌ لجدول الخادم حرفاً بحرف', () {
    final cs = File('../backend/Dms.Domain/ArabicSearch.cs').readAsStringSync();
    String constant(String name) {
      final block = cs.split('string $name =')[1].split(';').first;
      return RegExp('"([^"]*)"')
          .allMatches(block)
          .map((m) => m[1]!)
          .join()
          .replaceAllMapped(RegExp(r'\\u([0-9A-F]{4})'), (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)))
          .replaceAll(r'\t', '\t')
          .replaceAll(r'\r', '\r')
          .replaceAll(r'\n', '\n');
    }

    expect(kSearchFrom, constant('From'));
    expect(kSearchTo, constant('To'));
    expect(kSearchRemoved, constant('Removed'));
    expect(kSearchFrom.length, kSearchTo.length);
  });

  test('البحث في القوائم المحمَّلة: كلُّ الكلمات', () {
    expect(matchesSearch('شركه تامين', ['شركة التأمين']), isTrue);
    expect(matchesSearch('شركه نقل', ['شركة التأمين']), isFalse);
    expect(matchesSearch('  ', ['أيّ شيء']), isTrue);
  });

  test('حقول «البحث في» كلُّها يعرفها الخادم', () {
    final out = File('../backend/Dms.Api/Controllers/OutgoingController.cs').readAsStringSync();
    final inc = File('../backend/Dms.Api/Controllers/IncomingController.cs').readAsStringSync();
    final arc = File('../backend/Dms.Infrastructure/Archive/ArchiveService.cs').readAsStringSync();
    void check(Map<String, String> fields, String src) {
      for (final k in fields.keys) {
        expect(src.contains('new("$k",'), isTrue, reason: k);
      }
    }

    check(kOutgoingSearchFields, out);
    check(kIncomingSearchFields, inc);
    check(kArchiveSearchFields, arc);
  });

  Widget host(Widget child, {Brightness b = Brightness.light}) => MaterialApp(
      theme: ThemeData(brightness: b),
      home: Directionality(textDirection: TextDirection.rtl, child: Scaffold(body: child)));

  List<String> painted(WidgetTester t, Finder f) {
    final out = <String>[];
    t.widget<RichText>(find.descendant(of: f, matching: find.byType(RichText))).text.visitChildren((s) {
      if (s is TextSpan && s.style?.backgroundColor == HighlightedText.background) out.add(s.text ?? '');
      return true;
    });
    return out;
  }

  testWidgets('الكلمة تُلوَّن، والنصّ كاملاً كما هو', (t) async {
    await t.pumpWidget(host(SearchHighlight(
        query: 'تامين', child: const HighlightedText('عقد تأمين الشركة', field: 'subject'))));
    expect(painted(t, find.byType(HighlightedText)), ['تأمين']);
    expect(find.text('عقد تأمين الشركة', findRichText: true), findsOneWidget);
  });

  testWidgets('ما لم يُبحث فيه لا يُلوَّن', (t) async {
    await t.pumpWidget(host(SearchHighlight(
        query: 'تأمين', searchIn: 'entity', child: const HighlightedText('عقد تأمين', field: 'subject'))));
    expect(painted(t, find.byType(HighlightedText)), isEmpty);
  });

  testWidgets('المقتطف يظهر حين يوجد وحده', (t) async {
    await t.pumpWidget(host(SearchHighlight(
        query: 'مضخه',
        searchIn: 'body',
        child: const Column(children: [SearchMatchHint(null), SearchMatchHint('المتن: …مضخّة غاطسة…')]))));
    expect(find.byType(HighlightedText), findsOneWidget);
    expect(painted(t, find.byType(HighlightedText)), ['مضخّة']);
  });

  testWidgets('«البحث في»: الاختيار يُبلَّغ، و«الكل» يعيده null، والمكتوب يُرسَل معه', (t) async {
    final picked = <String?>[];
    final sent = <String>[];
    String? field;
    await t.pumpWidget(host(StatefulBuilder(
        builder: (_, set) => DebouncedSearchField(
            hintText: 'ابحث',
            fields: kOutgoingSearchFields,
            searchIn: field,
            onSearchInChanged: (v) => set(() {
                  field = v;
                  picked.add(v);
                }),
            onChanged: sent.add))));
    await t.enterText(find.byType(TextField), 'تامين');
    await t.tap(find.byKey(const Key('search-in')));
    await t.pumpAndSettle();
    await t.tap(find.text('متن الكتاب').last);
    await t.pumpAndSettle();
    expect(sent, ['تامين']);
    expect(picked, ['body']);
    await t.tap(find.byKey(const Key('search-in')));
    await t.pumpAndSettle();
    await t.tap(find.text('الكل').last);
    await t.pumpAndSettle();
    expect(picked, ['body', null]);
  });

  testWidgets('العودة إلى قائمةٍ مفلترة: الحقل يعرض بحثها، ومسحُه يُبلَّغ', (t) async {
    final sent = <String>[];
    await t.pumpWidget(host(DebouncedSearchField(hintText: 'ابحث', initialText: 'تامين', onChanged: sent.add)));
    expect(find.text('تامين'), findsOneWidget);
    await t.tap(find.byTooltip('مسح البحث'));
    await t.pump();
    expect(sent, ['']);
  });

  testWidgets('الحقل لا يفيض على الهاتف ولو باختيارٍ طويل', (t) async {
    for (final w in [300.0, 360.0]) {
      t.view.physicalSize = Size(w, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host(DebouncedSearchField(
          hintText: 'ابحث بالرقم أو الموضوع أو الجهة أو نصّ الكتاب...',
          fields: kOutgoingSearchFields,
          searchIn: 'body',
          onSearchInChanged: (_) {},
          onChanged: (_) {})));
      await t.enterText(find.byType(TextField), 'نصٌّ طويلٌ جداً للبحث في متن الكتاب كلّه');
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull, reason: 'عرض $w');
    }
  });
}
