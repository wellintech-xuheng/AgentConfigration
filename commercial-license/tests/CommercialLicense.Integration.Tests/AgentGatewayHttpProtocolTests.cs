using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.Gateway;
using Dify.CommercialLicense.WindowsAgent;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;

namespace CommercialLicense.Integration.Tests;

public sealed class AgentGatewayHttpProtocolTests
{
    [Fact]
    public async Task HttpChallenge_RoundTripsAgentDerivedBindings_AndGatewayVerifiesSignature()
    {
        var fixture = AuthorityFixture.CreateInstalled();
        using var server = new TestServer(new WebHostBuilder()
            .ConfigureServices(services => services.AddRouting())
            .Configure(application =>
            {
                application.UseRouting();
                application.UseEndpoints(endpoints => endpoints.MapCommercialLicenseAgent(fixture.Authority));
            }));
        var client = new HttpAgentAttestationClient(server.CreateClient());
        var nonce = Base64Url.Encode(Enumerable.Range(0, 32).Select(value => (byte)value).ToArray());
        var externallyInjectedDigest = Base64Url.Encode(Enumerable.Repeat((byte)0xEE, 32).ToArray());
        var challenge = new AttestationChallenge(
            ProtocolVersion: 1,
            Purpose: "host-attestation",
            Audience: "dify-commercial-gateway",
            Nonce: nonce,
            Caller: "commercial-license-gateway",
            LicenseDigest: externallyInjectedDigest,
            MachineCode: "DIFY-WIN1-EXTERNALVALUE-MUST-NOT-WIN",
            DevicePublicKey: Base64Url.Encode(Enumerable.Repeat((byte)0xDD, 32).ToArray()));

        var attestation = await client.AttestAsync(challenge, CancellationToken.None);

        var expectedDigest = Base64Url.Encode(System.Security.Cryptography.SHA256.HashData(fixture.LicenseBytes));
        var expectedDeviceKey = Base64Url.Encode(TestKeys.DevicePublicKey);
        Assert.Equal(expectedDigest, attestation.LicenseDigest);
        Assert.NotEqual(externallyInjectedDigest, attestation.LicenseDigest);
        Assert.Equal(fixture.Machine.MachineCode, attestation.MachineCode);
        Assert.Equal(expectedDeviceKey, attestation.DevicePublicKey);
        Assert.Equal(LicenseFixture.ExpiresAt, fixture.Authority.GetSnapshot().LicenseExpiresAt);

        var verification = AgentAttestationVerifier.Verify(
            attestation,
            new AttestationExpectation(
                ProtocolVersion: 1,
                Purpose: "host-attestation",
                Audience: "dify-commercial-gateway",
                Nonce: nonce,
                Caller: "commercial-license-gateway",
                LicenseDigest: expectedDigest,
                MachineCode: fixture.Machine.MachineCode,
                DevicePublicKey: expectedDeviceKey),
            TestKeys.DevicePublicKey,
            new OneShotReplayStore(),
            AuthorityFixture.Now);

        Assert.True(verification.IsValid);
        Assert.Equal(AttestationFailure.None, verification.Failure);
    }
}
