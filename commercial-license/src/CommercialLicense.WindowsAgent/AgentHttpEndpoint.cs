using Dify.CommercialLicense.Core;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;

namespace Dify.CommercialLicense.WindowsAgent;

public static class CommercialLicenseAgentEndpointExtensions
{
    public static IEndpointConventionBuilder MapCommercialLicenseAgent(
        this IEndpointRouteBuilder endpoints,
        AgentLicenseAuthority authority)
    {
        ArgumentNullException.ThrowIfNull(endpoints);
        ArgumentNullException.ThrowIfNull(authority);
        return endpoints.MapPost("/v1/attest", (AgentChallengeWire request) =>
        {
            try
            {
                var nonce = Base64Url.DecodeExact(request.Nonce, CommercialLicenseProtocol.NonceBytes);
                var response = authority.Attest(new AgentChallengeRequest(
                    request.ProtocolVersion,
                    request.Purpose,
                    request.Audience,
                    nonce,
                    CommercialLicenseProtocol.GatewayIdentity));
                return Results.Json(AgentAttestationWire.From(response));
            }
            catch (Exception exception) when (exception is AgentLockedException or LicenseFormatException or AttestationException)
            {
                return Results.Json(new { error = "license_locked" }, statusCode: StatusCodes.Status423Locked);
            }
        });
    }
}

public sealed record AgentChallengeWire(
    int ProtocolVersion,
    string Purpose,
    string Audience,
    string Nonce,
    string Caller,
    string LicenseDigest,
    string MachineCode,
    string DevicePublicKey);

public sealed record AgentAttestationWire(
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
    public static AgentAttestationWire From(AgentAttestationResponse value) => new(
        value.ProtocolVersion,
        value.Purpose,
        value.Audience,
        value.Nonce,
        value.Caller,
        value.LicenseDigest,
        value.MachineCode,
        value.DevicePublicKey,
        value.IssuedAt,
        value.ExpiresAt,
        Base64Url.Encode(value.Signature));
}
