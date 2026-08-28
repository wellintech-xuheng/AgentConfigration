using Dify.CommercialLicense.Core;

namespace CommercialLicense.Core.Tests;

public sealed class TrustedTimeTests
{
    private static readonly TimeSpan RollbackTolerance = TimeSpan.FromMinutes(5);

    [Fact]
    public void Signed_state_round_trips_and_preserves_sequence_and_utc_time()
    {
        var lastSeen = DateTimeOffset.Parse("2026-08-26T08:00:00Z");
        var encoded = TrustedTimeStateCodec.Encode(lastSeen, 42, TestLicenseFactory.TestOnlyPrivateSeed);

        var decoded = TrustedTimeStateCodec.DecodeAndVerify(encoded, TestLicenseFactory.TestOnlyPublicKey);

        Assert.Equal(lastSeen, decoded.LastSeenUtc);
        Assert.Equal(42, decoded.Sequence);
    }

    [Fact]
    public void Missing_or_tampered_initialized_state_is_rejected()
    {
        Assert.Throws<TrustedTimeStateException>(() =>
            TrustedTimeStateCodec.DecodeAndVerify([], TestLicenseFactory.TestOnlyPublicKey));

        var encoded = TrustedTimeStateCodec.Encode(
            DateTimeOffset.Parse("2026-08-26T08:00:00Z"), 1, TestLicenseFactory.TestOnlyPrivateSeed);
        encoded[^1] ^= 0x01;

        Assert.Throws<TrustedTimeStateException>(() =>
            TrustedTimeStateCodec.DecodeAndVerify(encoded, TestLicenseFactory.TestOnlyPublicKey));
    }

    [Fact]
    public void Rollback_more_than_five_minutes_locks_but_exact_boundary_is_allowed()
    {
        var state = new TrustedTimeState(DateTimeOffset.Parse("2026-08-26T08:00:00Z"), 7);

        Assert.Equal(TrustedTimeResult.Valid, TrustedTimePolicy.Evaluate(state.LastSeenUtc.AddMinutes(-5), state, RollbackTolerance));
        Assert.Equal(TrustedTimeResult.ClockRollback, TrustedTimePolicy.Evaluate(state.LastSeenUtc.AddMinutes(-5).AddTicks(-1), state, RollbackTolerance));
    }

    [Fact]
    public void Successful_observation_only_moves_trusted_time_forward()
    {
        var state = new TrustedTimeState(DateTimeOffset.Parse("2026-08-26T08:00:00Z"), 7);

        var equalOrBehind = TrustedTimePolicy.Advance(state.LastSeenUtc.AddMinutes(-2), state, RollbackTolerance);
        var ahead = TrustedTimePolicy.Advance(state.LastSeenUtc.AddMinutes(2), state, RollbackTolerance);

        Assert.Equal(state.LastSeenUtc, equalOrBehind.LastSeenUtc);
        Assert.Equal(state.Sequence, equalOrBehind.Sequence);
        Assert.Equal(state.LastSeenUtc.AddMinutes(2), ahead.LastSeenUtc);
        Assert.Equal(state.Sequence + 1, ahead.Sequence);
    }
}
