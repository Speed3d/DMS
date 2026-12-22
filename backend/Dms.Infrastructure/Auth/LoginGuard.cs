using Dms.Domain;

namespace Dms.Infrastructure.Auth;

/// <summary>
/// حارس الدخول في الذاكرة (ADR-065): حدُّ المحاولات <b>الفاشلة</b> لكل عنوان، وقفلُ الأسماء <b>غير الموجودة</b>.
/// </summary>
/// <remarks>
/// 🔑 <b>الفاشلة وحدها</b>: موظفو المكتب كلُّهم يخرجون بعنوانٍ واحد، فعدُّ الناجحة يحجب المكتب صباحاً.
/// <para>🔴 <b>والحجزُ قبل فحص الكلمة لا بعده</b>: فحص BCrypt يأخذ مئات المللي ثانية، ومئةُ طلبٍ متزامن
/// تقرأ كلُّها العدّاد نفسه قبل أن يزيد — فيُلتفّ على الحدّ.</para>
/// <para>⚠️ في الذاكرة عمداً: إعادة التشغيل تصفّره، وقفلُ الحسابات الحقيقية يبقى في القاعدة.</para>
/// </remarks>
public sealed class LoginGuard(int maxFailuresPerAddress = LoginGuard.DefaultMaxFailures, TimeProvider? time = null)
{
    public const int DefaultMaxFailures = 30;
    public static readonly TimeSpan Window = TimeSpan.FromMinutes(10);

    /// <summary>سقفُ ما يُحفظ — فلا يملأ مهاجمٌ الذاكرة بأسماءٍ مختلَقة.</summary>
    public const int MaxTracked = 5000;

    private sealed class Entry { public int Count; public DateTime Since; public DateTime? LockedUntil; }

    private readonly TimeProvider _time = time ?? TimeProvider.System;
    private readonly Dictionary<string, Entry> _addresses = new();
    private readonly Dictionary<string, Entry> _unknownNames = new();
    private readonly object _gate = new();

    private DateTime Now => _time.GetUtcNow().UtcDateTime;

    /// <summary>يحجز محاولةً لهذا العنوان؛ <c>false</c> إن بلغ الحدّ. كلُّ حجزٍ ناجح يليه <see cref="Release"/>.</summary>
    public bool TryReserve(string? address)
    {
        lock (_gate)
        {
            var now = Now;
            var key = address ?? "?";
            if (!_addresses.TryGetValue(key, out var e) || now - e.Since >= Window)
            {
                Trim(_addresses, x => now - x.Since >= Window);
                _addresses[key] = e = new Entry { Since = now };
            }
            if (e.Count >= maxFailuresPerAddress) return false;
            e.Count++;
            return true;
        }
    }

    /// <summary>ينهي المحاولة: الفاشلة يبقى حجزها، وغيرُها يُردّ.</summary>
    public void Release(string? address, bool failed)
    {
        if (failed) return;
        lock (_gate)
            if (_addresses.TryGetValue(address ?? "?", out var e) && e.Count > 0) e.Count--;
    }

    /// <summary>لحظة انتهاء قفل اسمٍ غير موجود — أو <c>null</c>.</summary>
    public DateTime? UnknownLockedUntil(string username)
    {
        lock (_gate)
            return _unknownNames.TryGetValue(Key(username), out var e) && LoginLockout.IsLocked(e.LockedUntil, Now)
                ? e.LockedUntil : null;
    }

    /// <summary>محاولةٌ على اسمٍ غير موجود — تُعدّ وتُقفل <b>كالحساب الحقيقي تماماً</b>.</summary>
    public void UnknownFailed(string username)
    {
        lock (_gate)
        {
            var now = Now;
            var key = Key(username);
            if (!_unknownNames.TryGetValue(key, out var e))
            {
                Trim(_unknownNames, x => !LoginLockout.IsLocked(x.LockedUntil, now) && now - x.Since >= LoginLockout.Duration);
                _unknownNames[key] = e = new Entry { Since = now };
            }
            e.Since = now;
            if (++e.Count < LoginLockout.MaxFailed) return;
            e.Count = 0;
            e.LockedUntil = now + LoginLockout.Duration;
        }
    }

    // مقارنةُ القاعدة لا تفرّق الحالة ولا المسافات الأخيرة — فالمفتاح مثلُها.
    // والطول محدود: الاسم يأتي من طلبٍ مجهول.
    private static string Key(string? username)
    {
        var k = (username ?? "").Trim().ToUpperInvariant();
        return k.Length > 100 ? k[..100] : k;
    }

    private static void Trim(Dictionary<string, Entry> map, Func<Entry, bool> stale)
    {
        if (map.Count < MaxTracked) return;
        foreach (var k in map.Where(p => stale(p.Value)).Select(p => p.Key).ToList()) map.Remove(k);
        if (map.Count >= MaxTracked)
            foreach (var k in map.OrderBy(p => p.Value.Since).Take(MaxTracked / 10).Select(p => p.Key).ToList()) map.Remove(k);
    }
}
