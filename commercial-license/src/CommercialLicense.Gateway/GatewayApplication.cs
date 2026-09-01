using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.Gateway;

public sealed record GatewayRuntime(IAgentLicenseClient Agent, ProductionGatewayAuthorizer Authorizer);

public static class GatewayApplication
{
    public static WebApplication Build(GatewayRuntime runtime, string[]? args = null)
    {
        ArgumentNullException.ThrowIfNull(runtime);
        var builder = WebApplication.CreateBuilder(args ?? []);
        builder.WebHost.ConfigureKestrel(options => options.Limits.MaxRequestBodySize = 64 * 1024);
        var application = builder.Build();
        application.MapGet("/health/live", () => Results.Json(new { status = "ok" }));
        application.MapGet("/license", () => Results.Content(LicensePage, "text/html; charset=utf-8"));
        application.MapGet("/license/machine", async (CancellationToken token) =>
        {
            try { return Results.Json(await runtime.Agent.GetMachineAsync(token).ConfigureAwait(false)); }
            catch (Exception exception)
            {
                application.Logger.LogWarning(exception, "Unable to read the commercial license machine identity.");
                return Results.Json(new { state = "agent_unavailable" }, statusCode: 503);
            }
        });
        application.MapGet("/license/status", async (CancellationToken token) =>
        {
            try
            {
                var context = await runtime.Agent.GetLicenseContextAsync(token).ConfigureAwait(false);
                var document = LicenseDocument.ParseStrict(context.LicenseBytes);
                if (!ProductionIssuerTrustAnchors.Verify(document).IsValid)
                    return Results.Json(new { state = "invalid" }, statusCode: 423);
                return Results.Json(new
                {
                    state = context.State,
                    license_id = document.Payload.LicenseId,
                    customer = document.Payload.Customer,
                    expires_at = document.Payload.ExpiresAt,
                    grace_ends_at = GraceEndsAt(document.Payload.ExpiresAt, document.Payload.GraceDays),
                    machine_code = document.Payload.MachineCode,
                });
            }
            catch (Exception exception)
            {
                application.Logger.LogWarning(exception, "Unable to read the commercial license status.");
                return Results.Json(new { state = "locked" }, statusCode: 423);
            }
        });
        application.MapPost("/license/upload", async (HttpRequest request, CancellationToken token) =>
        {
            if (!string.Equals(request.ContentType?.Split(';', 2)[0].Trim(), "application/json", StringComparison.OrdinalIgnoreCase) ||
                request.ContentLength is null or <= 0 or > 64 * 1024)
                return Results.BadRequest(new { error = "invalid_upload" });
            var candidate = await ReadBoundedAsync(request.Body, 64 * 1024, token).ConfigureAwait(false);
            if (candidate is null || candidate.Length != request.ContentLength.Value)
                return Results.BadRequest(new { error = "length_mismatch" });
            try
            {
                var document = LicenseDocument.ParseStrict(candidate);
                if (!ProductionIssuerTrustAnchors.Verify(document).IsValid)
                    return Results.BadRequest(new { error = "invalid_license" });
                var machine = await runtime.Agent.GetMachineAsync(token).ConfigureAwait(false);
                if (!string.Equals(document.Payload.MachineCode, machine.MachineCode, StringComparison.Ordinal) ||
                    !string.Equals(Base64Url.Encode(document.Payload.DevicePublicKey), machine.DevicePublicKey, StringComparison.Ordinal))
                    return Results.BadRequest(new { error = "binding_mismatch" });
                await runtime.Agent.InstallLicenseAsync(candidate, token).ConfigureAwait(false);
                return Results.NoContent();
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
            catch (HttpRequestException) { return Results.Json(new { error = "agent_unavailable" }, statusCode: 503); }
            catch { return Results.BadRequest(new { error = "invalid_license" }); }
        });
        application.MapMethods("/internal/authorize", ["GET", "POST"], async (HttpRequest request,
            CancellationToken token) =>
        {
            if (!string.Equals(request.Headers["X-Commercial-License-Internal"], "1", StringComparison.Ordinal))
                return Results.NotFound();
            var result = await runtime.Authorizer.AuthorizeAsync(token).ConfigureAwait(false);
            return result.IsAuthorized
                ? Results.NoContent()
                // Nginx auth_request accepts only 2xx, 401, or 403. Every
                // fail-closed denial must therefore be represented as 403;
                // returning 503 here is converted by Nginx into a public 500.
                : Results.StatusCode(StatusCodes.Status403Forbidden);
        });
        return application;
    }

    private static DateTimeOffset? GraceEndsAt(DateTimeOffset? expiresAt, int graceDays)
    {
        if (expiresAt is null)
            return null;
        try { return expiresAt.Value.AddDays(graceDays); }
        catch (ArgumentOutOfRangeException) { return DateTimeOffset.MaxValue; }
    }

    private static async Task<byte[]?> ReadBoundedAsync(Stream stream, int maximumBytes,
        CancellationToken cancellationToken)
    {
        using var buffer = new MemoryStream(maximumBytes);
        var chunk = new byte[8192];
        while (buffer.Length <= maximumBytes)
        {
            var remaining = maximumBytes + 1 - (int)buffer.Length;
            var read = await stream.ReadAsync(chunk.AsMemory(0, Math.Min(chunk.Length, remaining)), cancellationToken)
                .ConfigureAwait(false);
            if (read == 0)
                return buffer.ToArray();
            buffer.Write(chunk, 0, read);
        }
        return null;
    }

    private const string LicensePage = """
<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>产品授权</title><style>body{font-family:system-ui,sans-serif;background:#f7f8fa;margin:0;display:grid;place-items:center;min-height:100vh;color:#1f2937}.card{background:#fff;border:1px solid #e5e7eb;border-radius:14px;padding:32px;width:min(560px,calc(100% - 48px));box-shadow:0 8px 28px #0000000d}button{background:#2563eb;color:#fff;border:0;border-radius:8px;padding:10px 18px;cursor:pointer}input{margin:18px 0;width:100%}.muted{color:#6b7280;font-size:14px}.identity{background:#f3f4f6;border-radius:8px;padding:12px;margin:18px 0;overflow-wrap:anywhere}.identity strong{display:block;margin-top:8px}.identity code{font-size:12px}</style></head>
<body><main class="card"><h1>产品授权</h1><p class="muted">将下列机器信息提供给授权签发方，然后上传与本机匹配的授权文件。</p><section class="identity" aria-live="polite"><strong>机器码</strong><code id="machine">正在读取…</code><strong>设备公钥</strong><code id="device">正在读取…</code></section><input id="file" type="file" accept="application/json,.json"><button id="upload">上传并验证</button><p id="result" aria-live="polite"></p></main>
<script>const result=document.getElementById('result');fetch('/license/machine').then(x=>{if(!x.ok)throw Error('agent unavailable');return x.json()}).then(x=>{document.getElementById('machine').textContent=x.machineCode||x.machine_code;document.getElementById('device').textContent=x.devicePublicKey||x.device_public_key}).catch(()=>{document.getElementById('machine').textContent='读取失败，请确认 Windows 授权服务正在运行';document.getElementById('device').textContent='-' });document.getElementById('upload').onclick=async()=>{const f=document.getElementById('file').files[0];if(!f){result.textContent='请先选择授权文件';return}result.textContent='正在验证…';try{const x=await fetch('/license/upload',{method:'POST',headers:{'Content-Type':'application/json'},body:f});result.textContent=x.ok?'授权成功，请刷新页面':'授权失败：'+await x.text()}catch(e){result.textContent='上传失败：'+e.message}}</script></body></html>
""";
}
