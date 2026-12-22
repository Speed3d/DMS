using Dms.Domain.BookTables;

namespace Dms.Domain;

/// <summary>نصّ الكتاب الصادر خالصاً — المتن وخلايا جداوله — <b>للبحث وحده</b> (ADR-067).</summary>
public static class OutgoingBodyText
{
    /// <summary>ما يُحفظ في <c>BodySearch</c>. لا يعيد <c>null</c>: <c>null</c> في العمود تعني «لم يُعبَّأ بعد».</summary>
    public static string ForSearch(string? bodyHtml) => ArabicSearch.Fold(Extract(bodyHtml));

    /// <summary>النصّ كما كتبه صاحبه — للمقتطف المعروض.</summary>
    public static string Extract(string? bodyHtml)
    {
        if (string.IsNullOrEmpty(bodyHtml)) return "";
        var parts = new List<string> { BookTableCodec.PlainText(BookTableCodec.StripTables(bodyHtml)) };
        try
        {
            foreach (var table in BookTableCodec.ReadAll(bodyHtml))
                parts.AddRange(table.Rows.SelectMany(r => r.Cells).Where(c => c is not null)
                    .Select(c => BookTableCodec.PlainText(c!.Html)).Where(t => t.Length > 0));
        }
        // جدولٌ لا يُقرأ يمنعه التحقّق عند الحفظ؛ وكتابٌ قديمٌ فيه مثلُه لا يجوز أن يُسقط الإقلاع كلَّه.
        catch (ValidationException) { }
        return string.Join(' ', parts.Where(p => p.Length > 0));
    }
}
