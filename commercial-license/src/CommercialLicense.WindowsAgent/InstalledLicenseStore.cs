namespace Dify.CommercialLicense.WindowsAgent;

public interface IInstalledLicenseStore
{
    byte[]? Read();
    void ReplaceAtomically(byte[] license);
}

public sealed class PersistentInstalledLicenseStore : IInstalledLicenseStore
{
    private readonly string _path;

    public PersistentInstalledLicenseStore(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
            throw new ArgumentException("Installed license path is required.", nameof(path));
        _path = Path.GetFullPath(path);
    }

    public byte[]? Read() => File.Exists(_path) ? File.ReadAllBytes(_path) : null;

    public void ReplaceAtomically(byte[] license)
    {
        ArgumentNullException.ThrowIfNull(license);
        AtomicFiles.Write(_path, license);
    }
}
