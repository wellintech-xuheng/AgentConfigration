using System.Security.Cryptography;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.Gateway;

public sealed record AttestationChallenge(
    int ProtocolVersion,
    string Purpose,
    string Audience,
    string Nonce,
    string Caller,
    string LicenseDigest,
    string MachineCode,
    string DevicePublicKey);

public interface IAgentAttestationClient
{
    Task<AgentAttestation> AttestAsync(AttestationChallenge challenge, CancellationToken cancellationToken);
}

public interface IGatewayClock
{
    DateTimeOffset UtcNow { get; }
}

public sealed record GatewayAuthorizationBinding(
    string Purpose,
    string Audience,
    string LicenseDigest,
    string MachineCode,
    string DevicePublicKey);

public enum GatewayDenialReason
{
    None,
    AgentUnavailable,
    InvalidAttestation,
}

public sealed record GatewayAuthorizationResult(bool IsAuthorized, GatewayDenialReason DenialReason)
{
    public static GatewayAuthorizationResult Authorized { get; } = new(true, GatewayDenialReason.None);
}

public sealed class GatewayAuthorizer
{
    private const string GatewayIdentity = "commercial-license-gateway";
    private readonly IAgentAttestationClient _agent;
    private readonly IAttestationReplayStore _replayStore;
    private readonly IGatewayClock _clock;
    private readonly GatewayAuthorizationBinding _binding;

    public GatewayAuthorizer(
        IAgentAttestationClient agent,
        IAttestationReplayStore replayStore,
        IGatewayClock clock,
        GatewayAuthorizationBinding binding)
    {
        _agent = agent ?? throw new ArgumentNullException(nameof(agent));
        _replayStore = replayStore ?? throw new ArgumentNullException(nameof(replayStore));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        _binding = binding ?? throw new ArgumentNullException(nameof(binding));
    }

    public async Task<GatewayAuthorizationResult> AuthorizeAsync(
        string method,
        string path,
        CancellationToken cancellationToken)
    {
        if (RecoveryRoutePolicy.IsAllowedWhileLocked(method, path))
            return GatewayAuthorizationResult.Authorized;

        var nonceBytes = RandomNumberGenerator.GetBytes(32);
        var nonce = Base64Url.Encode(nonceBytes);
        var challenge = new AttestationChallenge(
            1,
            _binding.Purpose,
            _binding.Audience,
            nonce,
            GatewayIdentity,
            _binding.LicenseDigest,
            _binding.MachineCode,
            _binding.DevicePublicKey);

        AgentAttestation attestation;
        try
        {
            attestation = await _agent.AttestAsync(challenge, cancellationToken).ConfigureAwait(false);
        }
        catch (HttpRequestException)
        {
            return new(false, GatewayDenialReason.AgentUnavailable);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return new(false, GatewayDenialReason.AgentUnavailable);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch
        {
            return new(false, GatewayDenialReason.InvalidAttestation);
        }

        try
        {
            var publicKey = Base64Url.DecodeExact(_binding.DevicePublicKey, 32);
            var expected = new AttestationExpectation(
                challenge.ProtocolVersion,
                challenge.Purpose,
                challenge.Audience,
                challenge.Nonce,
                challenge.Caller,
                challenge.LicenseDigest,
                challenge.MachineCode,
                challenge.DevicePublicKey);
            var verification = AgentAttestationVerifier.Verify(
                attestation,
                expected,
                publicKey,
                _replayStore,
                _clock.UtcNow);
            return verification.IsValid
                ? GatewayAuthorizationResult.Authorized
                : new(false, GatewayDenialReason.InvalidAttestation);
        }
        catch
        {
            return new(false, GatewayDenialReason.InvalidAttestation);
        }
    }
}
