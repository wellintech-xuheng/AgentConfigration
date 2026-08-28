namespace CommercialLicense.Gateway.Tests;

public sealed class AgentAttestationVerifierTests
{
    [Theory]
    [InlineData(nameof(AgentAttestation.Purpose))]
    [InlineData(nameof(AgentAttestation.Audience))]
    [InlineData(nameof(AgentAttestation.Nonce))]
    [InlineData(nameof(AgentAttestation.Caller))]
    [InlineData(nameof(AgentAttestation.LicenseDigest))]
    [InlineData(nameof(AgentAttestation.DevicePublicKey))]
    [InlineData(nameof(AgentAttestation.MachineCode))]
    public void Signed_attestation_rejects_wrong_bound_field(string field)
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddSeconds(-1), now.AddSeconds(30));
        var expected = fixture.Expected;

        expected = field switch
        {
            nameof(AgentAttestation.Purpose) => expected with { Purpose = "wrong-purpose" },
            nameof(AgentAttestation.Audience) => expected with { Audience = "wrong-audience" },
            nameof(AgentAttestation.Nonce) => expected with { Nonce = GatewayTestFactory.OtherNonce },
            nameof(AgentAttestation.Caller) => expected with { Caller = "wrong-caller" },
            nameof(AgentAttestation.LicenseDigest) => expected with { LicenseDigest = GatewayTestFactory.OtherDigest },
            nameof(AgentAttestation.DevicePublicKey) => expected with { DevicePublicKey = GatewayTestFactory.OtherDeviceKey },
            nameof(AgentAttestation.MachineCode) => expected with { MachineCode = "DIFY-WIN1-OTHERMACHINECODE" },
            _ => throw new InvalidOperationException(field),
        };

        var result = AgentAttestationVerifier.Verify(
            fixture.Attestation,
            expected,
            fixture.PublicKey,
            new InMemoryReplayStore(),
            now);

        Assert.False(result.IsValid);
        Assert.Equal(AttestationFailure.BindingMismatch, result.Failure);
    }

    [Fact]
    public void Attestation_rejects_expired_time_window()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddMinutes(-2), now.AddTicks(-1));

        var result = AgentAttestationVerifier.Verify(
            fixture.Attestation,
            fixture.Expected,
            fixture.PublicKey,
            new InMemoryReplayStore(),
            now);

        Assert.False(result.IsValid);
        Assert.Equal(AttestationFailure.Expired, result.Failure);
    }

    [Fact]
    public void Attestation_rejects_not_yet_valid_issue_time()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddTicks(1), now.AddSeconds(30));

        var result = AgentAttestationVerifier.Verify(
            fixture.Attestation,
            fixture.Expected,
            fixture.PublicKey,
            new InMemoryReplayStore(),
            now);

        Assert.False(result.IsValid);
        Assert.Equal(AttestationFailure.NotYetValid, result.Failure);
    }

    [Fact]
    public void Attestation_nonce_is_single_use()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddSeconds(-1), now.AddSeconds(30));
        var replayStore = new InMemoryReplayStore();

        var first = AgentAttestationVerifier.Verify(
            fixture.Attestation, fixture.Expected, fixture.PublicKey, replayStore, now);
        var replay = AgentAttestationVerifier.Verify(
            fixture.Attestation, fixture.Expected, fixture.PublicKey, replayStore, now);

        Assert.True(first.IsValid);
        Assert.False(replay.IsValid);
        Assert.Equal(AttestationFailure.Replay, replay.Failure);
    }

    [Fact]
    public void Attestation_rejects_signature_from_a_different_device_key()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddSeconds(-1), now.AddSeconds(30));

        var result = AgentAttestationVerifier.Verify(
            fixture.Attestation,
            fixture.Expected,
            GatewayTestFactory.OtherDevicePublicKeyBytes,
            new InMemoryReplayStore(),
            now);

        Assert.False(result.IsValid);
        Assert.Equal(AttestationFailure.InvalidSignature, result.Failure);
    }
}
