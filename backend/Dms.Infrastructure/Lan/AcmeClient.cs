using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dms.Infrastructure.Lan;

public sealed class AcmeException(string message) : Exception(message);

/// <summary>طلبُ شهادةٍ موثوقة من Let's Encrypt (بروتوكول ACME — RFC 8555) بإثبات HTTP-01 (ADR-073).</summary>
/// <remarks>
/// مكتوبٌ بمكتبة ‎.NET وحدها: ما نحتاجه مسارٌ واحد (دومينٌ واحد · إثباتٌ واحد)، وبرنامجٌ خارجيّ يعني شيئاً آخر يُثبَّت ويُحدَّث على السيرفر.
/// </remarks>
public sealed class AcmeClient(HttpClient http, string directoryUrl, ECDsa accountKey)
{
    private static readonly JsonSerializerOptions Compact = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };
    private JsonElement _dir;
    private string? _nonce, _kid;

    /// <summary>أقصى انتظارٍ لكل مرحلة، والفاصل بين سؤالين — يُقصَّران في الاختبار.</summary>
    public TimeSpan PollFor { get; init; } = TimeSpan.FromSeconds(90);
    public TimeSpan PollEvery { get; init; } = TimeSpan.FromSeconds(3);

    /// <param name="publish">يضع ملفّ الإثبات حيث يقرؤه العالم على <c>http://{domain}/.well-known/acme-challenge/{token}</c>.</param>
    /// <returns>السلسلة كاملةً بصيغة PEM (الشهادة ثم الوسيطة).</returns>
    public async Task<string> IssueAsync(string domain, ECDsa certKey, Func<string, string, Task> publish, CancellationToken ct)
    {
        _dir = await GetJsonAsync(directoryUrl, ct);
        var account = await PostAsync(Dir("newAccount"), new JsonObject { ["termsOfServiceAgreed"] = true }, ct);
        _kid = account.Location ?? throw new AcmeException("لم يُعد الخادم رقم الحساب.");

        var order = await PostAsync(Dir("newOrder"), new JsonObject
        {
            ["identifiers"] = new JsonArray(new JsonObject { ["type"] = "dns", ["value"] = domain }),
        }, ct);
        var orderUrl = order.Location ?? throw new AcmeException("لم يُعد الخادم رقم الطلب.");

        foreach (var url in order.Body.GetProperty("authorizations").EnumerateArray().Select(a => a.GetString()!).ToList())
        {
            var authz = (await PostAsync(url, null, ct)).Body;
            if (Status(authz) == "valid") continue; // أُثبت قبل قليل
            var challenge = authz.GetProperty("challenges").EnumerateArray()
                .FirstOrDefault(c => c.GetProperty("type").GetString() == "http-01");
            if (challenge.ValueKind == JsonValueKind.Undefined) throw new AcmeException("لا يعرض الخادم إثبات http-01 لهذا الدومين.");
            var token = challenge.GetProperty("token").GetString()!;
            // 🔐 الرمز يصير اسم ملفّ — والمواصفة تحصره في هذه الأحرف.
            if (token.Length is 0 or > 200 || token.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('-' or '_')))
                throw new AcmeException("رمزُ إثباتٍ غير صالح.");
            await publish(token, $"{token}.{Thumbprint()}");
            await PostAsync(challenge.GetProperty("url").GetString()!, [], ct);
            await WaitAsync(url, "valid", ct);
        }

        var csr = new CertificateRequest($"CN={domain}", certKey, HashAlgorithmName.SHA256);
        var san = new SubjectAlternativeNameBuilder();
        san.AddDnsName(domain);
        csr.CertificateExtensions.Add(san.Build());
        await WaitAsync(orderUrl, "ready", ct);
        await PostAsync(order.Body.GetProperty("finalize").GetString()!, new JsonObject { ["csr"] = B64(csr.CreateSigningRequest()) }, ct);
        var done = await WaitAsync(orderUrl, "valid", ct);
        return (await PostAsync(done.GetProperty("certificate").GetString()!, null, ct)).Text;
    }

    private async Task<JsonElement> WaitAsync(string url, string wanted, CancellationToken ct)
    {
        var until = DateTime.UtcNow + PollFor;
        while (true)
        {
            var body = (await PostAsync(url, null, ct)).Body;
            var status = Status(body);
            // «valid» بعد «ready»: طلبٌ سبق إتمامه.
            if (status == wanted || (wanted == "ready" && status == "valid")) return body;
            if (status is "invalid" or "expired" or "revoked" or "deactivated") throw new AcmeException(Explain(body) ?? $"رُفض الإثبات ({status}).");
            if (DateTime.UtcNow > until) throw new AcmeException($"انتهت مهلة الانتظار والحالة «{status}».");
            await Task.Delay(PollEvery, ct);
        }
    }

    private static string? Status(JsonElement e) => e.TryGetProperty("status", out var s) ? s.GetString() : null;

    /// <summary>سببُ الرفض بكلام Let's Encrypt — مدفونٌ داخل الإثبات لا في أعلى الردّ.</summary>
    private static string? Explain(JsonElement e)
    {
        if (e.ValueKind != JsonValueKind.Object) return null;
        if (e.TryGetProperty("error", out var err)) return Explain(err) ?? err.ToString();
        if (e.TryGetProperty("detail", out var d)) return d.GetString();
        return e.TryGetProperty("challenges", out var list) ? list.EnumerateArray().Select(Explain).FirstOrDefault(x => x is not null) : null;
    }

    private string Dir(string name) => _dir.GetProperty(name).GetString()!;

    private async Task<JsonElement> GetJsonAsync(string url, CancellationToken ct)
        => JsonDocument.Parse(await http.GetStringAsync(url, ct)).RootElement.Clone();

    private sealed record Reply(JsonElement Body, string Text, string? Location);

    /// <param name="payload"><c>null</c> = قراءةٌ موقَّعة (POST-as-GET).</param>
    private async Task<Reply> PostAsync(string url, JsonObject? payload, CancellationToken ct)
    {
        for (var attempt = 0; ; attempt++)
        {
            if (_nonce is null)
            {
                using var head = await http.SendAsync(new HttpRequestMessage(HttpMethod.Head, Dir("newNonce")), ct);
                TakeNonce(head);
            }
            using var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = new StringContent(Sign(url, payload), Encoding.UTF8) };
            req.Content.Headers.ContentType = new MediaTypeHeaderValue("application/jose+json");
            _nonce = null;
            using var res = await http.SendAsync(req, ct);
            TakeNonce(res);
            var text = await res.Content.ReadAsStringAsync(ct);
            JsonElement body = default;
            if (res.Content.Headers.ContentType?.MediaType?.EndsWith("json", StringComparison.Ordinal) == true && text.Length > 0)
                body = JsonDocument.Parse(text).RootElement.Clone();
            if (res.IsSuccessStatusCode) return new(body, text, res.Headers.Location?.ToString());
            // رقمٌ لمرّةٍ واحدة انتهت صلاحيته: طبيعيّ، ويُعاد بالرقم الذي جاء مع الرفض.
            if (attempt < 3 && body.ValueKind == JsonValueKind.Object && body.TryGetProperty("type", out var t)
                && t.GetString()?.EndsWith(":badNonce", StringComparison.Ordinal) == true) continue;
            throw new AcmeException(Explain(body) ?? $"ردّ خادم الشهادات {(int)res.StatusCode}.");
        }
    }

    private void TakeNonce(HttpResponseMessage r)
    {
        if (r.Headers.TryGetValues("Replay-Nonce", out var v)) _nonce = v.First();
    }

    private string Sign(string url, JsonObject? payload)
    {
        var header = new JsonObject { ["alg"] = "ES256", ["nonce"] = _nonce, ["url"] = url };
        if (_kid is null) header["jwk"] = JsonNode.Parse(Jwk()); else header["kid"] = _kid;
        var h = B64(Encoding.UTF8.GetBytes(header.ToJsonString(Compact)));
        var p = payload is null ? "" : B64(Encoding.UTF8.GetBytes(payload.ToJsonString(Compact)));
        var sig = accountKey.SignData(Encoding.ASCII.GetBytes($"{h}.{p}"), HashAlgorithmName.SHA256);
        return new JsonObject { ["protected"] = h, ["payload"] = p, ["signature"] = B64(sig) }.ToJsonString(Compact);
    }

    /// <summary>المفتاح العامّ بترتيب الحقول الذي تفرضه بصمة RFC 7638 (أبجديّ وبلا مسافات).</summary>
    private string Jwk()
    {
        var q = accountKey.ExportParameters(false).Q;
        return $$"""{"crv":"P-256","kty":"EC","x":"{{B64(q.X!)}}","y":"{{B64(q.Y!)}}"}""";
    }

    private string Thumbprint() => B64(SHA256.HashData(Encoding.UTF8.GetBytes(Jwk())));

    public static string B64(byte[] b) => Convert.ToBase64String(b).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
