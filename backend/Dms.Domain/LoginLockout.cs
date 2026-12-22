namespace Dms.Domain;

/// <summary>
/// قواعد القفل بعد المحاولات الفاشلة — <b>موضعٌ واحد</b> للدخول وتغيير الكلمة وتأكيدها (ADR-065).
/// </summary>
/// <remarks>
/// 🔐 <b>والرسالة واحدة للحساب الموجود وغير الموجود</b>: رسالةٌ تظهر للموجود وحده تُخبر المهاجم أيُّ
/// الأسماء حقيقيّ، فيحصر التخمين فيها.
/// </remarks>
public static class LoginLockout
{
    public const int MaxFailed = 5;
    public static readonly TimeSpan Duration = TimeSpan.FromMinutes(15);

    public const string WrongCredentials = "اسم المستخدم أو كلمة المرور غير صحيحة.";

    public static bool IsLocked(DateTime? lockedUntilUtc, DateTime nowUtc) => lockedUntilUtc > nowUtc;

    /// <summary>رسالة القفل — <b>بتوقيت بغداد</b>.</summary>
    /// <remarks>
    /// 🐛 كانت تعرض لحظة UTC كما هي: «مقفل حتى 09:15» والساعة في بغداد 12:00 — فيظنّ المستخدم أن
    /// القفل انتهى منذ ساعات (عائلة ADR-032).
    /// </remarks>
    public static string Message(DateTime lockedUntilUtc)
        => $"الحساب مقفل مؤقتاً حتى {lockedUntilUtc + LocalClock.Offset:HH:mm}. حاول لاحقاً.";
}
