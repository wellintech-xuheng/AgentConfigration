using System.Security.Cryptography;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace CommercialLicense.Gateway.Tests;

internal static class GatewayTestFactory
{
    internal static readonly byte[] DeviceSeed = Convert.FromHexString(
        "4CCD089B28FF96DA9DB6C346EC114E0F5B8A319F35ABA624DA8CF6ED4FB8A6FB");

    internal static readonly byte[] DevicePublicKeyBytes = PublicKeyFromSeed(DeviceSeed);

    internal static readonly byte[] OtherDevicePublicKeyBytes = Convert.FromHexString(
        "D75A980182B10AB7D54BFED3C964073A0EE172F3DAA62325AF021A68F707511A");

    internal const string OtherNonce = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB";
    internal const string OtherDigest = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC";
    internal const string OtherDeviceKey = "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo";

    internal static GatewayAuthorizer CreateAuthorizer(
        IGatewayClock? clock = null,
        IAgentAttestationClient? agent = null,
        byte[]? devicePublicKey = null) =>
        new(
            agent ?? new ThrowingAgentClient(new HttpRequestException("No attestation configured.")),
            new InMemoryReplayStore(),
            clock ?? new FixedGatewayClock(new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero)),
            new GatewayAuthorizationBinding(
                Purpose: "gateway-authorize",
                Audience: "dify-commercial-gateway",
                LicenseDigest: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                MachineCode: "DIFY-WIN1-TESTMACHINECODE",
                DevicePublicKey: Base64Url.Encode(devicePublicKey ?? PublicKeyFromSeed(DeviceSeed))));

    internal static LicenseUploadService CreateUploadService(
        ILicenseStore? store = null,
        ILicenseCandidateValidator? validator = null,
        int maximumUploadBytes = 64 * 1024) =>
        new(
            store ?? new RecordingLicenseStore([]),
            validator ?? new StaticCandidateValidator(true),
            maximumUploadBytes);

    internal static SignedAttestationFixture CreateSignedAttestation(
        DateTimeOffset issuedAt,
        DateTimeOffset expiresAt)
    {
        var publicKey = PublicKeyFromSeed(DeviceSeed);
        var attestation = new AgentAttestation(
            ProtocolVersion: 1,
            Purpose: "gateway-authorize",
            Audience: "dify-commercial-gateway",
            Nonce: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            Caller: "commercial-license-gateway",
            LicenseDigest: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
            MachineCode: "DIFY-WIN1-TESTMACHINECODE",
            DevicePublicKey: Base64Url.Encode(publicKey),
            IssuedAt: issuedAt,
            ExpiresAt: expiresAt,
            Signature: []);

        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(DeviceSeed, 0));
        var payload = attestation.GetSigningPayload();
        signer.BlockUpdate(payload, 0, payload.Length);
        attestation = attestation with { Signature = signer.GenerateSignature() };

        var expected = new AttestationExpectation(
            ProtocolVersion: attestation.ProtocolVersion,
            Purpose: attestation.Purpose,
            Audience: attestation.Audience,
            Nonce: attestation.Nonce,
            Caller: attestation.Caller,
            LicenseDigest: attestation.LicenseDigest,
            MachineCode: attestation.MachineCode,
            DevicePublicKey: attestation.DevicePublicKey);

        return new SignedAttestationFixture(attestation, expected, publicKey);
    }

    internal static AgentAttestation SignChallenge(
        AttestationChallenge challenge,
        DateTimeOffset issuedAt,
        DateTimeOffset expiresAt)
    {
        var attestation = new AgentAttestation(
            ProtocolVersion: challenge.ProtocolVersion,
            Purpose: challenge.Purpose,
            Audience: challenge.Audience,
            Nonce: challenge.Nonce,
            Caller: challenge.Caller,
            LicenseDigest: challenge.LicenseDigest,
            MachineCode: challenge.MachineCode,
            DevicePublicKey: challenge.DevicePublicKey,
            IssuedAt: issuedAt,
            ExpiresAt: expiresAt,
            Signature: []);
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(DeviceSeed, 0));
        var payload = attestation.GetSigningPayload();
        signer.BlockUpdate(payload, 0, payload.Length);
        return attestation with { Signature = signer.GenerateSignature() };
    }

    private static byte[] PublicKeyFromSeed(byte[] seed) =>
        new Ed25519PrivateKeyParameters(seed, 0).GeneratePublicKey().GetEncoded();
}

internal sealed record SignedAttestationFixture(
    AgentAttestation Attestation,
    AttestationExpectation Expected,
    byte[] PublicKey);

internal sealed class FixedGatewayClock(DateTimeOffset utcNow) : IGatewayClock
{
    public DateTimeOffset UtcNow { get; } = utcNow;
}

internal sealed class ThrowingAgentClient(Exception exception) : IAgentAttestationClient
{
    public Task<AgentAttestation> AttestAsync(AttestationChallenge challenge, CancellationToken cancellationToken) =>
        Task.FromException<AgentAttestation>(exception);
}

internal sealed class StaticAgentClient(AgentAttestation attestation) : IAgentAttestationClient
{
    public Task<AgentAttestation> AttestAsync(AttestationChallenge challenge, CancellationToken cancellationToken) =>
        Task.FromResult(attestation);
}

internal sealed class CountingAgentClient : IAgentAttestationClient
{
    public int CallCount { get; private set; }

    public Task<AgentAttestation> AttestAsync(AttestationChallenge challenge, CancellationToken cancellationToken)
    {
        CallCount++;
        throw new InvalidOperationException("Recovery routes must not call the agent.");
    }
}

internal sealed class ChallengeSigningAgentClient(DateTimeOffset now) : IAgentAttestationClient
{
    public List<AttestationChallenge> Challenges { get; } = [];

    public Task<AgentAttestation> AttestAsync(AttestationChallenge challenge, CancellationToken cancellationToken)
    {
        Challenges.Add(challenge);
        return Task.FromResult(GatewayTestFactory.SignChallenge(
            challenge,
            now.AddSeconds(-1),
            now.AddSeconds(30)));
    }
}

internal sealed class CancellationAwareAgentClient : IAgentAttestationClient
{
    public async Task<AgentAttestation> AttestAsync(
        AttestationChallenge challenge,
        CancellationToken cancellationToken)
    {
        await Task.Delay(Timeout.InfiniteTimeSpan, cancellationToken);
        throw new InvalidOperationException("Unreachable after cancellation.");
    }
}

internal sealed class InMemoryReplayStore : IAttestationReplayStore
{
    private readonly HashSet<string> _consumed = new(StringComparer.Ordinal);

    public bool TryConsume(string nonce, DateTimeOffset expiresAt) => _consumed.Add(nonce);
}

internal sealed class RecordingLicenseStore(byte[] current) : ILicenseStore
{
    public byte[] Current { get; private set; } = current.ToArray();
    public int ReplaceCount { get; private set; }

    public Task ReplaceAtomicallyAsync(ReadOnlyMemory<byte> license, CancellationToken cancellationToken)
    {
        Current = license.ToArray();
        ReplaceCount++;
        return Task.CompletedTask;
    }
}

internal sealed class StaticCandidateValidator(bool isValid) : ILicenseCandidateValidator
{
    public int ValidationCount { get; private set; }

    public Task<bool> IsValidAsync(ReadOnlyMemory<byte> candidate, CancellationToken cancellationToken)
    {
        ValidationCount++;
        return Task.FromResult(isValid);
    }
}

internal sealed class ThrowOnReadStream : Stream
{
    public override bool CanRead => true;
    public override bool CanSeek => false;
    public override bool CanWrite => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override void Flush() { }
    public override int Read(byte[] buffer, int offset, int count) => throw new InvalidOperationException("oversized body must not be read");
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();
    public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
}
