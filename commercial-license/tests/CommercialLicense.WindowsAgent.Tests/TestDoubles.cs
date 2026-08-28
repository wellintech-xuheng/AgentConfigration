using System.Security.Cryptography;
using Dify.CommercialLicense.WindowsAgent;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace CommercialLicense.WindowsAgent.Tests;

internal sealed class TemporaryDirectory : IDisposable
{
    internal TemporaryDirectory()
    {
        Path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"dify-license-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(Path);
    }

    internal string Path { get; }

    public void Dispose() => Directory.Delete(Path, recursive: true);
}

internal sealed class TestSecretProtector : ISecretProtector
{
    private static readonly byte[] Key = SHA256.HashData("TEST-ONLY protected store key"u8.ToArray());

    public int ProtectCalls { get; private set; }
    public int UnprotectCalls { get; private set; }

    public byte[] Protect(byte[] plaintext)
    {
        ProtectCalls++;
        var ciphertext = plaintext.Select((value, index) => (byte)(value ^ Key[index % Key.Length])).ToArray();
        var tag = HMACSHA256.HashData(Key, ciphertext);
        return [.. tag, .. ciphertext];
    }

    public byte[] Unprotect(byte[] protectedData)
    {
        UnprotectCalls++;
        if (protectedData.Length < 32)
            throw new CryptographicException("Invalid test ciphertext.");
        var tag = protectedData[..32];
        var ciphertext = protectedData[32..];
        var expectedTag = HMACSHA256.HashData(Key, ciphertext);
        if (!CryptographicOperations.FixedTimeEquals(tag, expectedTag))
            throw new CryptographicException("Invalid test authentication tag.");
        return ciphertext.Select((value, index) => (byte)(value ^ Key[index % Key.Length])).ToArray();
    }
}

internal sealed class MemoryProtectedBlobStore : IProtectedBlobStore
{
    private readonly Dictionary<string, byte[]> values = new(StringComparer.Ordinal);

    public string? LastAtomicWriteName { get; private set; }
    public List<string> AtomicWriteNames { get; } = [];

    public byte[]? Read(string name) => values.TryGetValue(name, out var value) ? value.ToArray() : null;

    public void WriteAtomically(string name, byte[] value)
    {
        LastAtomicWriteName = name;
        AtomicWriteNames.Add(name);
        values[name] = value.ToArray();
    }

    internal void Set(string name, byte[] value) => values[name] = value.ToArray();

    internal byte[] ReadRequired(string name) => values[name].ToArray();
}

internal sealed class RecordingHardwareSource : IWindowsHardwareSource
{
    public required string MachineGuid { get; init; }
    public required string BiosUuid { get; init; }
    public required string BaseboardSerial { get; init; }
    public int MachineGuidReads { get; private set; }
    public int BiosUuidReads { get; private set; }
    public int BaseboardSerialReads { get; private set; }

    public string ReadMachineGuid()
    {
        MachineGuidReads++;
        return MachineGuid;
    }

    public string ReadBiosUuid()
    {
        BiosUuidReads++;
        return BiosUuid;
    }

    public string ReadBaseboardSerial()
    {
        BaseboardSerialReads++;
        return BaseboardSerial;
    }
}

internal sealed class MemoryAtomicFileStore : IAtomicFileStore
{
    internal MemoryAtomicFileStore(byte[] initial) => Current = initial.ToArray();

    internal byte[] Current { get; private set; }
    internal int AtomicWriteCount { get; private set; }

    public void WriteAtomically(byte[] value)
    {
        AtomicWriteCount++;
        Current = value.ToArray();
    }
}

internal sealed class RecordingCandidateValidator : ILicenseCandidateValidator
{
    private readonly Exception? failure;

    internal RecordingCandidateValidator(Exception? failure = null) => this.failure = failure;

    internal byte[]? LastCandidate { get; private set; }

    public void Validate(byte[] candidate)
    {
        LastCandidate = candidate.ToArray();
        if (failure is not null)
            throw failure;
    }
}

internal static class TestDeviceKey
{
    // TEST-ONLY RFC 8032 vector. It is deliberately public and must never sign a production license.
    internal static readonly byte[] PrivateSeed = Convert.FromHexString(
        "9D61B19DEFFD5A60BA844AF492EC2CC44449C5697B326919703BAC031CAE7F60");

    internal static readonly byte[] PublicKey = Convert.FromHexString(
        "D75A980182B10AB7D54BFED3C964073A0EE172F3DAA62325AF021A68F707511A");

    internal static byte[] Sign(byte[] value)
    {
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(PrivateSeed, 0));
        signer.BlockUpdate(value, 0, value.Length);
        return signer.GenerateSignature();
    }

    internal static bool Verify(byte[] value, byte[] signature)
    {
        var verifier = new Ed25519Signer();
        verifier.Init(false, new Ed25519PublicKeyParameters(PublicKey, 0));
        verifier.BlockUpdate(value, 0, value.Length);
        return verifier.VerifySignature(signature);
    }
}

internal sealed class TestDeviceSigner : IDeviceAttestationSigner
{
    public byte[] PublicKey => TestDeviceKey.PublicKey.ToArray();

    public byte[] Sign(byte[] value) => TestDeviceKey.Sign(value);
}
