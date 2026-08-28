using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class LicenseInstallerTests
{
    [Fact]
    public void Install_WhenCandidateValidationFails_DoesNotOverwriteExistingLicense()
    {
        byte[] existingLicense = "old-valid-license"u8.ToArray();
        byte[] invalidCandidate = "invalid-candidate"u8.ToArray();
        var files = new MemoryAtomicFileStore(existingLicense);
        var validator = new RecordingCandidateValidator(new LicenseInstallException("invalid license"));
        var installer = new LicenseInstaller(files, validator);

        Assert.Throws<LicenseInstallException>(() => installer.Install(invalidCandidate));

        Assert.Equal(existingLicense, files.Current);
        Assert.Equal(0, files.AtomicWriteCount);
        Assert.Equal(invalidCandidate, validator.LastCandidate);
    }

    [Fact]
    public void Install_WhenCandidateIsValid_ReplacesExistingLicenseAtomically()
    {
        byte[] existingLicense = "old-valid-license"u8.ToArray();
        byte[] candidate = "new-valid-license"u8.ToArray();
        var files = new MemoryAtomicFileStore(existingLicense);
        var installer = new LicenseInstaller(files, new RecordingCandidateValidator());

        installer.Install(candidate);

        Assert.Equal(candidate, files.Current);
        Assert.Equal(1, files.AtomicWriteCount);
    }
}
