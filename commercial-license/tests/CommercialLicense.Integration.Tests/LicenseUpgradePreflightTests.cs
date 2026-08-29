using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.Integration.Tests;

public sealed class LicenseUpgradePreflightTests
{
    private static readonly IReadOnlyDictionary<string, byte[]> TestIssuerKeys =
        new Dictionary<string, byte[]>(StringComparer.Ordinal)
        {
            [LicenseFixture.KeyId] = TestKeys.IssuerPublicKey,
        };

    [Fact]
    public void Validate_accepts_only_a_current_license_for_the_existing_identity()
    {
        var result = ProductionLicensePreflight.Validate(
            LicenseFixture.ValidLicenseBytes,
            LicenseFixture.Machine.MachineCode,
            TestKeys.DevicePublicKey,
            AuthorityFixture.Now,
            VerifyWithTestIssuer);

        Assert.Equal("00000000-0000-4000-8000-000000000042", result.LicenseId);
        Assert.Equal("TEST-ONLY Integration Customer", result.Customer);
        Assert.Equal(LicenseState.Valid, result.State);
    }

    [Fact]
    public void Validate_rejects_a_license_for_another_machine()
    {
        Assert.Throws<LicenseInstallException>(() => ProductionLicensePreflight.Validate(
            LicenseFixture.ValidLicenseBytes, "different-machine-code", TestKeys.DevicePublicKey,
            AuthorityFixture.Now, VerifyWithTestIssuer));
    }

    [Fact]
    public void Validate_rejects_a_license_for_another_device_key()
    {
        Assert.Throws<LicenseInstallException>(() => ProductionLicensePreflight.Validate(
            LicenseFixture.ValidLicenseBytes, LicenseFixture.Machine.MachineCode, new byte[32],
            AuthorityFixture.Now, VerifyWithTestIssuer));
    }

    [Fact]
    public void Validate_rejects_an_expired_or_grace_period_license()
    {
        Assert.Throws<LicenseInstallException>(() => ProductionLicensePreflight.Validate(
            LicenseFixture.ValidLicenseBytes, LicenseFixture.Machine.MachineCode, TestKeys.DevicePublicKey,
            LicenseFixture.ExpiresAt, VerifyWithTestIssuer));
    }

    [Fact]
    public void Validate_rejects_an_untrusted_signature()
    {
        Assert.Throws<LicenseInstallException>(() => ProductionLicensePreflight.Validate(
            LicenseFixture.ValidLicenseBytes, LicenseFixture.Machine.MachineCode, TestKeys.DevicePublicKey,
            AuthorityFixture.Now,
            _ => new LicenseVerificationResult(false, LicenseVerificationFailure.UnknownKey)));
    }

    private static LicenseVerificationResult VerifyWithTestIssuer(LicenseDocument document) =>
        LicenseVerifier.Verify(document, TestIssuerKeys);
}
