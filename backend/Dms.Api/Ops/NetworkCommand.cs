using Dms.Domain;
using Dms.Infrastructure.Services;

namespace Dms.Api.Ops;

/// <summary>
/// أمر الطوارئ للقائمة البيضاء على السيرفر (ADR-071):
/// <c>Dms.Api.exe network off</c> · <c>network status</c> (واختيارياً <c>--file &lt;مسار&gt;</c>).
/// </summary>
/// <remarks>
/// 🔑 <b>متى؟</b> حين يتغيّر عنوان إنترنت المكتب فتُمنع القائمةُ الجميعَ ومعهم المالك. الإيقاف يُبقي السطور كما هي،
/// والخدمة تلتقطه خلال ثانيتين. <b>ولا <c>on</c> هنا</b>: التفعيل من الشاشة وحدها لأن حارس قفل النفس فيها.
/// </remarks>
public static class NetworkCommand
{
    public static int Run(string[] args)
    {
        MaintenanceCommand.UseArabicConsole();
        var rest = args.Skip(1).ToList();
        string? file = null;
        var i = rest.FindIndex(a => a.Equals("--file", StringComparison.OrdinalIgnoreCase));
        if (i >= 0 && i + 1 < rest.Count) { file = rest[i + 1]; rest.RemoveRange(i, 2); }

        var verb = rest.Count == 1 ? rest[0].ToLowerInvariant() : "";
        if (verb is not ("off" or "status"))
        {
            Console.Error.WriteLine("الاستخدام: Dms.Api.exe network off | status  [--file <مسار>]");
            return 1;
        }

        var system = new SystemControl(file is null ? MaintenanceCommand.ResolveFromConfig() : Path.GetFullPath(file));
        if (verb == "off") system.SetNetwork(system.Network with { Mode = NetworkMode.Off });

        var n = system.Network;
        Console.WriteLine($"الملف: {system.FilePath}");
        Console.WriteLine($"القائمة البيضاء: {NetworkAccess.ModeLabel(n.Mode)} — {n.Entries.Count} سطر، و{n.RemoteUsers.Count} مصرّح له من أيّ مكان.");
        return 0;
    }
}
