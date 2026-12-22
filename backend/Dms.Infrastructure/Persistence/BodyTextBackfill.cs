using Dms.Domain;
using Microsoft.EntityFrameworkCore;

namespace Dms.Infrastructure.Persistence;

/// <summary>
/// ترقية المخطّط <b>ثم</b> تعبئة نصّ المتن للكتب التي سبقت العمود (ADR-067).
/// </summary>
/// <remarks>
/// 🔴 <b>كلُّ مَن يرقّي المخطّط يناديها</b> — الإقلاع والاستعادتان: نسخةٌ قديمة تُستعاد بلا هذا العمود،
/// فتبقى كتبُها خارج البحث في المتن صامتةً حتى تُعدَّل. ولا تُكتب في المهاجرة: استخراج النصّ من HTML والجداول كودٌ لا SQL.
/// </remarks>
public static class BodyTextBackfill
{
    public static async Task MigrateAndBackfillAsync(this AppDbContext db, CancellationToken ct = default)
    {
        await db.Database.MigrateAsync(ct);

        while (true)
        {
            var batch = await db.OutgoingBooks.IgnoreQueryFilters().AsNoTracking()
                .Where(b => b.BodySearch == null).OrderBy(b => b.OutgoingId).Take(100)
                .Select(b => new { b.OutgoingId, b.BodyHtml }).ToListAsync(ct);
            if (batch.Count == 0) return;
            foreach (var b in batch)
            {
                var text = OutgoingBodyText.ForSearch(b.BodyHtml);
                await db.OutgoingBooks.IgnoreQueryFilters().Where(x => x.OutgoingId == b.OutgoingId)
                    .ExecuteUpdateAsync(s => s.SetProperty(x => x.BodySearch, text), ct);
            }
        }
    }
}
