using Dify.CommercialLicense.Core;

namespace CommercialLicense.Core.Tests;

public sealed class LicensePolicyTests
{
    [Fact]
    public void Permanent_license_remains_valid()
    {
        var license = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8()).Payload;

        Assert.Equal(LicenseState.Valid, LicensePolicy.Evaluate(license, DateTimeOffset.MaxValue.AddDays(-1)));
    }

    [Fact]
    public void Term_license_uses_an_exclusive_expiry_and_exclusive_grace_end()
    {
        var expires = DateTimeOffset.Parse("2027-01-01T00:00:00Z");
        var license = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8(TestLicenseFactory.CreatePayload(expires))).Payload;

        Assert.Equal(LicenseState.Valid, LicensePolicy.Evaluate(license, expires.AddTicks(-1)));
        Assert.Equal(LicenseState.Grace, LicensePolicy.Evaluate(license, expires));
        Assert.Equal(LicenseState.Grace, LicensePolicy.Evaluate(license, expires.AddDays(7).AddTicks(-1)));
        Assert.Equal(LicenseState.Expired, LicensePolicy.Evaluate(license, expires.AddDays(7)));
        Assert.Equal(LicenseState.Expired, LicensePolicy.Evaluate(license, expires.AddDays(8)));
    }

    [Fact]
    public void Term_license_near_the_timestamp_maximum_does_not_overflow()
    {
        var expires = DateTimeOffset.Parse("9999-12-31T23:59:58Z");
        var license = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8(TestLicenseFactory.CreatePayload(expires))).Payload;

        Assert.Equal(LicenseState.Grace, LicensePolicy.Evaluate(license, DateTimeOffset.Parse("9999-12-31T23:59:59Z")));
        Assert.Equal(LicenseState.Grace, LicensePolicy.Evaluate(license, DateTimeOffset.MaxValue));
    }
}
