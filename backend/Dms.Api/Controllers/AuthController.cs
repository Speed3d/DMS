using Dms.Api.Dtos;
using Dms.Api.Middleware;
using Dms.Domain;
using Dms.Infrastructure.Auth;
using Dms.Infrastructure.Services;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Dms.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public sealed class AuthController(IAuthService auth, ICurrentUser current) : ControllerBase
{
    [AllowAnonymous]
    [HttpPost("login")]
    public async Task<ActionResult<AuthResponse>> Login(LoginRequest req, CancellationToken ct)
    {
        var r = await auth.LoginAsync(req.Username, req.Password,
            ClientAddress.Of(HttpContext), ct);
        return Map(r);
    }

    [AllowAnonymous]
    [HttpPost("refresh")]
    public async Task<ActionResult<AuthResponse>> Refresh(RefreshRequest req, CancellationToken ct)
    {
        var r = await auth.RefreshAsync(req.RefreshToken, ClientAddress.Of(HttpContext), ct);
        return Map(r);
    }

    [Authorize]
    [HttpPost("logout")]
    public async Task<IActionResult> Logout(RefreshRequest req, CancellationToken ct)
    {
        await auth.LogoutAsync(req.RefreshToken, ct);
        return NoContent();
    }

    [Authorize]
    [HttpGet("me")]
    public ActionResult<MeResponse> Me()
        => new MeResponse(current.UserId!.Value, User.Identity!.Name ?? "",
            User.Identity!.Name ?? "", current.Role!.Value, current.AllowedCompanyIds, current.CanApprove,
            current.AllowedModules.ToNames(), current.DepartmentId, current.CanManageIncoming,
            current.CanViewAllIncoming, current.CanManageEmployees, current.CanManagePayroll,
            current.CanAmendPaidPayroll, current.CanManageTasks);

    [Authorize]
    [HttpPost("change-password")]
    public async Task<ActionResult<AuthResponse>> ChangePassword(ChangePasswordRequest req, CancellationToken ct)
    {
        // ⚠️ **يعيد رمزاً جديداً** (كان 204): الرمز القديم يحمل «يجب التغيير» فيُحجب به كلُّ شيء
        //    بعد G19 — والعميل يستبدله بهذا فيكمل بلا دخولٍ جديد.
        var result = await auth.ChangePasswordAsync(current.UserId!.Value, req.CurrentPassword, req.NewPassword, ct);
        return Map(result);
    }

    /// <summary>يفتح شاشةً أقفلها الخمول (ADR-069) — كلمةُ صاحب الجلسة نفسه.</summary>
    /// <remarks>
    /// 🔐 الخطأ <b>يُحسب ضمن المحاولات الخمس</b> كخطأ الدخول، وعند الحدّ تُنهى جلساته — وإلا صار القفلُ بابَ تخمين.
    /// ⚠️ والخطأ 400 لا 401: 401 تعني للعميل «انتهى الرمز» فيجدّده ويعيد المحاولة، فتُحسب مرّتين.
    /// </remarks>
    [Authorize]
    [HttpPost("unlock")]
    public async Task<IActionResult> Unlock(UnlockRequest req, CancellationToken ct)
    {
        if (string.IsNullOrEmpty(req.Password)) throw new ValidationException("اكتب كلمة المرور.");
        await auth.ConfirmPasswordAsync(current.UserId!.Value, req.Password, "كلمة المرور غير صحيحة.", ct);
        return NoContent();
    }

    private static AuthResponse Map(AuthResult r) => new(
        r.AccessToken, r.AccessExpires, r.RefreshToken, r.UserId, r.FullName,
        r.Username, r.Role, r.CompanyIds, r.MustChangePassword, r.Companies);
}
