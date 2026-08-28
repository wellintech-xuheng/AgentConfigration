using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class NonceReplayCacheTests
{
    [Fact]
    public void TryConsume_IsSingleUseWithinTtl()
    {
        var cache = new NonceReplayCache(TimeSpan.FromMinutes(2));
        var nonce = Enumerable.Repeat((byte)0x42, 32).ToArray();
        var now = new DateTimeOffset(2026, 8, 26, 1, 2, 3, TimeSpan.Zero);

        Assert.True(cache.TryConsume(nonce, now));
        Assert.False(cache.TryConsume(nonce, now.AddSeconds(119)));
    }

    [Fact]
    public void TryConsume_AfterTtlAllowsFreshChallengeWithSameBytes()
    {
        var cache = new NonceReplayCache(TimeSpan.FromMinutes(2));
        var nonce = Enumerable.Repeat((byte)0x42, 32).ToArray();
        var now = new DateTimeOffset(2026, 8, 26, 1, 2, 3, TimeSpan.Zero);

        Assert.True(cache.TryConsume(nonce, now));
        Assert.True(cache.TryConsume(nonce, now.AddMinutes(2)));
    }

    [Fact]
    public void TryConsume_ScopesNonceByBytesNotArrayIdentity()
    {
        var cache = new NonceReplayCache(TimeSpan.FromMinutes(2));
        var first = Enumerable.Range(0, 32).Select(value => (byte)value).ToArray();
        var copy = first.ToArray();
        var now = new DateTimeOffset(2026, 8, 26, 1, 2, 3, TimeSpan.Zero);

        Assert.True(cache.TryConsume(first, now));
        Assert.False(cache.TryConsume(copy, now.AddSeconds(1)));
    }
}
