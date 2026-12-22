using Dms.Domain;

namespace Dms.Tests;

/// <summary>حرّاس تقرير الترقيم (ADR-070): كلُّ رقمٍ يُفسَّر مرّةً واحدة، ولا فجوةَ كاذبة.</summary>
public sealed class NumberingAuditTests
{
    private static SerialHolder Live(int s, int id, bool manual = false) => new(s, id, SerialHolderState.Live, manual);
    private static SerialHolder Del(int s, int id) => new(s, id, SerialHolderState.Deleted);
    private static SerialHolder Was(int s, int id) => new(s, id, SerialHolderState.Former);

    private static string Shape(IEnumerable<NumberingLine> lines) =>
        string.Join(" ", lines.Select(l => $"{l.From}{(l.To > l.From ? $"-{l.To}" : "")}:{l.Type}{(l.Reused ? "*" : "")}"));

    [Fact]
    public void EveryNumberUpToTheCounter_IsExplainedOnce()
    {
        var (s, lines) = NumberingAudit.Build([Live(1, 1), Live(3, 3, true), Del(4, 4), Live(8, 8)], counter: 10);
        Assert.Equal("1:Used 2:Gap 3:Used 4:Deleted 5-7:Gap 8:Used 9-10:Gap", Shape(lines));
        Assert.Equal(new NumberingSummary(1, 8, 10, Used: 3, Gaps: 6, Deleted: 1, Reused: 0, Manual: 1), s);
        Assert.Equal(10, s.Used + s.Gaps + s.Deleted);
    }

    [Fact]
    public void ReusedNumber_CountsOnce_AndShowsWhoHeldItBefore()
    {
        var (s, lines) = NumberingAudit.Build([Del(1, 5), Live(1, 9), Was(1, 3), Del(1, 4)], 1);
        Assert.Equal("1:Used* 1:Deleted* 1:Deleted* 1:Former*", Shape(lines));
        Assert.Equal((1, 0, 0, 1), (s.Used, s.Gaps, s.Deleted, s.Reused));
        Assert.Equal(4, lines.Count(l => NumberingAudit.Matches(l, NumberingShow.Reused)));
        Assert.DoesNotContain(lines, l => NumberingAudit.Matches(l, NumberingShow.Deleted)); // كما يُعدّ
    }

    /// <summary>🔴 حُذف آخرُ كتابٍ فتراجع العدّاد (ADR-064) — ما بعده لم يُعطَ بعد، فليس فجوة.</summary>
    [Fact]
    public void AboveTheCounter_IsNotAGap()
    {
        var (s, lines) = NumberingAudit.Build([Live(1, 1), Del(9, 2)], counter: 1);
        Assert.Equal("1:Used 9:Deleted", Shape(lines));
        Assert.Equal((0, 1), (s.Gaps, s.Deleted));
    }

    /// <summary>🔴 تسلسلٌ يدويّ ضخم: سطرٌ واحد لا ملايين.</summary>
    [Fact]
    public void HugeManualSerial_IsOneLine()
    {
        var (s, lines) = NumberingAudit.Build([Live(1, 1), Live(900_000_000, 2, true)], 900_000_000);
        Assert.Equal(3, lines.Count);
        Assert.Equal(899_999_998, s.Gaps);
    }

    [Fact]
    public void Empty_And_FormerOnly()
    {
        var (s, lines) = NumberingAudit.Build([], 0);
        Assert.Empty(lines);
        Assert.Null(s.First);

        (s, lines) = NumberingAudit.Build([Live(1, 1), Was(2, 7)], 2);
        Assert.Equal(1, s.Gaps);
        Assert.Single(lines, l => NumberingAudit.Matches(l, NumberingShow.Gaps));
    }

    [Fact]
    public void Attention_HidesOnlyThePlainOnes()
    {
        var (_, lines) = NumberingAudit.Build([Live(1, 1), Live(2, 2, true), Live(3, 3), Del(3, 4), Live(5, 5)], 5);
        Assert.Equal("2:Used 3:Used* 3:Deleted* 4:Gap", Shape(lines.Where(l => NumberingAudit.Matches(l, NumberingShow.Attention))));
        Assert.Equal("2:Used", Shape(lines.Where(l => NumberingAudit.Matches(l, NumberingShow.Manual))));
        Assert.Equal(lines.Count, lines.Count(l => NumberingAudit.Matches(l, NumberingShow.All)));
    }

    [Theory]
    [InlineData("اعتماد برقم DEN-2026-00012", 12, false)]
    [InlineData("اعتماد برقم DEN-2026-00012 (ترقيم يدوي)", 12, true)]
    [InlineData("اعتماد برقم A-2025-2026-00007", 7, false)] // رمزُ شركةٍ فيه شرطةٌ وسنة
    [InlineData("اعتماد برقم DEN-2025-00012", null, false)]
    [InlineData("تعديل الموضوع", null, false)]
    [InlineData(null, null, false)]
    public void ParseApproval_ReadsTheMovementText(string? text, int? serial, bool manual)
    {
        var p = NumberingAudit.ParseApproval(text, 2026);
        Assert.Equal(serial, p?.Serial);
        Assert.Equal(manual, p?.Manual ?? false);
    }

    [Theory]
    [InlineData(1, "رقمٌ واحد")]
    [InlineData(2, "رقمان")]
    [InlineData(3, "3 أرقام")]
    [InlineData(10, "10 أرقام")]
    [InlineData(11, "11 رقماً")]
    [InlineData(100, "100 رقم")]
    [InlineData(1105, "1,105 أرقام")]
    public void CountLabel_IsCorrectArabic(int n, string expected) => Assert.Equal(expected, NumberingAudit.CountLabel(n));

    [Fact]
    public void Labels_CoverEveryCase()
    {
        var (_, lines) = NumberingAudit.Build([Live(1, 1, true), Del(1, 2), Was(1, 3), Del(2, 4), Live(4, 5)], 4);
        Assert.Equal(["معاد استعماله · يدوي", "حمله قبله (محذوف)", "حمله قبله", "محذوف", "فجوة", "مستعمل"], lines.Select(NumberingAudit.Label));
    }
}
