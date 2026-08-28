namespace CommercialLicense.Gateway.Tests;

public sealed class RecoveryRoutePolicyTests
{
    [Theory]
    [InlineData("GET", "/health/live")]
    [InlineData("GET", "/license")]
    [InlineData("GET", "/license/status")]
    [InlineData("GET", "/license/machine")]
    [InlineData("POST", "/license/upload")]
    public void Locked_gateway_allows_only_minimal_recovery_routes(string method, string path)
    {
        Assert.True(RecoveryRoutePolicy.IsAllowedWhileLocked(method, path));
    }

    [Theory]
    [InlineData("POST", "/health/live")]
    [InlineData("POST", "/license")]
    [InlineData("POST", "/license/status")]
    [InlineData("POST", "/license/machine")]
    [InlineData("GET", "/license/upload")]
    [InlineData("GET", "/")]
    [InlineData("GET", "/signin")]
    [InlineData("GET", "/console/api/apps")]
    [InlineData("POST", "/v1/chat-messages")]
    [InlineData("GET", "/license/../console/api/apps")]
    [InlineData("GET", "/LICENSE/status")]
    public void Locked_gateway_rejects_non_recovery_method_or_path(string method, string path)
    {
        Assert.False(RecoveryRoutePolicy.IsAllowedWhileLocked(method, path));
    }
}
