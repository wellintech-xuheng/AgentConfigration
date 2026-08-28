using System.Net;
using System.Text;
using Dify.CommercialLicense.Gateway;

namespace CommercialLicense.Gateway.Tests;

public sealed class HttpAgentAttestationClientTests
{
    [Fact]
    public async Task GetMachineAsync_AcceptsStrictSnakeCaseAgentContract()
    {
        using var httpClient = new HttpClient(new StaticHandler(
            "{\"machine_code\":\"DIFY-WIN1-TEST\",\"device_public_key\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"" +
            "}"))
        {
            BaseAddress = new Uri("https://host.docker.internal:19443"),
        };
        var client = new HttpAgentAttestationClient(httpClient);

        var machine = await client.GetMachineAsync(CancellationToken.None);

        Assert.Equal("DIFY-WIN1-TEST", machine.MachineCode);
        Assert.Equal("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", machine.DevicePublicKey);
    }

    private sealed class StaticHandler(string json) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request,
            CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent(json, Encoding.UTF8, "application/json"),
            });
    }
}
