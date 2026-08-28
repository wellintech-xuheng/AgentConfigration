using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class ProtectedFileStoreTests
{
    [Fact]
    public void SaveThenLoad_RoundTripsThroughProtector()
    {
        using var directory = new TemporaryDirectory();
        var protector = new TestSecretProtector();
        var store = new ProtectedFileStore(Path.Combine(directory.Path, "device-key.bin"), protector);
        var secret = Enumerable.Range(0, 32).Select(value => (byte)value).ToArray();

        store.Save(secret);

        Assert.Equal(secret, store.LoadRequired());
        Assert.Equal(1, protector.ProtectCalls);
        Assert.Equal(1, protector.UnprotectCalls);
        Assert.False(secret.SequenceEqual(File.ReadAllBytes(Path.Combine(directory.Path, "device-key.bin"))));
    }

    [Fact]
    public void LoadRequired_WhenFileIsMissing_FailsClosed()
    {
        using var directory = new TemporaryDirectory();
        var store = new ProtectedFileStore(
            Path.Combine(directory.Path, "missing.bin"),
            new TestSecretProtector());

        var exception = Assert.Throws<ProtectedStateException>(() => store.LoadRequired());

        Assert.Contains("missing", exception.Message, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LoadRequired_WhenCiphertextIsTampered_FailsClosed()
    {
        using var directory = new TemporaryDirectory();
        var path = Path.Combine(directory.Path, "device-key.bin");
        var store = new ProtectedFileStore(path, new TestSecretProtector());
        store.Save([1, 2, 3, 4]);
        var ciphertext = File.ReadAllBytes(path);
        ciphertext[^1] ^= 0x40;
        File.WriteAllBytes(path, ciphertext);

        Assert.Throws<ProtectedStateException>(() => store.LoadRequired());
    }

    [Fact]
    [Trait("Category", "WindowsOnly")]
    public void DpapiLocalMachineProtector_RoundTripsOnWindows()
    {
        if (!OperatingSystem.IsWindows())
            return;

        var protector = new DpapiLocalMachineProtector();
        byte[] plaintext = [0, 1, 2, 3, 4, 255];

        var protectedBytes = protector.Protect(plaintext);

        Assert.False(plaintext.SequenceEqual(protectedBytes));
        Assert.Equal(plaintext, protector.Unprotect(protectedBytes));
    }
}
