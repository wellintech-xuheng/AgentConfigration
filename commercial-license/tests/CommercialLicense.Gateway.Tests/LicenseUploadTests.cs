using System.Text;

namespace CommercialLicense.Gateway.Tests;

public sealed class LicenseUploadTests
{
    [Theory]
    [InlineData("text/plain")]
    [InlineData("application/octet-stream")]
    [InlineData("")]
    public async Task Upload_rejects_unsupported_content_type_without_replacing_current_license(string contentType)
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(store: store);
        await using var content = new MemoryStream(Encoding.UTF8.GetBytes("candidate"));

        var result = await service.InstallAsync(content, contentType, content.Length, CancellationToken.None);

        Assert.Equal(LicenseUploadFailure.UnsupportedContentType, result.Failure);
        Assert.Equal("existing-license", Encoding.UTF8.GetString(store.Current));
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Upload_rejects_payload_over_limit_without_reading_or_replacing()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-license"));
        var service = GatewayTestFactory.CreateUploadService(store: store, maximumUploadBytes: 64 * 1024);
        await using var content = new ThrowOnReadStream();

        var result = await service.InstallAsync(
            content,
            "application/json",
            64 * 1024 + 1,
            CancellationToken.None);

        Assert.Equal(LicenseUploadFailure.TooLarge, result.Failure);
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Invalid_license_does_not_overwrite_previously_valid_license()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-valid-license"));
        var service = GatewayTestFactory.CreateUploadService(
            store: store,
            validator: new StaticCandidateValidator(false));
        var candidate = Encoding.UTF8.GetBytes("invalid-candidate");
        await using var content = new MemoryStream(candidate);

        var result = await service.InstallAsync(
            content,
            "application/json; charset=utf-8",
            candidate.Length,
            CancellationToken.None);

        Assert.Equal(LicenseUploadFailure.InvalidLicense, result.Failure);
        Assert.Equal("existing-valid-license", Encoding.UTF8.GetString(store.Current));
        Assert.Equal(0, store.ReplaceCount);
    }

    [Fact]
    public async Task Valid_license_is_verified_before_one_atomic_replace()
    {
        var store = new RecordingLicenseStore(Encoding.UTF8.GetBytes("existing-valid-license"));
        var validator = new StaticCandidateValidator(true);
        var service = GatewayTestFactory.CreateUploadService(store: store, validator: validator);
        var candidate = Encoding.UTF8.GetBytes("new-valid-license");
        await using var content = new MemoryStream(candidate);

        var result = await service.InstallAsync(
            content,
            "application/json",
            candidate.Length,
            CancellationToken.None);

        Assert.True(result.IsInstalled);
        Assert.Equal(1, validator.ValidationCount);
        Assert.Equal(1, store.ReplaceCount);
        Assert.Equal("new-valid-license", Encoding.UTF8.GetString(store.Current));
    }
}
