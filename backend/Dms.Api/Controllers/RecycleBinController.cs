using Dms.Domain;
using Dms.Infrastructure.RecycleBin;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace Dms.Api.Controllers;

public sealed record RestoreDeletedRequest(string? Reason);

/// <summary>سلة المحذوفات (ADR-068) — المدير فأعلى، وحدُّ القسم والشركة في الخدمة. <b>لا نقطةَ حذفٍ نهائيّ عمداً.</b></summary>
[ApiController]
[Authorize(Roles = "SuperAdmin,President,Manager")]
[Route("api/recycle-bin")]
public sealed class RecycleBinController(IRecycleBinService bin) : ControllerBase
{
    [HttpGet]
    public Task<RecyclePage> List([FromQuery] RecycleKind? kind, [FromQuery] string? search, CancellationToken ct)
        => bin.ListAsync(kind, search, ct);

    [HttpPost("{kind}/{id:int}/restore")]
    public Task<RestoreResult> Restore(RecycleKind kind, int id, RestoreDeletedRequest req, CancellationToken ct)
        => bin.RestoreAsync(kind, id, req.Reason, ct);
}
