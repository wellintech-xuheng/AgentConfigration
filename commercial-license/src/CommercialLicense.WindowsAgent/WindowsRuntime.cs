using System.Management;
using System.Runtime.Versioning;
using Microsoft.Win32;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace Dify.CommercialLicense.WindowsAgent;

public sealed class SystemAgentClock : IAgentClock
{
    public DateTimeOffset UtcNow => DateTimeOffset.UtcNow;
}

[SupportedOSPlatform("windows")]
public sealed class WindowsHardwareSource : IWindowsHardwareSource
{
    public string ReadMachineGuid()
    {
        using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Cryptography", writable: false);
        return key?.GetValue("MachineGuid") as string ?? string.Empty;
    }

    public string ReadBiosUuid() => ReadSingleWmiValue("SELECT UUID FROM Win32_ComputerSystemProduct", "UUID");

    public string ReadBaseboardSerial() => ReadSingleWmiValue("SELECT SerialNumber FROM Win32_BaseBoard", "SerialNumber");

    private static string ReadSingleWmiValue(string query, string property)
    {
        using var searcher = new ManagementObjectSearcher(query);
        using var results = searcher.Get();
        foreach (ManagementObject item in results)
        {
            using (item)
                return Convert.ToString(item[property], System.Globalization.CultureInfo.InvariantCulture) ?? string.Empty;
        }
        return string.Empty;
    }
}

public sealed class PersistentDeviceAttestationSigner : IDeviceAttestationSigner
{
    private readonly byte[] _privateSeed;
    private readonly byte[] _publicKey;

    public PersistentDeviceAttestationSigner(string protectedSeedPath, ISecretProtector protector)
    {
        _privateSeed = new ProtectedFileStore(protectedSeedPath, protector).LoadRequired();
        if (_privateSeed.Length != Ed25519PrivateKeyParameters.KeySize)
            throw new ProtectedStateException("Protected device seed has an invalid length.");
        _publicKey = new Ed25519PrivateKeyParameters(_privateSeed, 0).GeneratePublicKey().GetEncoded();
    }

    public byte[] PublicKey => _publicKey.ToArray();

    public byte[] Sign(byte[] value)
    {
        ArgumentNullException.ThrowIfNull(value);
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(_privateSeed, 0));
        signer.BlockUpdate(value, 0, value.Length);
        return signer.GenerateSignature();
    }

    public DualSlotTrustedTimeJournal CreateTrustedTimeJournal(IProtectedBlobStore store) =>
        new(store, _privateSeed, _publicKey);

    public static void ProvisionNew(string protectedSeedPath, ISecretProtector protector)
    {
        ArgumentNullException.ThrowIfNull(protector);
        var fullPath = Path.GetFullPath(protectedSeedPath);
        if (File.Exists(fullPath))
            throw new ProtectedStateException("Device seed is already provisioned.");
        var seed = System.Security.Cryptography.RandomNumberGenerator.GetBytes(Ed25519PrivateKeyParameters.KeySize);
        new ProtectedFileStore(fullPath, protector).Save(seed);
    }
}
