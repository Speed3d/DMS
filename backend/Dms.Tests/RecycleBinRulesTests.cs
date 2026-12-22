using Dms.Domain;

namespace Dms.Tests;

/// <summary>حرّاس قواعد سلة المحذوفات (ADR-068) — والاستعادة على قاعدةٍ حقيقية في <c>recycle-bin-e2e</c>.</summary>
public class RecycleBinRulesTests
{
    [Theory]
    [InlineData(null)] [InlineData("")] [InlineData("  ")] [InlineData("ab")]
    public void Reason_IsMandatory(string? r) => Assert.Throws<ValidationException>(() => RecycleBinRules.RequireReason(r));

    [Fact]
    public void Reason_IsTrimmed_AndCapped()
    {
        Assert.Equal("حُذف خطأً", RecycleBinRules.RequireReason("  حُذف خطأً "));
        Assert.Throws<ValidationException>(() => RecycleBinRules.RequireReason(new string('س', RecycleBinRules.MaxReason + 1)));
    }

    // مَن لا يملك حذف المؤرشف لا يملك نقض حذفه.
    [Theory]
    [InlineData(UserRole.SuperAdmin, true)] [InlineData(UserRole.President, false)] [InlineData(UserRole.Manager, false)]
    public void ArchivedIncoming_OnlySuperAdmin(UserRole role, bool allowed)
        => Assert.Equal(allowed, RecycleBinRules.IncomingBlocker(IncomingStatus.Archived, role) is null);

    [Fact]
    public void OtherIncoming_ManagerMay() => Assert.Null(RecycleBinRules.IncomingBlocker(IncomingStatus.Replied, UserRole.Manager));

    [Fact]
    public void Links_RoundTrip_AndTolerateGarbage()
    {
        Assert.Null(RecycleBinRules.PackLinks([]));
        Assert.Equal([3, 5], RecycleBinRules.UnpackLinks(RecycleBinRules.PackLinks([3, 5, 3])));
        Assert.Empty(RecycleBinRules.UnpackLinks(null));
        Assert.Equal([7], RecycleBinRules.UnpackLinks("x,7,-1,0,"));
    }

    // نوعٌ جديد بلا قسمٍ معرَّف يجب أن يفشل هنا لا أن يُفتح بلا حدّ.
    [Fact]
    public void EveryKind_HasItsModule()
        => Assert.Equal(4, Enum.GetValues<RecycleKind>().Select(RecycleBinRules.ModuleOf).Distinct().Count());
}
