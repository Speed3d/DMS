namespace Dms.Infrastructure.Auth;

/// <summary>تجزئة كلمات المرور بـ BCrypt (مع salt تلقائي).</summary>
public interface IPasswordHasher
{
    string Hash(string password);
    bool Verify(string password, string hash);

    /// <summary>
    /// يستهلك زمن فحصٍ حقيقيّ بلا حساب — فلا يكشف <b>زمنُ الردّ</b> أن الاسم غير موجود (ADR-065).
    /// </summary>
    void VerifyNothing(string password);
}

public sealed class BCryptPasswordHasher : IPasswordHasher
{
    // بمعامل الكلفة نفسه — وإلا اختلف الزمن. تُحسب مرّةً واحدة.
    private static readonly Lazy<string> NoAccountHash =
        new(() => BCrypt.Net.BCrypt.HashPassword(Guid.NewGuid().ToString("N"), workFactor: 12));

    public void VerifyNothing(string password) => Verify(password, NoAccountHash.Value);

    public string Hash(string password) => BCrypt.Net.BCrypt.HashPassword(password, workFactor: 12);

    public bool Verify(string password, string hash)
    {
        try { return BCrypt.Net.BCrypt.Verify(password, hash); }
        catch { return false; }
    }
}
