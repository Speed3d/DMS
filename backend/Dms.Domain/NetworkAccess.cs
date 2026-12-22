using System.Net;
using System.Net.Sockets;

namespace Dms.Domain;

/// <summary>وضع القائمة البيضاء (ADR-071).</summary>
public enum NetworkMode
{
    Off = 0,
    /// <summary>يُسجَّل مَن كان سيُمنع <b>ولا يُمنع أحد</b> — للتجربة قبل التفعيل.</summary>
    Watch = 1,
    Enforce = 2,
}

/// <param name="Value">عنوانٌ مفرد · مدى «أوّل - آخر» · نطاق CIDR.</param>
public sealed record NetworkEntry(string Value, string? Note);

/// <param name="RemoteUsers">أسماء مستخدمين يدخلون <b>من أيّ مكان</b> — لمَن يعمل خارج المكتب.</param>
/// <param name="Office">عنوان المكتب الذي يعرفه السيرفر وحده (ADR-073) — <c>null</c> متوقّف.</param>
public sealed record NetworkRules(NetworkMode Mode, List<NetworkEntry> Entries, List<string> RemoteUsers, OfficeAddress? Office = null)
{
    public static readonly NetworkRules Default = new(NetworkMode.Off, [], []);
}

/// <summary>عنوان خطّ إنترنت المكتب كما يراه العالم — <b>السيرفر داخل المكتب، فعنوانُه عنوانُهم</b> (ADR-073).</summary>
/// <param name="Current">v4 مفرد، ومعه شبكة v6 ‎/64 إن وُجدت.</param>
public sealed record OfficeAddress(List<string> Current, DateTime? ChangedAtUtc);

public enum NetworkVerdict { Allowed, WouldBlock, Blocked }

/// <summary>
/// القائمة البيضاء للعناوين (ADR-071): مَن يصل إلى النظام ومن أين.
/// </summary>
/// <remarks>
/// 🔐 <b>تُفحص على كلّ طلبٍ مصادَق وعلى الدخول والتجديد</b> — لا على صفحة التحقق من الختم، فالجهة الخارجية
/// بلا حسابٍ أصلاً (ADR-043).
/// <para>⚠️ <b>عبر الدومين تصل حاسباتُ المكتب كلُّها بعنوانٍ واحد</b> (عنوان خطّ الإنترنت): القائمة تميّز
/// «المكتب» من «خارجه» لا حاسبةً من أخرى. <b>والعنوان الداخليّ (192.168…) لا يصل الخادم عبره أبداً.</b></para>
/// </remarks>
public static class NetworkAccess
{
    public const int MaxEntries = 200;
    public const int MaxNoteLength = 100;

    /// <summary>أوسعُ نطاقٍ مقبول — ما هو أوسع يفتح ربع الإنترنت ويُبطل القائمة.</summary>
    public const int MinPrefixV4 = 8, MinPrefixV6 = 16;

    private readonly record struct AddressRange(byte[] From, byte[] To)
    {
        public bool Contains(byte[] ip) =>
            ip.Length == From.Length && Compare(ip, From) >= 0 && Compare(ip, To) <= 0;
    }

    /// <summary>العنوان بصورته الواحدة: <c>::ffff:1.2.3.4</c> هو <c>1.2.3.4</c>، وبلا معرّف نطاق.</summary>
    public static IPAddress Normalize(IPAddress ip)
        => ip.IsIPv4MappedToIPv6 ? ip.MapToIPv4()
            : ip.AddressFamily == AddressFamily.InterNetworkV6 && ip.ScopeId != 0 ? new IPAddress(ip.GetAddressBytes())
            : ip;

    public static IPAddress? ParseAddress(string? text)
    {
        var t = text?.Trim();
        if (string.IsNullOrEmpty(t) || !IPAddress.TryParse(t, out var ip)) return null;
        // ⚠️ `IPAddress.TryParse("5")` تقبلها وتعيد 0.0.0.5 — والمستخدم نسي بقيّة العنوان.
        if (ip.AddressFamily == AddressFamily.InterNetwork && t.Count(c => c == '.') != 3) return null;
        return Normalize(ip);
    }

    /// <summary>يتحقّق من سطرٍ ويعيده بصورته النظيفة — ويرمي برسالةٍ تسمّيه.</summary>
    public static string NormalizeEntry(string? value)
    {
        var t = value?.Trim() ?? "";
        if (t.Length == 0) throw new ValidationException("سطرٌ بلا عنوان.");
        var (_, clean) = Parse(t) ?? throw new ValidationException(
            $"«{t}» ليس عنواناً صحيحاً. أمثلة: 5.6.7.8 · 5.6.7.10 - 5.6.7.20 · 5.6.7.0/24");
        return clean;
    }

    private static (AddressRange Range, string Clean)? Parse(string t)
    {
        if (t.Contains('/'))
        {
            var p = t.Split('/');
            if (p.Length != 2 || ParseAddress(p[0]) is not { } ip || !int.TryParse(p[1].Trim(), out var bits)) return null;
            var from = ip.GetAddressBytes();
            var max = from.Length * 8;
            if (bits < 0 || bits > max) return null;
            if (bits < (from.Length == 4 ? MinPrefixV4 : MinPrefixV6))
                throw new ValidationException($"النطاق «{t}» واسعٌ جداً — يسمح لجزءٍ كبير من الإنترنت.");
            var to = (byte[])from.Clone();
            for (var i = 0; i < max; i++)
            {
                if (i < bits) continue;
                from[i / 8] &= (byte)~(0x80 >> (i % 8));
                to[i / 8] |= (byte)(0x80 >> (i % 8));
            }
            return (new(from, to), $"{new IPAddress(from)}/{bits}");
        }
        if (t.Contains('-'))
        {
            var p = t.Split('-');
            if (p.Length != 2 || ParseAddress(p[0]) is not { } a || ParseAddress(p[1]) is not { } b) return null;
            byte[] from = a.GetAddressBytes(), to = b.GetAddressBytes();
            if (from.Length != to.Length) return null;
            if (Compare(from, to) > 0) throw new ValidationException($"المدى «{t}» مقلوب — ابدأ بالعنوان الأصغر.");
            if (from.Length == 4 && ToNumber(to) - ToNumber(from) >= 1L << (32 - MinPrefixV4))
                throw new ValidationException($"المدى «{t}» واسعٌ جداً — يسمح لجزءٍ كبير من الإنترنت.");
            return (new(from, to), $"{a} - {b}");
        }
        return ParseAddress(t) is { } one ? (new(one.GetAddressBytes(), one.GetAddressBytes()), one.ToString()) : null;
    }

    private static long ToNumber(byte[] v4) => ((long)v4[0] << 24) | ((long)v4[1] << 16) | ((long)v4[2] << 8) | v4[3];

    private static int Compare(byte[] a, byte[] b)
    {
        for (var i = 0; i < a.Length; i++)
            if (a[i] != b[i]) return a[i].CompareTo(b[i]);
        return 0;
    }

    /// <summary>هل العنوان ضمن القائمة؟ <b>والاتصال المحلّي على السيرفر مسموحٌ دائماً</b> (سكربتات الفحص). ⚠️ والمتصفّح عليه ليس محلّياً: الواجهة تطلب الـAPI عبر الدومين.</summary>
    /// <remarks>⚠️ عنوانٌ مجهول (<c>null</c>) <b>غيرُ مسموح</b>. وسطرٌ تالف في الملفّ يُتجاهل ولا يفتح شيئاً.</remarks>
    public static bool IsListed(NetworkRules rules, IPAddress? address)
    {
        if (address is null) return false;
        var ip = Normalize(address);
        if (IPAddress.IsLoopback(ip)) return true;
        var bytes = ip.GetAddressBytes();
        // «المكتب مسموح» يشمل مَن دخل من شبكته الداخلية مباشرةً. والعنوان الخاصّ لا يأتي من الإنترنت أبداً.
        if (rules.Office is not null && IsPrivate(ip)) return true;
        foreach (var value in rules.Entries.Select(e => e.Value).Concat(rules.Office?.Current ?? []))
        {
            try { if (Parse(value.Trim())?.Range.Contains(bytes) == true) return true; }
            catch (ValidationException) { /* سطرٌ كُتب باليد خطأً */ }
        }
        return false;
    }

    /// <summary>عنوانٌ داخليّ (192.168… · 10… · 172.16–31 · fd… · fe80…).</summary>
    public static bool IsPrivate(IPAddress address)
    {
        var ip = Normalize(address);
        if (ip.AddressFamily == AddressFamily.InterNetworkV6) return ip.IsIPv6UniqueLocal || ip.IsIPv6LinkLocal;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254);
    }

    /// <summary>
    /// عناوين المكتب بعد فحصٍ جديد، أو <c>null</c> إن لم يتغيّر شيء (ADR-073).
    /// </summary>
    /// <remarks>
    /// 🔴 <b>فشلُ الفحص لا يمحو ما نعرفه</b>: انقطاعُ دقيقةٍ كان سيمنع المكتب كلَّه بعد عودته. والقديم يُستبدل ولا يُضاف
    /// إليه: عنوانٌ تركناه صار لزبونٍ آخر. و v6 الغائب يُسقَط مع تغيّر v4 وحده — فغيابُه لحظةً ليس تغيّراً.
    /// </remarks>
    public static List<string>? NextOffice(IReadOnlyList<string> known, IPAddress? v4, IPAddress? v6)
    {
        static string? Public(IPAddress? a) => a is null || IsPrivate(a) ? null : Suggest(a);
        string? n4 = Public(v4), n6 = Public(v6);
        if (n4 is null && n6 is null) return null;
        var old4 = known.FirstOrDefault(x => !x.Contains(':'));
        var old6 = known.FirstOrDefault(x => x.Contains(':'));
        var moved = n4 is not null && n4 != old4;
        var next = new[] { n4 ?? old4, n6 ?? (moved ? null : old6) }.OfType<string>().ToList();
        return next.SequenceEqual(known) ? null : next;
    }

    public static bool IsRemoteUser(NetworkRules rules, string? username)
        => !string.IsNullOrWhiteSpace(username)
           && rules.RemoteUsers.Any(u => string.Equals(u.Trim(), username.Trim(), StringComparison.OrdinalIgnoreCase));

    public static NetworkVerdict Decide(NetworkRules rules, IPAddress? address, string? username)
        => rules.Mode == NetworkMode.Off || IsListed(rules, address) || IsRemoteUser(rules, username) ? NetworkVerdict.Allowed
            : rules.Mode == NetworkMode.Watch ? NetworkVerdict.WouldBlock
            : NetworkVerdict.Blocked;

    /// <summary>هل يُعامَل القادم من هذا العنوان كخارجيّ؟ — قبل أن يُعرف مَن هو.</summary>
    public static bool IsOutside(NetworkRules rules, IPAddress? address)
        => rules.Mode == NetworkMode.Enforce && !IsListed(rules, address);

    /// <summary>ينظّف القواعد ويتحقّق منها، <b>ولا يقبل ما يُخرج حافظَها</b>.</summary>
    public static NetworkRules Validate(NetworkRules rules, IPAddress? callerAddress, string? callerName)
    {
        if (!Enum.IsDefined(rules.Mode)) throw new ValidationException("وضع القائمة غير معروف.");
        if (rules.Entries.Count > MaxEntries) throw new ValidationException($"أقصى عددٍ للسطور {MaxEntries}.");

        var entries = new List<NetworkEntry>();
        foreach (var e in rules.Entries)
        {
            var value = NormalizeEntry(e.Value);
            var note = e.Note?.Trim();
            if (note?.Length > MaxNoteLength) throw new ValidationException($"وصف «{value}» أطول من {MaxNoteLength} حرف.");
            if (entries.All(x => x.Value != value)) entries.Add(new(value, string.IsNullOrEmpty(note) ? null : note));
        }
        var users = rules.RemoteUsers.Where(u => !string.IsNullOrWhiteSpace(u)).Select(u => u.Trim())
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var clean = new NetworkRules(rules.Mode, entries, users, rules.Office);

        // 🔴 حارسُ قفل النفس: مَن يحفظ يجب أن يبقى داخلاً بعد الحفظ.
        if (clean.Mode == NetworkMode.Enforce && Decide(clean, callerAddress, callerName) != NetworkVerdict.Allowed)
            throw new ValidationException(
                $"لن يُحفظ هذا: عنوانك الحاليّ ({Show(callerAddress)}) ليس في القائمة ولا اسمك بين المصرّح لهم من أيّ مكان — فستُمنع أنت نفسك.");
        return clean;
    }

    /// <summary>عنوان الطالب الحقيقيّ من الاتصال وترويسة Cloudflare.</summary>
    /// <param name="viaCloudflare">حمل الطلبُ أيَّ ترويسةٍ لا يضعها إلا Cloudflare.</param>
    /// <remarks>
    /// 🔴 <b>السيرفر نفسه مسموحٌ دائماً</b>، و<c>cloudflared</c> يعمل عليه: طلبٌ من الإنترنت فقد ترويسة
    /// <c>X-Forwarded-For</c> كان سيبدو «السيرفر» فيُفتح له كلُّ شيء. فما جاء من Cloudflare ليس محلّياً:
    /// يُقرأ عنوانه من ترويسته، وإلا عُدّ مجهولاً — والمجهول غيرُ مسموح.
    /// </remarks>
    public static IPAddress? ResolveClient(IPAddress? remote, bool viaCloudflare, string? cfConnectingIp)
    {
        if (remote is null) return null;
        var ip = Normalize(remote);
        if (!IPAddress.IsLoopback(ip) || !viaCloudflare) return ip;
        return ParseAddress(cfConnectingIp) is { } real && !IPAddress.IsLoopback(real) ? real : null;
    }

    /// <summary>ما يُضاف للسماح بهذا الجهاز: v4 كما هو، و<b>v6 بشبكته ‎/64</b> لأن الجهاز يبدّل عنوانه داخلها.</summary>
    public static string? Suggest(IPAddress? address)
    {
        if (address is null) return null;
        var ip = Normalize(address);
        if (IPAddress.IsLoopback(ip)) return null;
        return ip.AddressFamily == AddressFamily.InterNetworkV6 ? NormalizeEntry($"{ip}/64") : ip.ToString();
    }

    public static string Show(IPAddress? address) => address is null ? "غير معروف" : Normalize(address).ToString();

    public static string BlockedMessage(IPAddress? address)
        => $"هذا الجهاز خارج الشبكة المسموح لها. عنوانه: {Show(address)} — أرسله إلى مدير النظام.";

    /// <summary>
    /// رسالةُ <b>كلِّ</b> دخولٍ فاشل من عنوانٍ خارجيّ — كلمةٌ خاطئة أو اسمٌ مجهول أو حسابٌ غير مصرّح له.
    /// 🔐 واحدةٌ عمداً: لو تميّزت لعرف المهاجم أيُّ الأسماء حقيقيّ وأيُّها يدخل من بعيد (ADR-065).
    /// </summary>
    public static string LoginRejected(IPAddress? address)
        => "تعذّر الدخول: بيانات الدخول خاطئة، أو أن الحساب غير مصرّح له من خارج الشبكة المسموح لها. "
           + $"عنوان هذا الجهاز: {Show(address)}";

    public static string ModeLabel(NetworkMode m) => m switch
    {
        NetworkMode.Watch => "مراقبة",
        NetworkMode.Enforce => "منع",
        _ => "متوقّفة",
    };
}

/// <summary>الجهاز خارج الشبكة المسموح لها — <b>لا جلسةٌ منتهية</b>، فلا يُخرَج صاحبها (ADR-071).</summary>
public sealed class NetworkBlockedException(string message) : DomainException(message);
