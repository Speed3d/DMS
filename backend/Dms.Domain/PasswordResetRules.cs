namespace Dms.Domain;

/// <summary>مَن يعيد تعيين كلمة مرور مَن؟ (ADR-065)</summary>
/// <remarks>
/// 🔴 <b>إعادةُ التعيين استيلاءٌ محتمل على الحساب</b>: مَن يضع الكلمة المؤقتة يستطيع الدخول بها وتغييرها.
/// وكان الفحص على <b>الدور وحده</b>، فمديرٌ لا يرى الرواتب يعيد تعيين كلمة موظفٍ يصرفها، ثم يدخل بحسابه —
/// وكذلك مَن يعمل موظفُه في <b>شركةٍ ثانية</b> لا يملكها المدير.
/// <para>القاعدة: <b>لا يُعاد تعيين كلمة حسابٍ يفتح ما لا يفتحه حسابُ المُعيد.</b></para>
/// </remarks>
public static class PasswordResetRules
{
    public const string OtherCompany =
        "هذا المستخدم يعمل في شركةٍ أخرى ليست ضمن شركاتك. يعيد تعيين كلمته السوبر أدمن.";

    public const string MoreAccess =
        "هذا المستخدم يملك صلاحياتٍ لا تملكها أنت. يعيد تعيين كلمته رئيس الشركة أو السوبر أدمن.";

    /// <summary>سبب المنع بالعربية، أو <c>null</c> إن جاز. (وفحصُ الدور نفسه في <see cref="RoleHierarchy"/>.)</summary>
    public static string? Blocker(
        UserRole actorRole, IEnumerable<UserCompany> actorLinks, IEnumerable<UserCompany> targetLinks)
    {
        if (actorRole == UserRole.SuperAdmin) return null;

        var mine = actorLinks.GroupBy(l => l.CompanyId).ToDictionary(g => g.Key, g => g.First());
        var targets = targetLinks.ToList();

        if (targets.Any(t => !mine.ContainsKey(t.CompanyId))) return OtherCompany;

        // رئيس الشركة يملك كل شيء في شركاته بحكم دوره — فالحدّ عنده الشركة وحدها.
        if (actorRole == UserRole.President) return null;

        return targets.Any(t => !Covers(mine[t.CompanyId], t)) ? MoreAccess : null;
    }

    // ⚠️ **الاعتماد وإدارة الوارد ورؤية كل الوارد لا تُقارن**: المدير فأعلى يملكها بدوره، ولا يعيد
    //    التعيينَ مَن دونه أصلاً. وأيُّ علَمٍ جديد «يُمنح صراحةً» يُضاف هنا.
    private static bool Covers(UserCompany actor, UserCompany target) =>
        (target.Modules & ~actor.Modules) == AppModule.None
        && (!target.CanManageEmployees || actor.CanManageEmployees)
        && (!target.CanManagePayroll || actor.CanManagePayroll)
        && (!target.CanAmendPaidPayroll || actor.CanAmendPaidPayroll)
        && (!target.CanManageTasks || actor.CanManageTasks);
}
