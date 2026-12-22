namespace Dms.Domain;

/// <summary>أيُّ سجلٍّ يُدقَّق ترقيمُه (ADR-070).</summary>
public enum NumberingKind { Outgoing, Incoming }

/// <summary>ما يُعرض من التقرير. <see cref="Attention"/> = كلُّ ما يحتاج تفسيراً.</summary>
public enum NumberingShow { Attention, Gaps, Deleted, Reused, Manual, All }

/// <summary>علاقة كتابٍ برقم.</summary>
public enum SerialHolderState
{
    /// <summary>يحمله الآن.</summary>
    Live,
    /// <summary>في سلة المحذوفات بهذا الرقم.</summary>
    Deleted,
    /// <summary>اعتُمد به يوماً ثم فقده — استُعيد مسودّةً لأن غيره أخذ الرقم (ADR-068).</summary>
    Former,
}

public enum NumberingLineType { Used, Gap, Deleted, Former }

public sealed record SerialHolder(int Serial, int BookId, SerialHolderState State, bool Manual = false);

/// <param name="To">يساوي <paramref name="From"/> إلا في فجوةٍ متتالية.</param>
/// <param name="Reused">رقمٌ له حاملٌ حيّ <b>وحاملٌ سابق</b>.</param>
public sealed record NumberingLine(int From, int To, NumberingLineType Type, SerialHolder? Holder, bool Reused)
{
    public int Count => To - From + 1;
}

/// <summary>الأعداد <b>بالأرقام لا بالسطور</b> — رقمٌ حمله ثلاثةُ كتبٍ يُعدّ مرّة.</summary>
/// <param name="First">أوّل رقمٍ حيّ.</param>
/// <param name="Last">آخر رقمٍ حيّ — وقد يكون دون العدّاد.</param>
public sealed record NumberingSummary(
    int? First, int? Last, int Counter, int Used, int Gaps, int Deleted, int Reused, int Manual);

/// <summary>
/// تدقيق الترقيم (ADR-070): يفسّر كلَّ رقمٍ من 1 إلى آخر ما أُعطي — مستعملٌ أو محذوفٌ أو فجوة.
/// </summary>
/// <remarks>
/// 🔴 <b>يُحسب من الحاملين لا بالمرور على الأرقام</b>: تسلسلٌ يدويّ بخمسة ملايين كان سيولّد خمسة ملايين سطر —
/// والفجوة المتتالية سطرٌ واحد مهما اتّسعت.
/// </remarks>
public static class NumberingAudit
{
    /// <summary>أقصى ما يُعرض على الشاشة — وما زاد يُعلَن، والملفّان يحملانه كلَّه.</summary>
    public const int ScreenRows = 1000;

    public static (NumberingSummary Summary, List<NumberingLine> Lines) Build(
        IEnumerable<SerialHolder> holders, int counter)
    {
        var groups = holders.Where(h => h.Serial > 0).GroupBy(h => h.Serial).OrderBy(g => g.Key).ToList();
        var lastLive = groups.Where(g => g.Any(h => h.State == SerialHolderState.Live)).Select(g => (int?)g.Key).LastOrDefault();

        // ⚠️ ما فوق العدّاد وفوق آخر رقمٍ حيّ **لم يُعطَ بعد** — خلوُّه ليس فجوة (محذوفٌ تراجع عنه العدّاد: ADR-064).
        var ceiling = Math.Max(counter, lastLive ?? 0);

        var lines = new List<NumberingLine>();
        int used = 0, gaps = 0, deleted = 0, reused = 0, manual = 0;

        void Gap(int from, int to)
        {
            to = Math.Min(to, ceiling);
            if (from > to) return;
            lines.Add(new(from, to, NumberingLineType.Gap, null, false));
            gaps += to - from + 1;
        }

        var next = 1;
        foreach (var g in groups)
        {
            Gap(next, g.Key - 1);
            next = g.Key + 1;

            var live = g.FirstOrDefault(h => h.State == SerialHolderState.Live);
            var previous = g.Where(h => h.State != SerialHolderState.Live)
                .OrderBy(h => h.State).ThenByDescending(h => h.BookId).ToList();
            if (live is not null)
            {
                used++;
                if (live.Manual) manual++;
                if (previous.Count > 0) reused++;
                lines.Add(new(g.Key, g.Key, NumberingLineType.Used, live, previous.Count > 0));
            }
            else if (previous.Any(h => h.State == SerialHolderState.Deleted)) deleted++;
            else gaps++; // لا حاملَ له الآن ولا في السلة — وحاملُه السابق يُذكر تحته تفسيراً

            foreach (var h in previous)
                lines.Add(new(g.Key, g.Key,
                    h.State == SerialHolderState.Deleted ? NumberingLineType.Deleted : NumberingLineType.Former,
                    h, live is not null));
        }
        Gap(next, ceiling);

        return (new(
            groups.Where(g => g.Any(h => h.State == SerialHolderState.Live)).Select(g => (int?)g.Key).FirstOrDefault(),
            lastLive, counter, used, gaps, deleted, reused, manual), lines);
    }

    public static bool Matches(NumberingLine l, NumberingShow show) => show switch
    {
        NumberingShow.All => true,
        // رقمٌ بلا حاملٍ حيّ ولا محذوف يُعدّ فجوةً ولو عُرف حاملُه السابق — فيظهر مع الفجوات.
        NumberingShow.Gaps => l.Type == NumberingLineType.Gap || l is { Type: NumberingLineType.Former, Reused: false },
        // المحذوف الذي أُخذ رقمُه يظهر تحت «معاد استعماله» — كما يُعدّ.
        NumberingShow.Deleted => l is { Type: NumberingLineType.Deleted, Reused: false },
        NumberingShow.Reused => l.Reused,
        NumberingShow.Manual => l is { Type: NumberingLineType.Used, Holder.Manual: true },
        _ => l.Type != NumberingLineType.Used || l.Reused || l.Holder!.Manual,
    };

    public static string Label(NumberingLine l) => l.Type switch
    {
        NumberingLineType.Gap => "فجوة",
        NumberingLineType.Deleted => l.Reused ? "حمله قبله (محذوف)" : "محذوف",
        NumberingLineType.Former => "حمله قبله",
        _ => (l.Reused, l.Holder?.Manual == true) switch
        {
            (true, true) => "معاد استعماله · يدوي",
            (true, false) => "معاد استعماله",
            (false, true) => "يدوي",
            _ => "مستعمل",
        },
    };

    /// <summary>«رقمٌ واحد» · «رقمان» · «7 أرقام» · «18 رقماً» · «100 رقم».</summary>
    public static string CountLabel(int n) => n switch
    {
        1 => "رقمٌ واحد",
        2 => "رقمان",
        _ => (n % 100) switch
        {
            >= 3 and <= 10 => $"{n:N0} أرقام",
            >= 11 => $"{n:N0} رقماً",
            _ => $"{n:N0} رقم",
        },
    };

    public static string ShowLabel(NumberingShow s) => s switch
    {
        NumberingShow.Gaps => "الفجوات",
        NumberingShow.Deleted => "المحذوف",
        NumberingShow.Reused => "المعاد استعماله",
        NumberingShow.Manual => "اليدوي",
        NumberingShow.All => "كل الأرقام",
        _ => "ما يحتاج تفسيراً",
    };

    /// <summary>التسلسل المذكور في نصّ حركة الاعتماد («اعتماد برقم DEN-2026-00012 (ترقيم يدوي)») لسنةٍ بعينها.</summary>
    /// <remarks>
    /// ⚠️ المصدر الوحيد لمعرفة أن الرقم كان يدوياً (ADR-064)، ولمَن حمله ثم فقده. <b>والاختبار يثبّت الصيغة</b> —
    /// فمَن يغيّر نصّ الحركة في <c>OutgoingService.ApproveAsync</c> يغيّر هذا معه.
    /// </remarks>
    public static (int Serial, bool Manual)? ParseApproval(string? description, int year)
    {
        if (string.IsNullOrEmpty(description)) return null;
        var m = System.Text.RegularExpressions.Regex.Match(description, $@"-{year}-(\d{{1,9}})(?!\d)");
        return m.Success ? (int.Parse(m.Groups[1].Value), description.Contains(ManualNote)) : null;
    }

    /// <summary>ما يُضاف إلى نصّ الاعتماد حين يكون الرقم يدوياً.</summary>
    public const string ManualNote = " (ترقيم يدوي)";
}
