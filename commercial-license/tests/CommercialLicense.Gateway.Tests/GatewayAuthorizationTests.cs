using System.Security.Cryptography;

namespace CommercialLicense.Gateway.Tests;

public sealed class GatewayAuthorizationTests
{
    [Fact]
    public async Task Business_authorization_fails_closed_when_agent_is_unreachable()
    {
        var authorizer = GatewayTestFactory.CreateAuthorizer(
            agent: new ThrowingAgentClient(new HttpRequestException("agent unavailable")));

        var result = await authorizer.AuthorizeAsync("GET", "/console/api/apps", CancellationToken.None);

        Assert.False(result.IsAuthorized);
        Assert.Equal(GatewayDenialReason.AgentUnavailable, result.DenialReason);
    }

    [Fact]
    public async Task Business_authorization_fails_closed_when_attestation_is_expired()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var fixture = GatewayTestFactory.CreateSignedAttestation(now.AddMinutes(-2), now.AddSeconds(-1));
        var authorizer = GatewayTestFactory.CreateAuthorizer(
            clock: new FixedGatewayClock(now),
            agent: new StaticAgentClient(fixture.Attestation),
            devicePublicKey: fixture.PublicKey);

        var result = await authorizer.AuthorizeAsync("POST", "/v1/chat-messages", CancellationToken.None);

        Assert.False(result.IsAuthorized);
        Assert.Equal(GatewayDenialReason.InvalidAttestation, result.DenialReason);
    }

    [Fact]
    public async Task Unexpected_internal_error_never_authorizes_business_traffic()
    {
        var authorizer = GatewayTestFactory.CreateAuthorizer(
            agent: new ThrowingAgentClient(new CryptographicException("unexpected failure")));

        var result = await authorizer.AuthorizeAsync("GET", "/console/api/apps", CancellationToken.None);

        Assert.False(result.IsAuthorized);
        Assert.NotEqual(GatewayDenialReason.None, result.DenialReason);
    }
}
