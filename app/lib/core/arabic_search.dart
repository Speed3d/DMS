/// قواعد البحث العربي في الواجهة — **للتظليل وللقوائم المحمَّلة كلِّها** (ADR-067).
///
/// 🔴 **مرآةُ `Dms.Domain/ArabicSearch.cs` حرفاً بحرف**، والبحث نفسه في الخادم. لو اختلفتا ظهر كتابٌ في
/// النتائج بلا كلمةٍ ملوَّنة. والأمثلة المشتركة (`arabic-search-vectors.json`) وجدولُ الحروف يحرسهما اختبار.
library;

const kSearchFrom = 'أإآٱةىؤئکی' '٠١٢٣٤٥٦٧٨٩' '۰۱۲۳۴۵۶۷۸۹' '\u00A0\t\r\n';
const kSearchTo = 'ااااهيويكي' '0123456789' '0123456789' '    ';
const kSearchRemoved =
    '\u064B\u064C\u064D\u064E\u064F\u0650\u0651\u0652\u0653\u0654\u0655\u0670\u0640'
    '\u200B\u200C\u200D\u200E\u200F\u202A\u202B\u202C\u202D\u202E\u2066\u2067\u2068\u2069\uFEFF';

/// النصّ موحَّداً، ومعه موضعُ كل حرفٍ في **الأصل** — فالتلوين يقع على ما كتبه صاحبه بتشكيله.
({String text, List<int> map}) _foldWithMap(String? source) {
  final out = StringBuffer();
  final map = <int>[];
  var last = '';
  final s = source ?? '';
  for (var i = 0; i < s.length; i++) {
    final raw = s[i];
    if (kSearchRemoved.contains(raw)) continue;
    final at = kSearchFrom.indexOf(raw);
    var c = at >= 0 ? kSearchTo[at] : raw.toLowerCase();
    if (c.length != 1) c = raw; // حرفٌ يتمدّد عند التصغير يُزيح الخريطة
    if (c == ' ' && (map.isEmpty || last == ' ')) continue;
    out.write(c);
    map.add(i);
    last = c;
  }
  var text = out.toString();
  if (text.endsWith(' ')) {
    text = text.substring(0, text.length - 1);
    map.removeLast();
  }
  return (text: text, map: map);
}

String foldArabic(String? text) => _foldWithMap(text).text;

final _tokens = RegExp(r'"([^"]*)"|([^\s"]+)');

/// كلمات البحث: كلُّها مطلوبة بأيّ ترتيب، وما بين علامتَي تنصيص عبارةٌ واحدة.
List<String> searchTerms(String? query) {
  if (query == null || query.trim().isEmpty) return const [];
  var q = query.length > 200 ? query.substring(0, 200) : query;
  q = q.replaceAll(RegExp('[“”„«»]'), '"');
  final out = <String>[];
  for (final m in _tokens.allMatches(q)) {
    final t = foldArabic(m[1] ?? m[2]);
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
    if (out.length == 8) break;
  }
  return out;
}

/// هل تحوي هذه النصوص كلَّ كلمات البحث؟ — للقوائم المحمَّلة كاملةً (الجهات).
bool matchesSearch(String query, Iterable<String?> texts) {
  final folded = texts.map(foldArabic).toList();
  return searchTerms(query).every((t) => folded.any((f) => f.contains(t)));
}

/// مواضع كلمات البحث في النصّ **الأصليّ** [بداية، نهاية) مرتّبةً بلا تداخل.
List<({int start, int end})> searchRanges(String text, List<String> terms) {
  if (terms.isEmpty || text.isEmpty) return const [];
  final f = _foldWithMap(text);
  final hits = <({int start, int end})>[];
  for (final t in terms) {
    for (var i = f.text.indexOf(t); i >= 0; i = f.text.indexOf(t, i + t.length)) {
      var end = f.map[i + t.length - 1] + 1;
      // التشكيل بعد آخر حرفٍ منه — وإلا انفصلت الحركة عن حرفها في الرسم.
      while (end < text.length && kSearchRemoved.contains(text[end])) {
        end++;
      }
      hits.add((start: f.map[i], end: end));
    }
  }
  hits.sort((a, b) => a.start.compareTo(b.start));
  final merged = <({int start, int end})>[];
  for (final h in hits) {
    if (merged.isNotEmpty && h.start <= merged.last.end) {
      final p = merged.removeLast();
      merged.add((start: p.start, end: h.end > p.end ? h.end : p.end));
    } else {
      merged.add(h);
    }
  }
  return merged;
}

/// حقول «البحث في» — المفاتيح يعرفها الخادم (`searchIn`)، و`null` = الكل.
const kOutgoingSearchFields = {
  'number': 'الرقم', 'subject': 'الموضوع', 'entity': 'الجهة', 'date': 'التاريخ', 'body': 'متن الكتاب',
};
const kIncomingSearchFields = {
  'number': 'الرقم', 'subject': 'الموضوع', 'entity': 'الجهة', 'date': 'التاريخ', 'notes': 'الملاحظات',
};
const kArchiveSearchFields = {
  'number': 'الرقم', 'subject': 'العنوان', 'entity': 'الجهة', 'date': 'التاريخ', 'notes': 'الملاحظات',
};
