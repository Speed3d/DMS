using System.Text.Json;
using Dms.Domain;

namespace Dms.Tests;

/// <summary>حرّاس البحث العربي (ADR-067). ومطابقةُ SQL لهذه القواعد حرفاً حرفاً في <c>search-e2e</c>.</summary>
public class ArabicSearchTests
{
    private static JsonElement Vectors()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Dms.Tests", "Fixtures", "arabic-search-vectors.json"))) dir = dir.Parent;
        return JsonDocument.Parse(File.ReadAllText(Path.Combine(dir!.FullName, "Dms.Tests", "Fixtures", "arabic-search-vectors.json"))).RootElement;
    }

    [Fact]
    public void Fold_MatchesSharedVectors()
        => Assert.All(Vectors().GetProperty("fold").EnumerateArray(), v => Assert.Equal(v[1].GetString(), ArabicSearch.Fold(v[0].GetString())));

    [Fact]
    public void Terms_MatchSharedVectors()
        => Assert.All(Vectors().GetProperty("terms").EnumerateArray(), v =>
            Assert.Equal(v[1].EnumerateArray().Select(x => x.GetString()), ArabicSearch.Terms(v[0].GetString())));

    // 🔴 متون الكتب محفوظةٌ **بهذا الجدول** (BodySearch): مَن يغيّره يُخرج الكتب القديمة من البحث صامتةً.
    //    غيّرتَه عمداً؟ أضِف مهاجرةً: UPDATE OutgoingBooks SET BodySearch = NULL — فيعيد الإقلاع تعبئتها — ثم حدّث الرقم.
    [Fact]
    public void ChangingTheMap_NeedsARefillMigration()
        => Assert.Equal("CB4520D445CA", Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(
            System.Text.Encoding.UTF8.GetBytes(ArabicSearch.From + "|" + ArabicSearch.To + "|" + ArabicSearch.Removed)))[..12]);

    // TRANSLATE يرفض قائمتين مختلفتَي الطول — فيسقط **كلُّ بحثٍ في النظام** بخطأ خادم.
    [Fact]
    public void Map_IsOneToOne_WithoutRepeats()
    {
        Assert.Equal(ArabicSearch.From.Length, ArabicSearch.To.Length);
        var all = ArabicSearch.From + ArabicSearch.Removed;
        Assert.Equal(all.Length, all.Distinct().Count());
        Assert.DoesNotContain(ArabicSearch.To, c => ArabicSearch.From.Contains(c) || ArabicSearch.Removed.Contains(c));
    }

    [Fact]
    public void Terms_AreCapped()
    {
        Assert.Equal(ArabicSearch.MaxTerms, ArabicSearch.Terms(string.Join(' ', Enumerable.Range(1, 30).Select(i => $"ك{i}"))).Count);
        Assert.True(ArabicSearch.Terms(new string('م', 5000))[0].Length <= ArabicSearch.MaxQueryLength);
    }

    [Theory]
    [InlineData("2026/11/24", "2026-11-24", "2026-11-25")]
    [InlineData("24/11/2026", "2026-11-24", "2026-11-25")]
    [InlineData("24-11-2026", "2026-11-24", "2026-11-25")]
    [InlineData("2026/11", "2026-11-01", "2026-12-01")]
    [InlineData("12/2026", "2026-12-01", "2027-01-01")]
    [InlineData("2026", "2026-01-01", "2027-01-01")]
    public void DateRange_Reads(string t, string from, string to)
        => Assert.Equal((DateTime.Parse(from), DateTime.Parse(to)), ArabicSearch.DateRange(t, true));

    [Theory]
    [InlineData("2026/02/31")] [InlineData("2026/13")] [InlineData("0026/11")] [InlineData("den-2026-00012")] [InlineData("2026-00012")] [InlineData("كتاب")]
    public void DateRange_RejectsWhatIsNotADate(string t) => Assert.Null(ArabicSearch.DateRange(t, true));

    [Fact]
    public void YearAlone_IsNotADate_WhenSearchingEverything() => Assert.Null(ArabicSearch.DateRange("2026", false));

    [Fact]
    public void Hint_QuotesTheOriginal_OnlyWhenNotVisible()
    {
        var body = string.Concat(Enumerable.Repeat("حشوٌ طويل ", 30)) + "تَجْهِيز المضخّات الغاطسة " + string.Concat(Enumerable.Repeat("بعدها كلام ", 30));
        var hint = ArabicSearch.Hint(["المضخات"], ["DEN-1", "موضوع"], ("المتن", body));
        Assert.StartsWith("المتن: …", hint);
        Assert.Contains("المضخّات الغاطسة", hint);          // الأصل بتشكيله لا الموحَّد
        Assert.True(hint!.Length < 180);
        Assert.Null(ArabicSearch.Hint(["موضوع"], ["موضوع"], ("المتن", body)));
        Assert.Null(ArabicSearch.Hint(["غائب"], ["موضوع"], ("المتن", body), ("م", null)));
    }

    [Fact]
    public void BodyForSearch_IsFolded() => Assert.Equal("التجهيزات وصلت", OutgoingBodyText.ForSearch("<p>التَّجْهِيزات وَصَلت</p>"));

    [Fact]
    public void BodyText_HasTextAndTableCells_NotMarkup()
    {
        var text = OutgoingBodyText.Extract("<p>تحية&nbsp;طيبة</p><p><strong>وبعد</strong></p>" + T.Tag(T.Table(2, 1, T.R(T.C("المادة"), T.C("مضخة"))))
            + "<ol><li>أولاً</li><li>ثانياً</li></ol>");
        foreach (var w in new[] { "تحية", "طيبة", "وبعد", "مضخة", "أولاً ثانياً" }) Assert.Contains(w, text);
        Assert.DoesNotContain("<", text); Assert.DoesNotContain("data-dms", text); Assert.DoesNotContain("طيبةوبعد", text);
        Assert.Equal("", OutgoingBodyText.Extract(null));
        Assert.Equal("نص", OutgoingBodyText.Extract("<p>نص</p><div data-dms-table=\"{مكسور\"></div>"));
    }
}
