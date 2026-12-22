using System.Linq.Expressions;
using System.Reflection;
using Dms.Domain;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Query;
using Microsoft.EntityFrameworkCore.Query.SqlExpressions;

namespace Dms.Infrastructure.Persistence;

/// <summary>حقلٌ يُبحث فيه: نصٌّ أو تاريخ، ومفتاحُه هو ما ترسله الواجهة في <c>searchIn</c>.</summary>
/// <param name="Folded">العمود موحَّدٌ أصلاً عند الحفظ — فلا يُوحَّد ثانيةً أثناء البحث.</param>
public sealed record SearchField<T>(
    string Key, Expression<Func<T, string?>>? Text = null, Expression<Func<T, DateTime?>>? Date = null,
    bool Folded = false);

/// <summary>البحث النصّي الموحّد — <b>كلُّ شاشةٍ تناديه ولا تكتب <c>Contains</c> بنفسها</b> (ADR-067).</summary>
/// <remarks>
/// 🔑 <b>التوحيد داخل الاستعلام لا في عمودٍ محفوظ</b>: عمودٌ مرافقٌ لكل حقل يتقادم إن نُسي في مسار حفظٍ واحد،
/// ويحتاج تعبئةً بعد كل استعادة. والبحث بـ«يحتوي» يمسح الجدول في الحالتين فلا يخسر فهرساً.
/// <para>⚠️ <b>عدا النصوص الطويلة</b> (متن الصادر): قيس توحيدها أثناء البحث بـ15 ثانية على 50 ألف كتاب —
/// فتُحفظ موحَّدةً وتُعلَّم <see cref="SearchField{T}.Folded"/>.</para>
/// </remarks>
public static class TextSearch
{
    public const string All = "all";
    public const string Binary = "Latin1_General_100_BIN2";

    /// <summary>يُترجَم إلى SQL وحده — مرآةُ <see cref="ArabicSearch.Fold(string?)"/>.</summary>
    public static string? Fold(string? value)
        => throw new InvalidOperationException("TextSearch.Fold تعمل داخل استعلام القاعدة وحده.");

    private static readonly MethodInfo FoldMethod = typeof(TextSearch).GetMethod(nameof(Fold))!;
    private static readonly MethodInfo ContainsMethod = typeof(string).GetMethod(nameof(string.Contains), [typeof(string)])!;

    /// <summary>
    /// <c>TRANSLATE(x COLLATE …BIN2, من, إلى)</c> ثم حذفُ العلامة وطيُّ المسافات و<c>LOWER</c>.
    /// </summary>
    /// <remarks>
    /// ⚠️ <b>BIN2 إلزاميّ</b>: بترتيب القاعدة تُعامَل حروفٌ مختلفة كأنها واحدة أو تُتجاهل، فيبدّل TRANSLATE غيرَ ما نقصد.
    /// ⚠️ والمحذوفات تُحوَّل كلُّها إلى علامةٍ واحدة ثم تُحذف — بدل 28 استدعاء REPLACE.
    /// </remarks>
    internal static void Map(ModelBuilder b) =>
        b.HasDbFunction(FoldMethod).HasTranslation(args =>
        {
            var x = args[0];
            const char mark = '\u0001';
            SqlExpression Lit(string s) => new SqlFragmentExpression("N'" + s.Replace("'", "''") + "'");
            SqlExpression Fn(string name, params SqlExpression[] a) => new SqlFunctionExpression(
                name, a, nullable: true, a.Select((_, i) => i == 0), typeof(string), x.TypeMapping);

            var mapped = Fn("TRANSLATE", new CollateExpression(x, Binary),
                Lit(ArabicSearch.From + ArabicSearch.Removed),
                Lit(ArabicSearch.To + new string(mark, ArabicSearch.Removed.Length)));
            var clean = Fn("REPLACE", mapped, Lit(mark.ToString()), Lit(""));
            // طيُّ أيّ عددٍ من المسافات بثلاث خطوات: « » ⟵ « §»، ثم تُحذف «§ »، ثم «§» الباقية.
            const string s = "\u0002";
            var folded = Fn("REPLACE", Fn("REPLACE", Fn("REPLACE", clean, Lit(" "), Lit(" " + s)), Lit(s + " "), Lit("")), Lit(s), Lit(""));
            return Fn("LOWER", folded);
        });

    // قيمُ الكلمة تُقرأ من كائنٍ فتصير **معاملات** — لا ثوابت في نصّ الاستعلام (خطةُ تنفيذٍ واحدة لكل بحث).
    private sealed class Term { public string Text = ""; public DateTime? From; public DateTime? To; }

    /// <summary>كلُّ كلمةٍ مطلوبة، في أيّ حقلٍ من حقول <paramref name="searchIn"/>.</summary>
    /// <exception cref="ValidationException">حقلٌ لا وجود له في هذا القسم.</exception>
    public static IQueryable<T> SearchText<T>(
        this IQueryable<T> source, string? query, string? searchIn, params SearchField<T>[] fields)
    {
        var key = string.IsNullOrWhiteSpace(searchIn) ? All : searchIn.Trim().ToLowerInvariant();
        var chosen = key == All ? fields : fields.Where(f => f.Key == key).ToArray();
        if (chosen.Length == 0) throw new ValidationException("حقل البحث المطلوب غير متاح في هذا القسم.");

        foreach (var text in ArabicSearch.Terms(query))
        {
            var range = ArabicSearch.DateRange(text, allowYearOnly: key != All);
            var term = Expression.Constant(new Term { Text = text, From = range?.From, To = range?.To });
            var row = Expression.Parameter(typeof(T), "x");

            Expression? any = null;
            foreach (var f in chosen)
            {
                Expression? hit = null;
                if (f.Text is not null)
                    hit = Expression.Call(f.Folded ? Inline(f.Text, row) : Expression.Call(FoldMethod, Inline(f.Text, row)),
                        ContainsMethod, Expression.Field(term, nameof(Term.Text)));
                else if (f.Date is not null && range is not null)
                {
                    var d = Inline(f.Date, row);
                    hit = Expression.AndAlso(
                        Expression.GreaterThanOrEqual(d, Expression.Field(term, nameof(Term.From))),
                        Expression.LessThan(d, Expression.Field(term, nameof(Term.To))));
                }
                if (hit is not null) any = any is null ? hit : Expression.OrElse(any, hit);
            }
            // حقل التاريخ وحده وما كُتب ليس تاريخاً ⟵ لا نتيجة (لا تجاهلٌ للكلمة يُظهر كلَّ شيء).
            source = source.Where(Expression.Lambda<Func<T, bool>>(any ?? Expression.Constant(false), row));
        }
        return source;
    }

    private static Expression Inline(LambdaExpression e, ParameterExpression row)
        => new Swap(e.Parameters[0], row).Visit(e.Body);

    private sealed class Swap(ParameterExpression from, ParameterExpression to) : ExpressionVisitor
    {
        protected override Expression VisitParameter(ParameterExpression node) => node == from ? to : node;
    }
}
