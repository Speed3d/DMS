using System.Net;
using Dms.Domain;
using Dms.Infrastructure.Persistence;
using Dms.Infrastructure.Services;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.Auth;

/// <summary>وصول المستخدم في شركة واحدة — الأقسام المسموحة وقسم العمل والصلاحيات (ADR-017).</summary>
public sealed record CompanyAccess(
    int CompanyId, List<string> Modules, int? DepartmentId, bool CanApprove, bool CanManageIncoming,
    bool CanViewAllIncoming = false,
    bool CanManageEmployees = false, bool CanManagePayroll = false,
    bool CanAmendPaidPayroll = false,
    bool CanManageTasks = false);

public sealed record AuthResult(
    string AccessToken, DateTime AccessExpires, string RefreshToken,
    int UserId, string FullName, string Username, UserRole Role,
    List<int> CompanyIds, bool MustChangePassword, List<CompanyAccess> Companies);

public interface IAuthService
{
    Task<AuthResult> LoginAsync(string username, string password, IPAddress? clientAddress, CancellationToken ct = default);

    /// <summary>
    /// يؤكّد كلمة مرور مستخدمٍ <b>داخلٍ أصلاً</b> — والخطأ يُحسب كخطأ الدخول (ADR-065).
    /// </summary>
    Task ConfirmPasswordAsync(int userId, string password, string wrongMessage, CancellationToken ct = default);
    Task<AuthResult> RefreshAsync(string refreshToken, IPAddress? clientAddress, CancellationToken ct = default);
    Task LogoutAsync(string refreshToken, CancellationToken ct = default);
    /// <summary>يغيّر الكلمة ويعيد <b>رمزاً جديداً</b> — بلا علامة «يجب التغيير» (G19).</summary>
    Task<AuthResult> ChangePasswordAsync(int userId, string currentPassword, string newPassword, CancellationToken ct = default);
}

public sealed class AuthService(
    AppDbContext db,
    IPasswordHasher hasher,
    IJwtTokenService tokens,
    IAuditService audit,
    ISystemControl system,
    LoginGuard guard,
    NetworkWatch watch) : IAuthService
{
    public async Task<AuthResult> LoginAsync(
        string username, string password, IPAddress? clientAddress, CancellationToken ct = default)
    {
        var key = clientAddress?.ToString();
        // 🔐 الحجز **قبل** فحص الكلمة (ADR-065) — والناجحة تُردّ فلا تُحسب على مكتبٍ كلُّه بعنوانٍ واحد.
        if (!guard.TryReserve(key))
            throw new TooManyRequestsException("محاولات دخولٍ فاشلة كثيرة من هذا الاتصال. انتظر عشر دقائق ثم حاول.");

        var failed = false;
        try
        {
            return await SignInAsync(username, password, clientAddress, () => failed = true, ct);
        }
        finally { guard.Release(key, failed); }
    }

    private async Task<AuthResult> SignInAsync(
        string username, string password, IPAddress? clientAddress, Action markFailed, CancellationToken ct)
    {
        // 🔐 من خارج الشبكة المسموح لها (ADR-071): رسالةُ الفشل واحدةٌ مهما كان السبب.
        var rules = system.Network;
        var outside = NetworkAccess.IsOutside(rules, clientAddress);
        var rejected = outside ? NetworkAccess.LoginRejected(clientAddress) : LoginLockout.WrongCredentials;
        if (outside) await watch.RecordAsync(NetworkWatch.Blocked, clientAddress, null);

        var user = await db.Users.Include(u => u.AssignedCompanies).FirstOrDefaultAsync(u => u.Username == username, ct);
        // 🔴 **وغيرُ المصرّح له من بعيد يُعامَل كالاسم المجهول تماماً — قبل فحص كلمته**: فلا تُخمَّن من الخارج كلمةُ
        //    حسابٍ لا يدخل من الخارج أصلاً، ولا يُقفل عليه حسابُه.
        if (user is null || !user.IsActive || (outside && !NetworkAccess.IsRemoteUser(rules, user.Username)))
        {
            // 🔐 **الاسم المجهول والمعطَّل يُعاملان كالموجود**: القفل نفسه والرسالة نفسها **والزمن نفسه** —
            //    وإلا عرف المهاجم أيُّ الأسماء حقيقيّ من الفرق وحده.
            markFailed();
            if (guard.UnknownLockedUntil(username) is { } decoy)
                throw new ForbiddenException(LoginLockout.Message(decoy));
            hasher.VerifyNothing(password);
            guard.UnknownFailed(username);
            throw new ValidationException(rejected);
        }

        if (LoginLockout.IsLocked(user.LockedUntil, DateTime.UtcNow))
        {
            markFailed();
            throw new ForbiddenException(LoginLockout.Message(user.LockedUntil!.Value));
        }

        if (!hasher.Verify(password, user.PasswordHash))
        {
            markFailed();
            await RegisterFailureAsync(user, ct);
            throw new ValidationException(rejected);
        }

        // ⏸️ **النظام موقوف (ADR-050) — والفحص بعد كلمة المرور لا قبلها** (`SystemAccess.RejectsSignIn`):
        //    الكلمة الخاطئة حُسبت أعلاه كالمعتاد، والصحيحة لغير السوبر أدمن تُردّ برسالة الإيقاف
        //    **بلا عدٍّ ولا رمزٍ ولا سطر «دخول»** — فالرفض بسبب الصيانة ليس محاولةً فاشلة.
        var lockdown = system.Lockdown;
        if (SystemAccess.RejectsSignIn(lockdown.Active, user.Role))
            throw new ServiceUnavailableException(lockdown.Message ?? SystemAccess.DefaultLockdownMessage);

        // نجاح: تصفير العدادات + إصدار الرموز
        await ClearFailuresAsync(user.UserId, ct);
        var result = await IssueAsync(user, ct);
        audit.Add("Login", nameof(User), user.UserId.ToString(), null, user.CompanyId);
        await db.SaveChangesAsync(ct);
        return result;
    }

    public async Task<AuthResult> RefreshAsync(string refreshToken, IPAddress? clientAddress, CancellationToken ct = default)
    {
        var hash = tokens.HashRefreshToken(refreshToken);
        var stored = await db.RefreshTokens.FirstOrDefaultAsync(t => t.TokenHash == hash, ct);
        if (stored is null || !stored.IsActive)
            throw new ForbiddenException("جلسة منتهية. سجّل الدخول مجدداً.");

        var user = await db.Users.Include(u => u.AssignedCompanies).FirstOrDefaultAsync(u => u.UserId == stored.UserId, ct);
        if (user is null || !user.IsActive)
            throw new ForbiddenException("الحساب غير متاح.");

        // ⏸️ **النظام موقوف (ADR-050): 503 قبل التدوير لا بعده** — فيبقى رمز التجديد صالحاً،
        //    ويعود المستخدم بعد الإيقاف **بجلسته نفسها** بلا دخولٍ جديد. (ولو رُدّ بـ403 لفهمه
        //    العميل «جلسة منتهية» فأخرجه — وهذا ما يُمنع هنا.)
        var lockdown = system.Lockdown;
        if (SystemAccess.RejectsSignIn(lockdown.Active, user.Role))
            throw new ServiceUnavailableException(lockdown.Message ?? SystemAccess.DefaultLockdownMessage);

        // 🔐 والعنوان كذلك **قبل التدوير** (ADR-071): مَن أخذ حاسبته إلى بيته يُمنع هناك، ويعود إلى المكتب بجلسته نفسها.
        if (NetworkAccess.Decide(system.Network, clientAddress, user.Username) == NetworkVerdict.Blocked)
            throw new NetworkBlockedException(NetworkAccess.BlockedMessage(clientAddress));

        stored.RevokedAt = DateTime.UtcNow;          // تدوير الرمز
        var result = await IssueAsync(user, ct);
        await db.SaveChangesAsync(ct);
        return result;
    }

    public async Task LogoutAsync(string refreshToken, CancellationToken ct = default)
    {
        var hash = tokens.HashRefreshToken(refreshToken);
        var stored = await db.RefreshTokens.FirstOrDefaultAsync(t => t.TokenHash == hash, ct);
        if (stored is { RevokedAt: null })
        {
            stored.RevokedAt = DateTime.UtcNow;
            await db.SaveChangesAsync(ct);
        }
    }

    public async Task<AuthResult> ChangePasswordAsync(int userId, string currentPassword, string newPassword, CancellationToken ct = default)
    {
        PasswordChangeGate.ValidateNew(currentPassword, newPassword);

        var user = await db.Users.Include(u => u.AssignedCompanies)
                       .FirstOrDefaultAsync(u => u.UserId == userId, ct)
                   ?? throw new NotFoundException("المستخدم غير موجود.");
        await EnsurePasswordAsync(user, currentPassword, "كلمة المرور الحالية غير صحيحة.", ct);

        user.PasswordHash = hasher.Hash(newPassword);
        user.MustChangePassword = false;

        audit.Add("ChangePassword", nameof(User), userId.ToString(), null, user.CompanyId);
        // ⚠️ **رمزٌ جديد بلا علامة «يجب التغيير»** — الرمز القديم يحملها فيُحجب به كلُّ شيء.
        var result = await IssueAsync(user, ct);
        await db.SaveChangesAsync(ct);

        // 🔐 **تغييرُ الكلمة يُنهي جلساتِ الأجهزة الأخرى** (G19): مَن عرف الكلمة القديمة
        //    ودخل بها — المدير الذي أعطاها مؤقتةً أو مَن اطّلع عليها — لا يبقى داخلاً بعد تغييرها.
        // ⚠️ **بعد الحفظ لا قبله**، وبلا الرمز الجديد: فشلُ هذا لا يُضيع تغييرَ الكلمة نفسه.
        var keep = tokens.HashRefreshToken(result.RefreshToken);
        var now = DateTime.UtcNow;
        await db.RefreshTokens
            .Where(t => t.UserId == userId && t.RevokedAt == null && t.TokenHash != keep)
            .ExecuteUpdateAsync(s => s.SetProperty(t => t.RevokedAt, now), ct);
        return result;
    }

    public async Task ConfirmPasswordAsync(int userId, string password, string wrongMessage, CancellationToken ct = default)
    {
        var user = await db.Users.IgnoreQueryFilters().FirstOrDefaultAsync(u => u.UserId == userId && u.IsActive, ct)
                   ?? throw new NotFoundException("المستخدم غير موجود.");
        await EnsurePasswordAsync(user, password, wrongMessage, ct);
    }

    /// <summary>
    /// 🔴 كان التخمين هنا <b>بلا حدّ</b>: مَن وجد جلسةً مفتوحة يجرّب «الكلمة الحالية» ما شاء (ADR-065).
    /// الآن تُحسب ضمن المحاولات الخمس نفسها، <b>وعند الحدّ تُنهى الجلسات كلُّها</b>.
    /// </summary>
    private async Task EnsurePasswordAsync(User user, string password, string wrongMessage, CancellationToken ct)
    {
        if (LoginLockout.IsLocked(user.LockedUntil, DateTime.UtcNow))
            throw new ForbiddenException(LoginLockout.Message(user.LockedUntil!.Value));

        if (hasher.Verify(password, user.PasswordHash))
        {
            await ClearFailuresAsync(user.UserId, ct);
            return;
        }

        if (await RegisterFailureAsync(user, ct) is not { } until)
            throw new ValidationException(wrongMessage);

        var now = DateTime.UtcNow;
        await db.RefreshTokens.Where(t => t.UserId == user.UserId && t.RevokedAt == null)
            .ExecuteUpdateAsync(s => s.SetProperty(t => t.RevokedAt, now), ct);
        throw new ForbiddenException(LoginLockout.Message(until));
    }

    /// <summary>يعدّ محاولةً فاشلة، ويعيد لحظة انتهاء القفل إن أقفلت الحساب.</summary>
    /// <remarks>
    /// 🔴 <b>أمرٌ واحد في القاعدة لا قراءةٌ ثم كتابة</b>: خمسون محاولةً متزامنة كانت تقرأ كلُّها «0»
    /// وتكتب «1» — فتُحسب محاولةً واحدة ولا يُقفل الحساب.
    /// </remarks>
    private async Task<DateTime?> RegisterFailureAsync(User user, CancellationToken ct)
    {
        var now = DateTime.UtcNow;
        DateTime? until = now + LoginLockout.Duration;
        await db.Users.IgnoreQueryFilters().Where(u => u.UserId == user.UserId)
            .ExecuteUpdateAsync(s => s
                .SetProperty(u => u.LockedUntil, u => u.FailedLoginCount + 1 >= LoginLockout.MaxFailed ? until : u.LockedUntil)
                .SetProperty(u => u.FailedLoginCount, u => u.FailedLoginCount + 1 >= LoginLockout.MaxFailed ? 0 : u.FailedLoginCount + 1), ct);

        var stored = await db.Users.IgnoreQueryFilters().AsNoTracking()
            .Where(u => u.UserId == user.UserId).Select(u => u.LockedUntil).FirstOrDefaultAsync(ct);
        if (!LoginLockout.IsLocked(stored, now)) return null;

        // السطر يكتبه مَن أقفل وحده — لا كلُّ محاولةٍ متزامنةٍ وصلت بعده.
        if (stored == until)
        {
            audit.Add("LoginLocked", nameof(User), user.UserId.ToString(), "قفل بعد محاولات فاشلة", user.CompanyId);
            await db.SaveChangesAsync(ct);
        }
        return stored;
    }

    // ⚠️ بأمرٍ مباشر: الكيان المقروء قد يحمل «0» قديمة فلا يكتبها EF فوق عدٍّ زاد بعده.
    private Task ClearFailuresAsync(int userId, CancellationToken ct)
        => db.Users.IgnoreQueryFilters()
            .Where(u => u.UserId == userId && (u.FailedLoginCount != 0 || u.LockedUntil != null))
            .ExecuteUpdateAsync(s => s
                .SetProperty(u => u.FailedLoginCount, 0)
                .SetProperty(u => u.LockedUntil, (DateTime?)null), ct);

    private async Task<AuthResult> IssueAsync(User user, CancellationToken ct)
    {
        // 🔴 **الشركة المعطَّلة تخرج من الرمز — وهنا وحدها (ADR-047).**
        //    `HttpCurrentUser.ActiveCompanyId` يفحص `AllowedCompanyIds` المشتقّة من الرمز،
        //    فإخراجُها هنا يجعل التعطيل **حارساً حقيقياً في الخادم** لا إخفاءً في الواجهة —
        //    بلا middleware جديد ولا ذاكرةِ تخبئة، وبموضعٍ واحد يمرّ منه الدخول والتجديد معاً.
        //
        // ⚠️ **وأثرُه يتأخّر إلى أوّل تجديدٍ للرمز** لمن كان داخلاً وقت التعطيل — مقبولٌ
        //    لأن التعطيل **تنظيمٌ تشغيليّ لا حاجزُ أمان**، والرموز تُدوَّر كل ساعة.
        //
        // ⚠️ **والسوبر أدمن لا يتأثّر**: `ActiveCompanyId` يعيد له الترويسة بلا فحص —
        //    وهو **مقصود**، فهو مَن يعطّل الشركة ويحتاج الدخول إليها ليديرها أو يحذفها.
        var assignedIds = user.AssignedCompanies.Select(c => c.CompanyId).ToList();
        var disabled = await db.Companies.IgnoreQueryFilters()
            .Where(c => assignedIds.Contains(c.CompanyId) && !c.IsActive)
            .Select(c => c.CompanyId)
            .ToListAsync(ct);

        var links = disabled.Count == 0
            ? user.AssignedCompanies.ToList()
            : user.AssignedCompanies.Where(c => !disabled.Contains(c.CompanyId)).ToList();

        var pair = tokens.Create(user, links);
        db.RefreshTokens.Add(new RefreshToken
        {
            UserId = user.UserId,
            TokenHash = tokens.HashRefreshToken(pair.RefreshToken),
            ExpiresAt = pair.RefreshExpires,
            CreatedAt = DateTime.UtcNow,
        });
        // SaveChanges يتم في المستدعي
        var companyIds = links.Select(c => c.CompanyId).ToList();

        // الوصول **لكل شركة** (ADR-017) — تحتاجه الواجهة لتحدّث قائمتها الجانبية عند تبديل
        // الشركة بلا إعادة دخول. الأدوار المعفاة (سوبر أدمن/رئيس) تُرسَل بكل الأقسام.
        var exempt = user.Role is UserRole.SuperAdmin or UserRole.President;
        var access = links
            .Select(c => new CompanyAccess(
                c.CompanyId,
                // `AllWithHr` للمعفَين: `All` تستثني HR عمداً لأنها الافتراض في مواضع صامتة،
                // والمعفيّ يجب أن يرى **كل** شيء.
                (exempt ? AppModule.AllWithHr : c.Modules).ToNames(),
                c.DepartmentId,
                c.CanApprove,
                c.CanManageIncoming,
                // المعفَون (سوبر أدمن/رئيس) يرون الكل بحكم دورهم — نعكس ذلك في الردّ
                // حتى لا تُظهر الواجهة علَماً مطفأً لمن هو في الواقع مُطلَق الرؤية.
                exempt || c.CanViewAllIncoming,
                exempt || c.CanManageEmployees,
                exempt || c.CanManagePayroll,
                exempt || c.CanAmendPaidPayroll,
                exempt || c.CanManageTasks))
            .ToList();

        return new AuthResult(pair.AccessToken, pair.AccessExpires, pair.RefreshToken,
            user.UserId, user.FullName, user.Username, user.Role, companyIds,
            user.MustChangePassword, access);
    }
}
