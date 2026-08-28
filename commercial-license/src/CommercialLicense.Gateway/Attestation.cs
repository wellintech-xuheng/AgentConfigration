using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.Gateway;

public sealed record AgentAttestation(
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
    byte[] Signature)
{
    public const string SignatureDomain = CommercialLicenseProtocol.AttestationSignatureDomain;

    public byte[] GetSigningPayload()
    {
        var payload = new JsonObject
        {
            ["audience"] = Audience,
            ["device_public_key"] = DevicePublicKey,
            ["expires_at"] = LicenseDocument.FormatTimestamp(ExpiresAt),
            ["gateway_identity"] = Caller,
            ["issued_at"] = LicenseDocument.FormatTimestamp(IssuedAt),
            ["license_digest"] = LicenseDigest,
            ["machine_code"] = MachineCode,
            ["nonce"] = Nonce,
            ["purpose"] = Purpose,
            ["version"] = ProtocolVersion,
        };
        var canonical = JcsCanonicalizer.CanonicalizeToUtf8(payload);
        var domain = Encoding.UTF8.GetBytes(SignatureDomain + "\0");
        var result = new byte[domain.Length + canonical.Length];
        domain.CopyTo(result, 0);
        canonical.CopyTo(result, domain.Length);
        return result;
    }
}

public sealed record AttestationExpectation(
    int ProtocolVersion,
    string Purpose,
    string Audience,
    string Nonce,
    string Caller,
    string LicenseDigest,
    string MachineCode,
    string DevicePublicKey);

public enum AttestationFailure
{
    None,
    BindingMismatch,
    Expired,
    NotYetValid,
    Replay,
    InvalidSignature,
}

public sealed record AttestationVerificationResult(bool IsValid, AttestationFailure Failure);

public interface IAttestationReplayStore
{
    bool TryConsume(string nonce, DateTimeOffset expiresAt);
}

public static class AgentAttestationVerifier
{
    public static AttestationVerificationResult Verify(
        AgentAttestation attestation,
        AttestationExpectation expected,
        byte[] devicePublicKey,
        IAttestationReplayStore replayStore,
        DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(attestation);
        ArgumentNullException.ThrowIfNull(expected);
        ArgumentNullException.ThrowIfNull(devicePublicKey);
        ArgumentNullException.ThrowIfNull(replayStore);

        if (attestation.ProtocolVersion != expected.ProtocolVersion ||
            !FixedEquals(attestation.Purpose, expected.Purpose) ||
            !FixedEquals(attestation.Audience, expected.Audience) ||
            !FixedEquals(attestation.Nonce, expected.Nonce) ||
            !FixedEquals(attestation.Caller, expected.Caller) ||
            !FixedEquals(attestation.LicenseDigest, expected.LicenseDigest) ||
            !FixedEquals(attestation.MachineCode, expected.MachineCode) ||
            !FixedEquals(attestation.DevicePublicKey, expected.DevicePublicKey))
        {
            return new(false, AttestationFailure.BindingMismatch);
        }

        var utcNow = now.ToUniversalTime();
        if (attestation.IssuedAt.ToUniversalTime() > utcNow)
            return new(false, AttestationFailure.NotYetValid);
        if (attestation.ExpiresAt.ToUniversalTime() <= utcNow ||
            attestation.ExpiresAt <= attestation.IssuedAt ||
            attestation.ExpiresAt - attestation.IssuedAt > TimeSpan.FromMinutes(2))
        {
            return new(false, AttestationFailure.Expired);
        }

        try
        {
            if (devicePublicKey.Length != 32 ||
                !Base64Url.DecodeExact(attestation.DevicePublicKey, 32).AsSpan().SequenceEqual(devicePublicKey) ||
                Base64Url.DecodeExact(attestation.Nonce, 32).Length != 32 ||
                Base64Url.DecodeExact(attestation.LicenseDigest, 32).Length != 32 ||
                !Ed25519SignatureVerifier.Verify(devicePublicKey, attestation.GetSigningPayload(), attestation.Signature))
            {
                return new(false, AttestationFailure.InvalidSignature);
            }
        }
        catch (LicenseFormatException)
        {
            return new(false, AttestationFailure.InvalidSignature);
        }

        if (!replayStore.TryConsume(attestation.Nonce, attestation.ExpiresAt))
            return new(false, AttestationFailure.Replay);
        return new(true, AttestationFailure.None);
    }

    private static bool FixedEquals(string left, string right)
    {
        var leftBytes = Encoding.UTF8.GetBytes(left ?? string.Empty);
        var rightBytes = Encoding.UTF8.GetBytes(right ?? string.Empty);
        return leftBytes.Length == rightBytes.Length && CryptographicOperations.FixedTimeEquals(leftBytes, rightBytes);
    }
}
