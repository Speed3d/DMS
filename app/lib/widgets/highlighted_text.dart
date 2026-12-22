import 'package:flutter/material.dart';

import '../core/arabic_search.dart';

/// يحمل كلمة البحث إلى كل [HighlightedText] تحته — فلا تُمرَّر عبر كل خليةٍ وصفّ (ADR-067).
class SearchHighlight extends InheritedWidget {
  SearchHighlight({super.key, required String? query, this.searchIn, required super.child})
      : terms = searchTerms(query);

  final List<String> terms;

  /// الحقل المختار في «البحث في» — فلا يُلوَّن ما لم يُبحث فيه. و`null` = الكل.
  final String? searchIn;

  static List<String> termsFor(BuildContext context, String? field) {
    final s = context.dependOnInheritedWidgetOfExactType<SearchHighlight>();
    if (s == null || (s.searchIn != null && field != null && s.searchIn != field)) return const [];
    return s.terms;
  }

  @override
  bool updateShouldNotify(SearchHighlight old) =>
      searchIn != old.searchIn || terms.join('\n') != old.terms.join('\n');
}

/// نصٌّ تُلوَّن فيه كلمات البحث — وبلا بحثٍ هو `Text` عاديّ تماماً.
class HighlightedText extends StatelessWidget {
  const HighlightedText(this.text, {super.key, this.field, this.style, this.maxLines, this.overflow});

  final String text;

  /// مفتاح الحقل كما في `searchIn` — `null` يُلوَّن مع أيّ اختيار (المقتطف).
  final String? field;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  // ⚠️ لونا الخلفية والنصّ معاً: أصفرُ وحده تحت نصٍّ أبيض في الوضع الليلي لا يُقرأ (ADR-041).
  static const background = Color(0xFFFFE082);
  static const foreground = Color(0xFF1B1B1B);

  @override
  Widget build(BuildContext context) {
    final ranges = searchRanges(text, SearchHighlight.termsFor(context, field));
    if (ranges.isEmpty) return Text(text, style: style, maxLines: maxLines, overflow: overflow);

    final spans = <TextSpan>[];
    var at = 0;
    for (final r in ranges) {
      if (r.start > at) spans.add(TextSpan(text: text.substring(at, r.start)));
      spans.add(TextSpan(
          text: text.substring(r.start, r.end),
          style: const TextStyle(backgroundColor: background, color: foreground)));
      at = r.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(TextSpan(children: spans), style: style, maxLines: maxLines, overflow: overflow);
  }
}

/// سطرٌ يشرح لماذا ظهر الصفّ حين تكون الكلمة في حقلٍ لا تعرضه القائمة (المتن · الملاحظات).
class SearchMatchHint extends StatelessWidget {
  const SearchMatchHint(this.hint, {super.key});
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final h = hint;
    if (h == null || h.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: HighlightedText(h,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.7))),
    );
  }
}
