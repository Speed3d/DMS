using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Dms.Domain;

namespace Dms.Infrastructure.Backup;

/// <summary>إعداد تشفير النسخ على القرص (ADR-072): المفتاح العامّ والخاصّ المقفل.</summary>
/// <remarks>
/// 🔴 <b>ملفٌّ لا جدول</b> — الاستعادة تستبدل القاعدة، فتُعيد إعداداً قديماً أو تُلغي التشفير بصمت.
/// <para>🔴 <b>وملفٌّ تالف يفشل مغلقاً</b>: <see cref="ActiveKeys"/> ترمي فتفشل النسخة صراحةً — ولا تُكتب مكشوفةً
/// والمالك يظنّها مقفلة.</para>
/// </remarks>
public sealed class BackupKeyStore(string filePath)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };
    private readonly object _gate = new();

    /// <param name="Pending">مفاتيح صُنعت ولم يُؤكَّد حفظُ رمزها بعد — <b>لا يُشفَّر بها شيء</b>.</param>
    private sealed record State(BackupKeySet? Active, BackupKeySet? Pending, string? PendingCheck);

    private State Read()
    {
        if (!File.Exists(filePath)) return new(null, null, null);
        try { return JsonSerializer.Deserialize<State>(File.ReadAllText(filePath), Json) ?? throw new JsonException("فارغ"); }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException)
        {
            throw new ConflictException($"تعذّرت قراءة إعداد تشفير النسخ ({filePath}) — لم تُؤخذ نسخةٌ مكشوفة. أصلح الملف أو أعِد إعداد التشفير.");
        }
    }

    private void Write(State s)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(filePath)!);
        var tmp = filePath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(s, Json));
        File.Move(tmp, filePath, overwrite: true);
    }

    /// <summary>مفاتيح التشفير العاملة — <c>null</c> = متوقّف. ترمي إن كان الإعداد تالفاً.</summary>
    public BackupKeySet? ActiveKeys { get { lock (_gate) return Read().Active; } }

    /// <summary>يصنع مفاتيح جديدة ويعيد رمز الاسترداد — <b>مرّةً واحدة</b>. لا يعمل بها شيء حتى <see cref="Confirm"/>.</summary>
    public string Prepare(string password)
    {
        var (keys, code) = BackupCrypto.CreateKeys(password);
        lock (_gate)
        {
            // إعدادٌ تالف: البدء من جديد هو العلاج — فلا يمنعه التلف نفسه.
            BackupKeySet? active = null;
            try { active = Read().Active; } catch (ConflictException) { }
            Write(new(active, keys, Check(keys.KeyId, Tail(code)!)));
        }
        return code;
    }

    /// <summary>يبدأ التشفير بعد أن يكتب المالك <b>آخر مجموعتين</b> من الرمز — دليلُ أنه حفظه.</summary>
    public void Confirm(string typedTail)
    {
        lock (_gate)
        {
            var s = Read();
            if (s.Pending is null || s.PendingCheck is null) throw new ConflictException("لا إعدادَ تشفيرٍ ينتظر التأكيد — ابدأ من جديد.");
            if (Tail(typedTail) is not { } tail || Check(s.Pending.KeyId, tail) != s.PendingCheck)
                throw new ValidationException("آخر ثمانية أحرفٍ من رمز الاسترداد غير صحيحة — راجع الورقة التي كتبته عليها.");
            Write(new(s.Pending, null, null));
        }
    }

    public void ChangePassword(string currentSecret, string newPassword)
    {
        lock (_gate)
        {
            var s = Read();
            var active = s.Active ?? throw new ConflictException("التشفير متوقّف.");
            Write(s with { Active = BackupCrypto.ChangePassword(active, currentSecret, newPassword) });
        }
    }

    /// <summary>يوقف التشفير. النسخ المشفّرة السابقة تبقى تُفتح — مفتاحُ كلٍّ منها داخلها.</summary>
    public void Disable()
    {
        lock (_gate) if (File.Exists(filePath)) File.Delete(filePath);
    }

    // آخر 8 أحرف تكفي للتأكيد، ويبقى من الرمز 120 بتّاً لا يدلّ عليها هذا الملفّ.
    private static string? Tail(string typed)
    {
        var padded = new string('0', 24) + new string([.. typed.Where(char.IsLetterOrDigit)]);
        return padded.Length < 32 ? null : BackupCrypto.NormalizeRecovery(padded[^32..])?[^8..];
    }

    private static string Check(string keyId, string tail) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes($"{keyId}|{tail}")));
}
