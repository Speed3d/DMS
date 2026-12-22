import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 🔴 الواجهة تعمل من شبكة المكتب بلا إنترنت (ADR-073): خطٌّ غير مضمَّن يُجلب من خوادم Google، وبدونها يظهر مربّعاتٍ فارغة.
/// (كان عنوان شاشة الدخول وأرقام الكتب كذلك — لا يظهر على جهازٍ متّصل.)
void main() {
  test('كلُّ خطٍّ مطلوبٍ باسمه مضمَّن أو معه بديلٌ مضمَّن', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- family: Cairo'));
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final (i, line) in f.readAsLinesSync().indexed) {
        final m = RegExp("fontFamily: '([^']+)'").firstMatch(line);
        if (m == null || m[1] == 'Cairo' || line.contains('fontFamilyFallback')) continue;
        // خطوط الورقة تُحمَّل من أصول التطبيق عند فتح المحرّر (`paper_fonts.dart`).
        if (line.contains("?? 'Amiri'")) continue;
        bad.add('${f.path}:${i + 1} ${m[1]}');
      }
    }
    expect(bad, isEmpty);
  });

  test('لا علامات Markdown في النصوص — تظهر للمستخدم نجوماً', () {
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final (i, line) in f.readAsLinesSync().indexed) {
        if (line.trimLeft().startsWith('//')) continue;
        if (RegExp(r'''['"][^'"/]*\*\*''').hasMatch(line.split(' //').first)) bad.add('${f.path}:${i + 1}');
      }
    }
    expect(bad, isEmpty);
  });
}
