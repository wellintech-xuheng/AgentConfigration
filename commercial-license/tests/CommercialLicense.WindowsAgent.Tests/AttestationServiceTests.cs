using System.Text;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class AttestationServiceTests
{
    [Fact]
    public void Create_IncludesAllBoundFieldsAndSignsDomainSeparatedPayload()
    {
        var machine = MachineIdentity.Create(
            "11111111-1111-4111-8111-111111111111",
            "22222222-2222-4222-8222-222222222222",
            "BOARD-ABC-123");
        var signer = new TestDeviceSigner();
        var replayCache = new NonceReplayCache(TimeSpan.FromMinutes(2));
        var service = new AttestationService(machine, signer, replayCache, TimeSpan.FromSeconds(30));
        byte[] nonce = Enumerable.Range(0, 32).Select(value => (byte)value).ToArray();
        byte[] licenseDigest = Enumerable.Repeat((byte)0xA5, 32).ToArray();
        var now = new DateTimeOffset(2026, 8, 26, 1, 2, 3, TimeSpan.Zero);

        var result = service.Create(
            new AttestationRequest(
                "dify-commercial-gateway",
                "gateway-instance-7",
                nonce,
                licenseDigest),
            now);

        var payload = JsonNode.Parse(result.PayloadBytes)!.AsObject();
        Assert.Equal(
            new[]
            {
                "audience", "device_public_key", "expires_at", "gateway_identity", "issued_at",
                "license_digest", "machine_code", "nonce", "purpose", "version",
            },
            payload.Select(item => item.Key).Order(StringComparer.Ordinal));
        Assert.Equal(1, payload["version"]!.GetValue<int>());
        Assert.Equal("host-attestation", payload["purpose"]!.GetValue<string>());
        Assert.Equal("dify-commercial-gateway", payload["audience"]!.GetValue<string>());
        Assert.Equal("gateway-instance-7", payload["gateway_identity"]!.GetValue<string>());
        Assert.Equal(Base64Url.Encode(nonce), payload["nonce"]!.GetValue<string>());
        Assert.Equal(Base64Url.Encode(licenseDigest), payload["license_digest"]!.GetValue<string>());
        Assert.Equal(machine.MachineCode, payload["machine_code"]!.GetValue<string>());
        Assert.Equal(Base64Url.Encode(TestDeviceKey.PublicKey), payload["device_public_key"]!.GetValue<string>());
        Assert.Equal("2026-08-26T01:02:03Z", payload["issued_at"]!.GetValue<string>());
        Assert.Equal("2026-08-26T01:02:33Z", payload["expires_at"]!.GetValue<string>());
        Assert.Equal(result.PayloadBytes, JcsCanonicalizer.CanonicalizeToUtf8(payload));

        Assert.True(TestDeviceKey.Verify(result.SigningInput, result.Signature));
        Assert.False(TestDeviceKey.Verify(result.PayloadBytes, result.Signature));
        Assert.StartsWith(
            AttestationService.SignatureDomain + "\0",
            Encoding.UTF8.GetString(result.SigningInput),
            StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(16)]
    [InlineData(31)]
    public void Create_WhenNonceHasLessThan256Bits_Rejects(int length)
    {
        var service = CreateService();
        var request = new AttestationRequest(
            "dify-commercial-gateway",
            "gateway-instance-7",
            new byte[length],
            new byte[32]);

        Assert.Throws<AttestationException>(() => service.Create(request, DateTimeOffset.UtcNow));
    }

    [Fact]
    public void Create_WhenNonceIsReplayedWithinTtl_RejectsSecondUse()
    {
        var service = CreateService();
        var now = new DateTimeOffset(2026, 8, 26, 1, 2, 3, TimeSpan.Zero);
        var request = new AttestationRequest(
            "dify-commercial-gateway",
            "gateway-instance-7",
            Enumerable.Repeat((byte)0x22, 32).ToArray(),
            Enumerable.Repeat((byte)0x33, 32).ToArray());

        service.Create(request, now);

        Assert.Throws<AttestationException>(() => service.Create(request, now.AddSeconds(30)));
    }

    private static AttestationService CreateService()
    {
        var machine = MachineIdentity.Create(
            "11111111-1111-4111-8111-111111111111",
            "22222222-2222-4222-8222-222222222222",
            "BOARD-ABC-123");
        return new AttestationService(
            machine,
            new TestDeviceSigner(),
            new NonceReplayCache(TimeSpan.FromMinutes(2)),
            TimeSpan.FromSeconds(30));
    }
}
