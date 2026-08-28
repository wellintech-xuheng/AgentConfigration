using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.Integration.Tests;

public sealed class PersistentInstalledLicenseStoreTests
{
    [Fact]
    public void Authority_ValidatesBeforePersistentStoreAtomicallyReplacesExistingLicense()
    {
        using var directory = new TemporaryDirectory();
        var path = Path.Combine(directory.Path, "installed-license.json");
        var oldLicense = "old-license-remains-until-validation-succeeds"u8.ToArray();
        File.WriteAllBytes(path, oldLicense);
        var persistentStore = new PersistentInstalledLicenseStore(path);
        var journal = new RecordingJournal(new Dify.CommercialLicense.Core.TrustedTimeState(AuthorityFixture.Now, 7));
        var authority = AuthorityFixture.CreateAuthority(persistentStore, journal);
        var invalid = LicenseFixture.ValidLicenseBytes.ToArray();
        invalid[^1] ^= 0x01;

        Assert.Throws<LicenseInstallException>(() => authority.Install(invalid));
        Assert.Equal(oldLicense, File.ReadAllBytes(path));

        authority.Install(LicenseFixture.ValidLicenseBytes);

        Assert.Equal(LicenseFixture.ValidLicenseBytes, File.ReadAllBytes(path));
        Assert.Empty(Directory.GetFiles(directory.Path, "*.tmp", SearchOption.TopDirectoryOnly));
    }
}
