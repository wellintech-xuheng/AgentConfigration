using System.Security.Cryptography;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public enum AgentActivationHistoryPhase { Untracked, Provisioned, Pending, Active }

public sealed record AgentActivationHistoryState(
    AgentActivationHistoryPhase Phase,
    byte[]? CandidateDigest = null,
    bool IsLegacy = false);

public interface IAgentActivationHistory
{
    AgentActivationHistoryState Read();
    void BeginActivation(byte[] candidateDigest);
    void MarkActive(byte[] candidateDigest);
}

public sealed class PersistentAgentActivationHistory : IAgentActivationHistory
{
    private static readonly byte[] ProvisionedMarker = "DIFY-COMMERCIAL-PROVISIONED-NEVER-ACTIVATED-V1"u8.ToArray();
    private static readonly byte[] LegacyActivatedMarker = "DIFY-COMMERCIAL-ACTIVATION-HAS-BEGUN-V1"u8.ToArray();
    private static readonly byte[] PendingPrefix = "DIFY-COMMERCIAL-ACTIVATION-PENDING-V2:"u8.ToArray();
    private static readonly byte[] ActivePrefix = "DIFY-COMMERCIAL-ACTIVATION-ACTIVE-V2:"u8.ToArray();
    private readonly string _path;
    private readonly ISecretProtector _protector;
    private readonly object _sync = new();

    public PersistentAgentActivationHistory(string path, ISecretProtector protector)
    {
        _path = Path.GetFullPath(path ?? throw new ArgumentNullException(nameof(path)));
        _protector = protector ?? throw new ArgumentNullException(nameof(protector));
    }

    public AgentActivationHistoryState Read()
    {
        lock (_sync)
            return ReadCore();
    }

    public void BeginActivation(byte[] candidateDigest)
    {
        ValidateDigest(candidateDigest);
        lock (_sync)
        {
            var current = ReadCore();
            if (current.Phase == AgentActivationHistoryPhase.Pending &&
                CryptographicOperations.FixedTimeEquals(current.CandidateDigest!, candidateDigest))
                return;
            if (current.Phase != AgentActivationHistoryPhase.Provisioned)
                throw new ProtectedStateException("Activation history does not permit a new first activation.");
            WriteCore(PendingPrefix, candidateDigest);
        }
    }

    public void MarkActive(byte[] candidateDigest)
    {
        ValidateDigest(candidateDigest);
        lock (_sync)
        {
            var current = ReadCore();
            if (current.Phase == AgentActivationHistoryPhase.Active &&
                (current.IsLegacy || CryptographicOperations.FixedTimeEquals(current.CandidateDigest!, candidateDigest)))
                return;
            if (current.Phase != AgentActivationHistoryPhase.Pending ||
                !CryptographicOperations.FixedTimeEquals(current.CandidateDigest!, candidateDigest))
                throw new ProtectedStateException("Activation candidate does not match activation history.");
            WriteCore(ActivePrefix, candidateDigest);
        }
    }

    public static void ProvisionNew(string path, ISecretProtector protector)
    {
        ArgumentNullException.ThrowIfNull(protector);
        var fullPath = Path.GetFullPath(path);
        if (File.Exists(fullPath))
            throw new ProtectedStateException("Provisioning lifecycle marker already exists.");
        AtomicFiles.Write(fullPath, protector.Protect(ProvisionedMarker));
    }

    private AgentActivationHistoryState ReadCore()
    {
        if (!File.Exists(_path))
            throw new ProtectedStateException("Provisioning lifecycle marker is missing.");
        try
        {
            var value = _protector.Unprotect(File.ReadAllBytes(_path));
            if (CryptographicOperations.FixedTimeEquals(value, ProvisionedMarker))
                return new(AgentActivationHistoryPhase.Provisioned);
            if (CryptographicOperations.FixedTimeEquals(value, LegacyActivatedMarker))
                return new(AgentActivationHistoryPhase.Active, IsLegacy: true);
            if (TryReadDigestRecord(value, PendingPrefix, out var pendingDigest))
                return new(AgentActivationHistoryPhase.Pending, pendingDigest);
            if (TryReadDigestRecord(value, ActivePrefix, out var activeDigest))
                return new(AgentActivationHistoryPhase.Active, activeDigest);
            throw new ProtectedStateException("Activation history marker is invalid.");
        }
        catch (ProtectedStateException) { throw; }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new ProtectedStateException("Activation history marker cannot be read.", exception);
        }
    }

    private void WriteCore(byte[] prefix, byte[] candidateDigest) =>
        AtomicFiles.Write(_path, _protector.Protect([.. prefix, .. candidateDigest]));

    private static bool TryReadDigestRecord(byte[] value, byte[] prefix, out byte[] digest)
    {
        if (value.Length == prefix.Length + CommercialLicenseProtocol.LicenseDigestBytes &&
            value.AsSpan(0, prefix.Length).SequenceEqual(prefix))
        {
            digest = value[prefix.Length..];
            return true;
        }
        digest = [];
        return false;
    }

    private static void ValidateDigest(byte[] value)
    {
        ArgumentNullException.ThrowIfNull(value);
        if (value.Length != CommercialLicenseProtocol.LicenseDigestBytes)
            throw new ArgumentException("Activation candidate digest must contain exactly 32 bytes.", nameof(value));
    }
}

internal sealed class NeverActivatedHistory : IAgentActivationHistory
{
    internal static NeverActivatedHistory Instance { get; } = new();
    public AgentActivationHistoryState Read() => new(AgentActivationHistoryPhase.Untracked);
    public void BeginActivation(byte[] candidateDigest) { }
    public void MarkActive(byte[] candidateDigest) { }
}
