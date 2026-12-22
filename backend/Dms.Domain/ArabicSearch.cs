using System.Text;
using System.Text.RegularExpressions;

namespace Dms.Domain;

/// <summary>
/// قواعد البحث العربي — <b>مصدرٌ واحد</b> لتوحيد الحروف في الخادم والقاعدة (ADR-067).
/// </summary>
/// <remarks>
/// 🔴 <b>البحث كان حرفياً</b>: «تامين» لا يجد «تأمين»، و«شركه» لا تجد «شركة»، و«25» لا تجد «٢٥».
/// <para>🔑 <b>جدولٌ واحد يقرؤه الثلاثة</b>: <see cref="Fold(string?)"/> هنا، و<c>TextSearch.Fold</c> في SQL
/// (يُبنى من <see cref="From"/>/<see cref="To"/>/<see cref="Removed"/> نفسها)، والواجهة للتظليل
/// (<c>arabic_search.dart</c>) — وأمثلةٌ مشتركة (<c>Fixtures/arabic-search-vectors.json</c>) تحرس تطابق الثلاثة.</para>
/// <para>⚠️ <b>للبحث وحده — لا يُحفظ الناتج ولا يُعرض</b>: النصّ يبقى كما كتبه صاحبه.</para>
/// </remarks>
public static partial class ArabicSearch
{
    /// <summary>الحرف في موضعٍ هنا يصير الحرفَ في الموضع نفسه من <see cref="To"/>.</summary>
    public const string From =
        "أإآٱةىؤئکی" + "٠١٢٣٤٥٦٧٨٩" + "۰۱۲۳۴۵۶۷۸۹" + "\u00A0\t\r\n";

    public const string To =
        "ااااهيويكي" + "0123456789" + "0123456789" + "    ";

    /// <summary>يُحذف: التشكيل · التطويل · علامات الاتجاه غير المرئية (تأتي مع النسخ من PDF وواتساب).</summary>
    public const string Removed =
        "\u064B\u064C\u064D\u064E\u064F\u0650\u0651\u0652\u0653\u0654\u0655\u0670\u0640"
        + "\u200B\u200C\u200D\u200E\u200F\u202A\u202B\u202C\u202D\u202E\u2066\u2067\u2068\u2069\uFEFF";

    public const int MaxQueryLength = 200;
    public const int MaxTerms = 8;

    private static char Map(char c)
    {
        var i = From.IndexOf(c);
        return i >= 0 ? To[i] : char.ToLowerInvariant(c);
    }

    /// <summary>النصّ موحَّداً للمقارنة.</summary>
    public static string Fold(string? text) => FoldWithMap(text).Folded;

    /// <summary>ومعه موضعُ كلِّ حرفٍ في النصّ <b>الأصليّ</b> — ليُقتطع منه لا من الموحَّد.</summary>
    private static (string Folded, List<int> Map) FoldWithMap(string? text)
    {
        var sb = new StringBuilder(); var map = new List<int>();
        for (var i = 0; i < (text?.Length ?? 0); i++)
        {
            if (Removed.Contains(text![i])) continue;
            var c = Map(text[i]);
            if (c == ' ' && (sb.Length == 0 || sb[^1] == ' ')) continue;
            sb.Append(c); map.Add(i);
        }
        if (sb.Length > 0 && sb[^1] == ' ') { sb.Length--; map.RemoveAt(map.Count - 1); }
        return (sb.ToString(), map);
    }

    [GeneratedRegex("\"(?<p>[^\"]*)\"|(?<w>[^\\s\"]+)")]
    private static partial Regex Tokens();

    /// <summary>كلمات البحث: كلُّها مطلوبة بأيّ ترتيب، وما بين علامتَي تنصيص عبارةٌ واحدة.</summary>
    public static IReadOnlyList<string> Terms(string? query)
    {
        if (string.IsNullOrWhiteSpace(query)) return [];
        var q = query.Length > MaxQueryLength ? query[..MaxQueryLength] : query;
        foreach (var quote in "“”„«»") q = q.Replace(quote, '"');
        return Tokens().Matches(q)
            .Select(m => Fold(m.Groups["p"].Success ? m.Groups["p"].Value : m.Groups["w"].Value))
            .Where(t => t.Length > 0).Distinct().Take(MaxTerms).ToList();
    }

    [GeneratedRegex(@"^(?:(?<y>\d{4})(?:[/\-.](?<m>\d{1,2})(?:[/\-.](?<d>\d{1,2}))?)?|(?:(?<d>\d{1,2})[/\-.])?(?<m>\d{1,2})[/\-.](?<y>\d{4}))$")]
    private static partial Regex DateShape();

    /// <summary>
    /// يقرأ كلمةً تاريخاً: يومٌ (2026/11/24 أو 24/11/2026) · شهر (2026/11) · سنة — ويعيد المدى [من، إلى).
    /// </summary>
    public static (DateTime From, DateTime To)? DateRange(string term, bool allowYearOnly)
    {
        var m = DateShape().Match(term);
        if (!m.Success) return null;
        var y = int.Parse(m.Groups["y"].Value);
        if (y is < 1900 or > 2200) return null;
        // السنة وحدها في «الكل» تطابق كلَّ شيءٍ تقريباً — فلا تُعدّ تاريخاً إلا حين يُطلب حقل التاريخ.
        if (!m.Groups["m"].Success) return allowYearOnly ? (new(y, 1, 1), new(y + 1, 1, 1)) : null;
        var mo = int.Parse(m.Groups["m"].Value);
        if (mo is < 1 or > 12) return null;
        if (!m.Groups["d"].Success) { var a = new DateTime(y, mo, 1); return (a, a.AddMonths(1)); }
        var d = int.Parse(m.Groups["d"].Value);
        if (d < 1 || d > DateTime.DaysInMonth(y, mo)) return null;
        var day = new DateTime(y, mo, d);
        return (day, day.AddDays(1));
    }

    /// <summary>
    /// حين يكون سببُ الظهور في حقلٍ <b>لا تعرضه القائمة</b> (متن الكتاب · الملاحظات): مقتطفٌ منه حول الكلمة.
    /// </summary>
    /// <remarks>بلاه يظهر كتابٌ لا أثر فيه لما كُتب، فيظنّ المستخدم أن البحث أخطأ.</remarks>
    public static string? Hint(
        IReadOnlyList<string> terms, IEnumerable<string?> shown, params (string Label, string? Text)[] hidden)
    {
        var visible = shown.Select(Fold).ToList();
        var missing = terms.Where(t => !visible.Any(v => v.Contains(t, StringComparison.Ordinal))).ToList();
        if (missing.Count == 0) return null;
        foreach (var (label, text) in hidden)
        {
            var (folded, map) = FoldWithMap(text);
            foreach (var t in missing)
            {
                var at = folded.IndexOf(t, StringComparison.Ordinal);
                if (at < 0) continue;
                const int around = 40;
                var from = Math.Max(0, at - around); var to = Math.Min(folded.Length, at + t.Length + around);
                while (from > 0 && folded[from - 1] != ' ' && at - from < around + 15) from--;
                while (to < folded.Length && folded[to] != ' ' && to - at < t.Length + around + 15) to++;
                var cut = text![map[from]..(map[to - 1] + 1)].ReplaceLineEndings(" ").Trim();
                return $"{label}: {(from > 0 ? "…" : "")}{cut}{(to < folded.Length ? "…" : "")}";
            }
        }
        return null;
    }
}
