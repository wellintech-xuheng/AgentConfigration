using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Serialization;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.Gateway;

public interface IAgentLicenseClient : IAgentAttestationClient
{
    Task<AgentLicenseContext> GetLicenseContextAsync(CancellationToken cancellationToken);
    Task<AgentMachineContext> GetMachineAsync(CancellationToken cancellationToken);
    Task InstallLicenseAsync(ReadOnlyMemory<byte> license, CancellationToken cancellationToken);
}

public sealed record AgentLicenseContext(byte[] LicenseBytes, string State);
public sealed record AgentMachineContext(string MachineCode, string DevicePublicKey);

public sealed class AgentLockedHttpException : HttpRequestException
{
    public AgentLockedHttpException() : base("Windows Agent is locked.", null, System.Net.HttpStatusCode.Locked) { }
}

public sealed class HttpAgentAttestationClient : IAgentLicenseClient
{
    private const int MaximumResponseBytes = 128 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 16,
    };
    private readonly HttpClient _client;

    public HttpAgentAttestationClient(HttpClient client) =>
        _client = client ?? throw new ArgumentNullException(nameof(client));

    public async Task<AgentAttestation> AttestAsync(
        AttestationChallenge challenge,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(challenge);
        using var request = new HttpRequestMessage(HttpMethod.Post, "/v1/attest")
        {
            Content = JsonContent.Create(AgentChallengeWire.From(challenge), options: JsonOptions),
        };
        var wire = await SendJsonAsync<AgentAttestationWire>(request, cancellationToken).ConfigureAwait(false);
        return wire.ToAttestation();
    }

    public async Task<AgentLicenseContext> GetLicenseContextAsync(CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, "/v1/license-context");
        var wire = await SendJsonAsync<LicenseContextWire>(request, cancellationToken).ConfigureAwait(false);
        return new(Base64Url.Decode(wire.License), wire.State);
    }

    public async Task<AgentMachineContext> GetMachineAsync(CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, "/v1/machine");
        var wire = await SendJsonAsync<MachineContextWire>(request, cancellationToken).ConfigureAwait(false);
        _ = Base64Url.DecodeExact(wire.DevicePublicKey, 32);
        return new(wire.MachineCode, wire.DevicePublicKey);
    }

    public async Task InstallLicenseAsync(ReadOnlyMemory<byte> license, CancellationToken cancellationToken)
    {
        using var content = new ByteArrayContent(license.ToArray());
        content.Headers.ContentType = new("application/json");
        using var response = await _client.PostAsync("/v1/license/install", content, cancellationToken).ConfigureAwait(false);
        if (response.StatusCode == System.Net.HttpStatusCode.Locked)
            throw new AgentLockedHttpException();
        response.EnsureSuccessStatusCode();
    }

    private async Task<T> SendJsonAsync<T>(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        using var response = await _client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
            .ConfigureAwait(false);
        if (response.StatusCode == System.Net.HttpStatusCode.Locked)
            throw new AgentLockedHttpException();
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength is > MaximumResponseBytes)
            throw new HttpRequestException("Windows Agent response is too large.");
        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
        using var buffer = new MemoryStream();
        var chunk = new byte[8192];
        while (buffer.Length <= MaximumResponseBytes)
        {
            var remaining = MaximumResponseBytes + 1 - (int)buffer.Length;
            var read = await stream.ReadAsync(chunk.AsMemory(0, Math.Min(chunk.Length, remaining)), cancellationToken)
                .ConfigureAwait(false);
            if (read == 0)
                break;
            buffer.Write(chunk, 0, read);
        }
        if (buffer.Length > MaximumResponseBytes)
            throw new HttpRequestException("Windows Agent response is too large.");
        return JsonSerializer.Deserialize<T>(buffer.GetBuffer().AsSpan(0, (int)buffer.Length), JsonOptions)
            ?? throw new HttpRequestException("Windows Agent returned an empty JSON response.");
    }

    private sealed record AgentChallengeWire(
        int ProtocolVersion,
        string Purpose,
        string Audience,
        string Nonce,
        string Caller,
        string LicenseDigest,
        string MachineCode,
        string DevicePublicKey)
    {
        internal static AgentChallengeWire From(AttestationChallenge value) => new(
            value.ProtocolVersion,
            value.Purpose,
            value.Audience,
            value.Nonce,
            value.Caller,
            value.LicenseDigest,
            value.MachineCode,
            value.DevicePublicKey);
    }

    private sealed record AgentAttestationWire(
        int ProtocolVersion,
        string Purpose,
        string Audience,
        string Nonce,
        string Caller,
        string LicenseDigest,
        string MachineCode,
        string DevicePublicKey,
        DateTimeOffset IssuedAt,
        DateTimeOffset ExpiresAt,
        string Signature)
    {
        internal AgentAttestation ToAttestation() => new(
            ProtocolVersion,
            Purpose,
            Audience,
            Nonce,
            Caller,
            LicenseDigest,
            MachineCode,
            DevicePublicKey,
            IssuedAt,
            ExpiresAt,
            Base64Url.DecodeExact(Signature, 64));
    }

    private sealed record LicenseContextWire(string License, string State);
    private sealed record MachineContextWire(
        [property: JsonPropertyName("machine_code")] string MachineCode,
        [property: JsonPropertyName("device_public_key")] string DevicePublicKey);
}
