using System.Net;
using Dify.CommercialLicense.Core;

namespace CommercialLicense.Gateway.Tests;

public sealed class GatewayApplicationTests
{
    [Fact]
    public async Task Internal_authorize_returns_forbidden_when_agent_is_unavailable()
    {
        var agent = new UnavailableLicenseAgentClient();
        var authorizer = new ProductionGatewayAuthorizer(
            agent,
            new InMemoryAttestationReplayStore(),
            new SystemGatewayClock());
        await using var application = GatewayApplication.Build(new GatewayRuntime(agent, authorizer));
        application.Urls.Add("http://127.0.0.1:0");
        await application.StartAsync();

        try
        {
            using var client = new HttpClient { BaseAddress = new Uri(application.Urls.Single()) };
            using var request = new HttpRequestMessage(HttpMethod.Post, "/internal/authorize");
            request.Headers.Add("X-Commercial-License-Internal", "1");
            using var response = await client.SendAsync(request);

            Assert.Equal(HttpStatusCode.Forbidden, response.StatusCode);
        }
        finally
        {
            await application.StopAsync();
        }
    }

    private sealed class UnavailableLicenseAgentClient : IAgentLicenseClient
    {
        public Task<AgentLicenseContext> GetLicenseContextAsync(CancellationToken cancellationToken) =>
            Task.FromException<AgentLicenseContext>(new HttpRequestException("agent unavailable"));

        public Task<AgentMachineContext> GetMachineAsync(CancellationToken cancellationToken) =>
            Task.FromException<AgentMachineContext>(new HttpRequestException("agent unavailable"));

        public Task InstallLicenseAsync(ReadOnlyMemory<byte> license, CancellationToken cancellationToken) =>
            Task.FromException(new HttpRequestException("agent unavailable"));

        public Task<AgentAttestation> AttestAsync(
            AttestationChallenge challenge,
            CancellationToken cancellationToken) =>
            Task.FromException<AgentAttestation>(new HttpRequestException("agent unavailable"));
    }
}
