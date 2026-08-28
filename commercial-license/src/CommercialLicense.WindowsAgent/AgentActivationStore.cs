using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public enum AgentActivationPhase { Pending, Active }

public sealed record AgentActivationRecord(AgentActivationPhase Phase, byte[] CandidateDigest);

public interface IAgentActivationStore
{
    AgentActivationRecord? Read();
    void WritePendingAtomically(byte[] candidateDigest);
    void MarkActiveAtomically(byte[] candidateDigest);
}

public sealed class PersistentAgentActivationStore : IAgentActivationStore
{
    private readonly string _path;
    private readonly ISecretProtector _protector;
    private readonly object _sync = new();

    public PersistentAgentActivationStore(string path, ISecretProtector protector)
    {
        if (string.IsNullOrWhiteSpace(path))
            throw new ArgumentException("Activation state path is required.", nameof(path));
        _path = Path.GetFullPath(path);
        _protector = protector ?? throw new ArgumentNullException(nameof(protector));
    }

    public AgentActivationRecord? Read()
    {
        lock (_sync)
            return ReadCore();
    }

    public void WritePendingAtomically(byte[] candidateDigest)
    {
        ValidateDigest(candidateDigest);
        lock (_sync)
            WriteCore(new(AgentActivationPhase.Pending, candidateDigest.ToArray()));
    }

    public void MarkActiveAtomically(byte[] candidateDigest)
    {
        ValidateDigest(candidateDigest);
        lock (_sync)
        {
            var current = ReadCore() ?? throw new ProtectedStateException("Activation pending state is missing.");
            if (current.Phase != AgentActivationPhase.Pending ||
                !CryptographicOperations.FixedTimeEquals(current.CandidateDigest, candidateDigest))
                throw new ProtectedStateException("Activation candidate does not match pending state.");
            WriteCore(new(AgentActivationPhase.Active, candidateDigest.ToArray()));
        }
    }

    private AgentActivationRecord? ReadCore()
    {
        if (!File.Exists(_path))
            return null;
        try
        {
            var plaintext = _protector.Unprotect(File.ReadAllBytes(_path));
            using var document = JsonDocument.Parse(plaintext);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || root.EnumerateObject().Count() != 3 ||
                !root.TryGetProperty("version", out var version) || version.GetInt32() != 1 ||
                !root.TryGetProperty("phase", out var phaseElement) ||
                !root.TryGetProperty("candidate_digest", out var digestElement))
                throw new ProtectedStateException("Activation state schema is invalid.");
            var phase = phaseElement.GetString() switch
            {
                "pending" => AgentActivationPhase.Pending,
                "active" => AgentActivationPhase.Active,
                _ => throw new ProtectedStateException("Activation phase is invalid."),
            };
            return new(phase, Base64Url.DecodeExact(digestElement.GetString() ?? string.Empty, 32));
        }
        catch (ProtectedStateException) { throw; }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or CryptographicException or JsonException or LicenseFormatException)
        {
            throw new ProtectedStateException("Activation state is corrupt or cannot be decrypted.", exception);
        }
    }

    private void WriteCore(AgentActivationRecord value)
    {
        var json = new JsonObject
        {
            ["candidate_digest"] = Base64Url.Encode(value.CandidateDigest),
            ["phase"] = value.Phase == AgentActivationPhase.Pending ? "pending" : "active",
            ["version"] = 1,
        };
        AtomicFiles.Write(_path, _protector.Protect(JcsCanonicalizer.CanonicalizeToUtf8(json)));
    }

    private static void ValidateDigest(byte[] value)
    {
        ArgumentNullException.ThrowIfNull(value);
        if (value.Length != CommercialLicenseProtocol.LicenseDigestBytes)
            throw new ArgumentException("Activation candidate digest must contain exactly 32 bytes.", nameof(value));
    }
}
