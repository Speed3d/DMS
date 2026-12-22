namespace Dms.Domain;

/// <summary>
/// قفل الشاشة عند الخمول (ADR-069): المدّة العامّة التي يضبطها السوبر أدمن.
/// </summary>
/// <remarks>
/// 🔐 <b>القفل في الواجهة</b> — يحمي حاسبةً تُركت مفتوحة مِن الجالس أمامها، ولا يحمي مِن خبيرٍ يصل إلى ملفات
/// المتصفّح (الرمز فيها). فقفلُ ويندوز يبقى مطلوباً.
/// </remarks>
public static class IdleLock
{
    /// <summary>إيقاف القفل العامّ.</summary>
    public const int Off = 0;

    public const int DefaultMinutes = 15;

    /// <summary>الخيارات — <b>مطابقةٌ لـ<c>kIdleLockOptions</c> في الواجهة</b>.</summary>
    public static readonly IReadOnlyList<int> Options = [5, 10, 15, 30, 60];

    public static bool IsValid(int minutes) => minutes == Off || Options.Contains(minutes);

    /// <summary>المحفوظ قد يكون غائباً (ملفٌّ قديم) أو مكتوباً باليد ⟵ <b>الافتراض لا الإيقاف</b>.</summary>
    public static int Resolve(int? stored) => stored is { } m && IsValid(m) ? m : DefaultMinutes;

    public static int Require(int minutes)
        => IsValid(minutes)
            ? minutes
            : throw new ValidationException($"مدّة القفل غير مقبولة. الخيارات بالدقائق: {string.Join(" · ", Options)}، أو إيقاف القفل.");

    public static string Label(int minutes) => minutes == Off ? "متوقّف" : $"{minutes} دقيقة";
}
