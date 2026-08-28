using System.Security.Cryptography;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.Gateway;

public sealed class ProductionGatewayAuthorizer
{
    private readonly IAgentLicenseClient _agent;
    private readonly IAttestationReplayStore _replayStore;
    private readonly IGatewayClock _clock;

    public ProductionGatewayAuthorizer(
        IAgentLicenseClient agent,
        IAttestationReplayStore replayStore,
        IGatewayClock clock)
    {
        _agent = agent ?? throw new ArgumentNullException(nameof(agent));
        _replayStore = replayStore ?? throw new ArgumentNullException(nameof(replayStore));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
    }

    public async Task<GatewayAuthorizationResult> AuthorizeAsync(CancellationToken cancellationToken)
    {
        try
        {
            var context = await _agent.GetLicenseContextAsync(cancellationToken).ConfigureAwait(false);
            var document = LicenseDocument.ParseStrict(context.LicenseBytes);
            if (!ProductionIssuerTrustAnchors.Verify(document).IsValid)
                return new(false, GatewayDenialReason.InvalidAttestation);
            if (!string.Equals(context.State, "valid", StringComparison.Ordinal) &&
                !string.Equals(context.State, "grace", StringComparison.Ordinal))
                return new(false, GatewayDenialReason.InvalidAttestation);

            var digest = Base64Url.Encode(SHA256.HashData(context.LicenseBytes));
            var devicePublicKey = Base64Url.Encode(document.Payload.DevicePublicKey);
            var nonce = Base64Url.Encode(RandomNumberGenerator.GetBytes(CommercialLicenseProtocol.NonceBytes));
            var challenge = new AttestationChallenge(
                CommercialLicenseProtocol.Version,
                CommercialLicenseProtocol.AttestationPurpose,
                CommercialLicenseProtocol.AttestationAudience,
                nonce,
                CommercialLicenseProtocol.GatewayIdentity,
                digest,
                document.Payload.MachineCode,
                devicePublicKey);
            var attestation = await _agent.AttestAsync(challenge, cancellationToken).ConfigureAwait(false);
            var expectation = new AttestationExpectation(
                challenge.ProtocolVersion, challenge.Purpose, challenge.Audience, challenge.Nonce,
                challenge.Caller, challenge.LicenseDigest, challenge.MachineCode, challenge.DevicePublicKey);
            var result = AgentAttestationVerifier.Verify(attestation, expectation, document.Payload.DevicePublicKey,
                _replayStore, _clock.UtcNow);
            return result.IsValid
                ? GatewayAuthorizationResult.Authorized
                : new(false, GatewayDenialReason.InvalidAttestation);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (AgentLockedHttpException)
        {
            return new(false, GatewayDenialReason.InvalidAttestation);
        }
        catch (HttpRequestException)
        {
            return new(false, GatewayDenialReason.AgentUnavailable);
        }
        catch
        {
            return new(false, GatewayDenialReason.InvalidAttestation);
        }
    }
}

public sealed class SystemGatewayClock : IGatewayClock
{
    public DateTimeOffset UtcNow => DateTimeOffset.UtcNow;
}

public sealed class InMemoryAttestationReplayStore : IAttestationReplayStore
{
    private readonly Dictionary<string, DateTimeOffset> _seen = new(StringComparer.Ordinal);
    private readonly object _sync = new();

    public bool TryConsume(string nonce, DateTimeOffset expiresAt)
    {
        lock (_sync)
        {
            var now = DateTimeOffset.UtcNow;
            foreach (var key in _seen.Where(item => item.Value <= now).Select(item => item.Key).ToArray())
                _seen.Remove(key);
            if (_seen.ContainsKey(nonce))
                return false;
            _seen.Add(nonce, expiresAt);
            return true;
        }
    }
}
