using System.Security.Cryptography;
using System.Text;
using System.Runtime.Versioning;

namespace Dify.CommercialLicense.WindowsAgent;

public interface ISecretProtector
{
    byte[] Protect(byte[] plaintext);
    byte[] Unprotect(byte[] protectedData);
}

[SupportedOSPlatform("windows")]
public sealed class DpapiLocalMachineProtector : ISecretProtector
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("DIFY-COMMERCIAL-WINDOWS-AGENT-DPAPI-V1");

    public byte[] Protect(byte[] plaintext)
    {
        ArgumentNullException.ThrowIfNull(plaintext);
        return ProtectedData.Protect(plaintext, Entropy, DataProtectionScope.LocalMachine);
    }

    public byte[] Unprotect(byte[] protectedData)
    {
        ArgumentNullException.ThrowIfNull(protectedData);
        return ProtectedData.Unprotect(protectedData, Entropy, DataProtectionScope.LocalMachine);
    }
}

public sealed class ProtectedStateException : Exception
{
    public ProtectedStateException(string message) : base(message) { }
    public ProtectedStateException(string message, Exception innerException) : base(message, innerException) { }
}

public sealed class ProtectedFileStore
{
    private readonly string _path;
    private readonly ISecretProtector _protector;

    public ProtectedFileStore(string path, ISecretProtector protector)
    {
        if (string.IsNullOrWhiteSpace(path))
            throw new ArgumentException("Protected state path is required.", nameof(path));
        _path = Path.GetFullPath(path);
        _protector = protector ?? throw new ArgumentNullException(nameof(protector));
    }

    public void Save(byte[] plaintext)
    {
        ArgumentNullException.ThrowIfNull(plaintext);
        try
        {
            var protectedData = _protector.Protect(plaintext);
            AtomicFiles.Write(_path, protectedData);
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new ProtectedStateException("Unable to save protected state.", exception);
        }
    }

    public byte[] LoadRequired()
    {
        if (!File.Exists(_path))
            throw new ProtectedStateException("Protected state file is missing.");
        try
        {
            return _protector.Unprotect(File.ReadAllBytes(_path));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new ProtectedStateException("Protected state is corrupt or cannot be decrypted.", exception);
        }
    }
}

public interface IProtectedBlobStore
{
    byte[]? Read(string name);
    void WriteAtomically(string name, byte[] value);
}

public sealed class ProtectedDirectoryBlobStore : IProtectedBlobStore
{
    private readonly string _directory;
    private readonly ISecretProtector _protector;

    public ProtectedDirectoryBlobStore(string directory, ISecretProtector protector)
    {
        _directory = Path.GetFullPath(directory ?? throw new ArgumentNullException(nameof(directory)));
        _protector = protector ?? throw new ArgumentNullException(nameof(protector));
    }

    public byte[]? Read(string name)
    {
        var path = ResolveName(name);
        if (!File.Exists(path))
            return null;
        try
        {
            return _protector.Unprotect(File.ReadAllBytes(path));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new ProtectedStateException("Protected journal slot is corrupt or cannot be decrypted.", exception);
        }
    }

    public void WriteAtomically(string name, byte[] value)
    {
        ArgumentNullException.ThrowIfNull(value);
        try
        {
            AtomicFiles.Write(ResolveName(name), _protector.Protect(value));
        }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new ProtectedStateException("Unable to write protected journal slot.", exception);
        }
    }

    private string ResolveName(string name)
    {
        if (string.IsNullOrWhiteSpace(name) || name.Any(character => !char.IsAsciiLetterOrDigit(character) && character is not '-' and not '_'))
            throw new ArgumentException("Blob name is invalid.", nameof(name));
        return Path.Combine(_directory, $"{name}.bin");
    }
}

internal static class AtomicFiles
{
    internal static void Write(string path, byte[] value)
    {
        var directory = Path.GetDirectoryName(path) ?? throw new IOException("Target path has no directory.");
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, $".{Path.GetFileName(path)}.{Guid.NewGuid():N}.tmp");
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                stream.Write(value);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
    }
}
