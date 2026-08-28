namespace Dify.CommercialLicense.WindowsAgent;

public sealed class LicenseInstallException : Exception
{
    public LicenseInstallException(string message) : base(message) { }
    public LicenseInstallException(string message, Exception innerException) : base(message, innerException) { }
}

public interface ILicenseCandidateValidator
{
    void Validate(byte[] candidate);
}

public interface IAtomicFileStore
{
    void WriteAtomically(byte[] value);
}

public sealed class LicenseInstaller
{
    private readonly IAtomicFileStore _store;
    private readonly ILicenseCandidateValidator _validator;

    public LicenseInstaller(IAtomicFileStore store, ILicenseCandidateValidator validator)
    {
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _validator = validator ?? throw new ArgumentNullException(nameof(validator));
    }

    public void Install(byte[] candidate)
    {
        ArgumentNullException.ThrowIfNull(candidate);
        if (candidate.Length is 0 or > 64 * 1024)
            throw new LicenseInstallException("License candidate size is invalid.");

        try
        {
            _validator.Validate(candidate);
            _store.WriteAtomically(candidate);
        }
        catch (LicenseInstallException)
        {
            throw;
        }
        catch (Exception exception)
        {
            throw new LicenseInstallException("License installation failed.", exception);
        }
    }
}
