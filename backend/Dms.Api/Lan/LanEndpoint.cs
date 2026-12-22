using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using Dms.Infrastructure.Lan;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.AspNetCore.StaticFiles;
using Microsoft.Extensions.FileProviders;

namespace Dms.Api.Lan;

/// <summary>منفذ الدخول المباشر (ADR-073): الواجهة والـAPI معاً على HTTPS من الخادم نفسه — كالذي يراه المتصفّح عبر الدومين.</summary>
public static class LanEndpoint
{
    /// <summary>ما يحمل الإصدار لا يُحفظ في المتصفّح — نظيرُ <c>web.config</c> في IIS.</summary>
    private static readonly HashSet<string> NoCache = new(StringComparer.OrdinalIgnoreCase)
        { "index.html", "flutter_service_worker.js", "flutter_bootstrap.js", "main.dart.js", "version.json" };

    /// <returns><c>false</c> إن لم يُفتح المنفذ — <b>والنظام يقلع بدونه</b>.</returns>
    public static bool Configure(WebApplicationBuilder builder, LanOptions lan)
    {
        if (!lan.Enabled) return false;
        if (!Directory.Exists(lan.WebRoot) || string.IsNullOrWhiteSpace(lan.CertDir))
        {
            Console.Error.WriteLine("الدخول المباشر: Lan:WebRoot أو Lan:CertDir غير صالح — تُرك متوقّفاً.");
            return false;
        }
        // 🔴 منفذٌ مشغول يُسقط Kestrel كلَّه — ومعه الدومين. فيُجرَّب أوّلاً ويُترك إن كان مشغولاً.
        try { using var probe = new TcpListener(IPAddress.Any, lan.Port) { ExclusiveAddressUse = true }; probe.Start(); }
        catch (SocketException ex)
        {
            Console.Error.WriteLine($"الدخول المباشر: المنفذ {lan.Port} مشغول ({ex.SocketErrorCode}) — تُرك متوقّفاً.");
            return false;
        }

        // ⚠️ أيُّ Listen صريح يُلغي `Urls` كلَّها ⟵ يُعاد فتح منفذ النفق هنا، على هذا الجهاز وحده كما كان.
        var urls = (builder.Configuration["Urls"] ?? "http://localhost:5080").Split(';', StringSplitOptions.RemoveEmptyEntries);
        builder.WebHost.ConfigureKestrel(o =>
        {
            foreach (var port in urls.Select(u => BindingAddress.Parse(u.Trim()).Port).Distinct()) o.ListenLocalhost(port);
            o.ListenAnyIP(lan.Port, l =>
            {
                l.Protocols = HttpProtocols.Http1AndHttp2;
                l.UseHttps(new TlsHandshakeCallbackOptions
                {
                    OnConnection = _ => ValueTask.FromResult(new SslServerAuthenticationOptions
                    {
                        // بلا شهادةٍ بعد: يُرفض هذا الاتصال وحده.
                        ServerCertificateContext = l.ApplicationServices.GetRequiredService<LanCertificate>().Context
                            ?? throw new InvalidOperationException("شهادة الدخول المباشر لم تصدر بعد."),
                    }),
                });
            });
        });
        return true;
    }

    /// <summary>ملفات الواجهة <b>على هذا المنفذ وحده</b> — وIIS يخدمها لبقيّة الطلبات كما كان.</summary>
    public static void UseWebFiles(WebApplication app, LanOptions lan)
    {
        var files = new PhysicalFileProvider(lan.WebRoot);
        var types = new FileExtensionContentTypeProvider();
        types.Mappings[".mjs"] = "text/javascript";
        types.Mappings[".wasm"] = "application/wasm";
        types.Mappings[".symbols"] = "text/plain";
        app.UseWhen(c => c.Connection.LocalPort == lan.Port, b =>
        {
            b.UseDefaultFiles(new DefaultFilesOptions { FileProvider = files, DefaultFileNames = ["index.html"] });
            // web.config لا يُخدَم: نوعٌ مجهول ⟵ 404.
            b.UseStaticFiles(new StaticFileOptions
            {
                FileProvider = files, ContentTypeProvider = types,
                OnPrepareResponse = c => { if (NoCache.Contains(c.File.Name)) c.Context.Response.Headers.CacheControl = "no-cache"; },
            });
        });
    }
}
