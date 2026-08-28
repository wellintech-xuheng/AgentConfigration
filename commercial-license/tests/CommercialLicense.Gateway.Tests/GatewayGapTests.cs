using System.Text;

namespace CommercialLicense.Gateway.Tests;

public sealed class GatewayGapTests
{
    [Theory]
    [InlineData("GET", "/health/live")]
    [InlineData("GET", "/license")]
    [InlineData("GET", "/license/status")]
    [InlineData("GET", "/license/machine")]
    [InlineData("POST", "/license/upload")]
    public async Task Recovery_route_authorization_never_calls_the_agent(string method, string path)
    {
        var agent = new CountingAgentClient();
        var authorizer = GatewayTestFactory.CreateAuthorizer(agent: agent);

        var result = await authorizer.AuthorizeAsync(method, path, CancellationToken.None);

        Assert.True(result.IsAuthorized);
        Assert.Equal(0, agent.CallCount);
    }

    [Fact]
    public async Task Business_authorization_uses_a_fresh_random_challenge_and_accepts_valid_agent_signatures()
    {
        var now = new DateTimeOffset(2026, 8, 26, 8, 0, 0, TimeSpan.Zero);
        var agent = new ChallengeSigningAgentClient(now);
        var authorizer = GatewayTestFactory.CreateAuthorizer(
            clock: new FixedGatewayClock(now),
            agent: agent,
            devicePublicKey: GatewayTestFactory.DevicePublicKeyBytes);

        var first = await authorizer.AuthorizeAsync("GET", "/console/api/apps", CancellationToken.None);
        var second = await authorizer.AuthorizeAsync("POST", "/v1/chat-messages", CancellationToken.None);

        Assert.True(first.IsAuthorized);
        Assert.True(second.IsAuthorized);
        Assert.Equal(2, agent.Challenges.Count);
        Assert.NotEqual(agent.Challenges[0].Nonce, agent.Challenges[1].Nonce);
        Assert.All(agent.Challenges, challenge =>
        {
            Assert.Equal(43, challenge.Nonce.Length);
            Assert.DoesNotContain('=', challenge.Nonce);
        });
    }

    [Fact]
    public async Task Caller_cancellation_is_propagated_instead_of_being_changed_to_an_authorization_result()
    {
        using var cancellation = new CancellationTokenSource();
        cancellation.Cancel();
        var authorizer = GatewayTestFactory.CreateAuthorizer(agent: new CancellationAwareAgentClient());

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            authorizer.AuthorizeAsync("GET", "/console/api/apps", cancellation.Token));
    }

    [Fact]
    public async Task Upload_rejects_actual_body_larger_than_limit_even_when_declared_length_is_small()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(store: store, maximumUploadBytes: 8);
        await using var content = new MemoryStream(Encoding.UTF8.GetBytes("123456789"));

        var result = await service.InstallAsync(
            content,
            "application/json",
            declaredLength: 1,
            CancellationToken.None);

        Assert.False(result.IsInstalled);
        Assert.Equal(LicenseUploadFailure.TooLarge, result.Failure);
        Assert.Equal("existing-license", Encoding.UTF8.GetString(store.Current));
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Upload_rejects_body_larger_than_declared_length_even_when_below_global_limit()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(
            store: store,
            validator: new StaticCandidateValidator(true),
            maximumUploadBytes: 64);
        await using var content = new MemoryStream(Encoding.UTF8.GetBytes("12345"));

        var result = await service.InstallAsync(
            content,
            "application/json",
            declaredLength: 1,
            CancellationToken.None);

        Assert.False(result.IsInstalled);
        Assert.Equal(LicenseUploadFailure.InvalidLicense, result.Failure);
        Assert.Equal("existing-license", Encoding.UTF8.GetString(store.Current));
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Upload_rejects_empty_body_even_if_candidate_validator_is_permissive()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(
            store: store,
            validator: new StaticCandidateValidator(true));
        await using var content = new MemoryStream([]);

        var result = await service.InstallAsync(
            content,
            "application/json",
            declaredLength: 0,
            CancellationToken.None);

        Assert.False(result.IsInstalled);
        Assert.Equal(LicenseUploadFailure.InvalidLicense, result.Failure);
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Upload_rejects_negative_declared_length_without_installing_the_body()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(
            store: store,
            validator: new StaticCandidateValidator(true));
        await using var content = new MemoryStream(Encoding.UTF8.GetBytes("candidate"));

        var result = await service.InstallAsync(
            content,
            "application/json",
            declaredLength: -1,
            CancellationToken.None);

        Assert.False(result.IsInstalled);
        Assert.Equal(LicenseUploadFailure.InvalidLicense, result.Failure);
        Assert.Equal("existing-license", Encoding.UTF8.GetString(store.Current));
        Assert.Equal(0, store.ReplaceCount);
    }

    [Theory]
    [InlineData("GET", "/license%2fstatus")]
    [InlineData("GET", "/license/%2e%2e/console/api/apps")]
    [InlineData("GET", "/license/%252e%252e/console/api/apps")]
    [InlineData("GET", "/license%3fignored=/status")]
    [InlineData("GET", "/license/status%00")]
    [InlineData("GET", "/license\\status")]
    [InlineData("GET", "//license/status")]
    public void Encoded_or_noncanonical_paths_cannot_enter_the_recovery_allowlist(string method, string path)
    {
        Assert.False(RecoveryRoutePolicy.IsAllowedWhileLocked(method, path));
    }
}
