using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.Gateway;
using Dify.CommercialLicense.WindowsAgent;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace CommercialLicense.Integration.Tests;

internal static class TestKeys
{
    // Published RFC 8032 test-only seeds. They are not production issuer or device keys.
    internal static readonly byte[] IssuerPrivateSeed = Convert.FromHexString(
        "9D61B19DEFFD5A60BA844AF492EC2CC44449C5697B326919703BAC031CAE7F60");
    internal static readonly byte[] IssuerPublicKey = Convert.FromHexString(
        "D75A980182B10AB7D54BFED3C964073A0EE172F3DAA62325AF021A68F707511A");
    internal static readonly byte[] DevicePrivateSeed = Convert.FromHexString(
        "4CCD089B28FF96DA9DB6C346EC114E0F5B8A319F35ABA624DA8CF6ED4FB8A6FB");
    internal static readonly byte[] DevicePublicKey =
        new Ed25519PrivateKeyParameters(DevicePrivateSeed, 0).GeneratePublicKey().GetEncoded();
}

internal static class LicenseFixture
{
    internal const string KeyId = "test-only-integration-issuer";
    internal static readonly DateTimeOffset ExpiresAt =
        new(2026, 9, 26, 0, 0, 0, TimeSpan.Zero);
    internal static readonly MachineIdentity Machine = MachineIdentity.Create(
        "11111111-1111-4111-8111-111111111111",
        "22222222-2222-4222-8222-222222222222",
        "BOARD-INTEGRATION-123");
    internal static readonly byte[] ValidLicenseBytes = CreateValidLicense();
    internal static readonly byte[] OtherValidLicenseBytes = CreateValidLicense(
        "00000000-0000-4000-8000-000000000043");

    private static byte[] CreateValidLicense(
        string licenseId = "00000000-0000-4000-8000-000000000042")
    {
        var payload = new JsonObject
        {
            ["audience"] = LicenseVerifier.RequiredAudience,
            ["customer"] = "TEST-ONLY Integration Customer",
            ["device_public_key"] = Base64Url.Encode(TestKeys.DevicePublicKey),
            ["expires_at"] = "2026-09-26T00:00:00Z",
            ["features"] = new JsonArray("chatflow", "workflow"),
            ["grace_days"] = 7,
            ["issued_at"] = "2026-08-26T00:00:00Z",
            ["license_id"] = licenseId,
            ["limits"] = new JsonObject { ["workspaces"] = 1 },
            ["machine_code"] = Machine.MachineCode,
            ["product"] = LicenseVerifier.RequiredProduct,
            ["purpose"] = LicenseVerifier.RequiredPurpose,
            ["schema_version"] = 1,
        };
        var payloadBytes = JcsCanonicalizer.CanonicalizeToUtf8(payload);
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(TestKeys.IssuerPrivateSeed, 0));
        signer.BlockUpdate(payloadBytes, 0, payloadBytes.Length);
        var envelope = new JsonObject
        {
            ["key_id"] = KeyId,
            ["payload"] = Base64Url.Encode(payloadBytes),
            ["signature"] = Base64Url.Encode(signer.GenerateSignature()),
        };
        return Encoding.UTF8.GetBytes(envelope.ToJsonString(new JsonSerializerOptions { WriteIndented = false }));
    }
}

internal sealed class AuthorityFixture
{
    internal static readonly DateTimeOffset Now =
        new(2026, 8, 26, 12, 0, 0, TimeSpan.Zero);

    private AuthorityFixture(
        AgentLicenseAuthority authority,
        RecordingInstalledLicenseStore store,
        RecordingActivationStore activationStore,
        RecordingJournal journal)
    {
        Authority = authority;
        Store = store;
        ActivationStore = activationStore;
        Journal = journal;
    }

    internal AgentLicenseAuthority Authority { get; }
    internal RecordingInstalledLicenseStore Store { get; }
    internal RecordingActivationStore ActivationStore { get; }
    internal RecordingJournal Journal { get; }
    internal MachineIdentity Machine => LicenseFixture.Machine;
    internal byte[] LicenseBytes => LicenseFixture.ValidLicenseBytes;

    internal static AuthorityFixture CreateInstalled()
    {
        var store = new RecordingInstalledLicenseStore(LicenseFixture.ValidLicenseBytes);
        var activationStore = RecordingActivationStore.ActiveFor(LicenseFixture.ValidLicenseBytes);
        var journal = new RecordingJournal(new TrustedTimeState(Now.AddMinutes(-1), 9));
        return new AuthorityFixture(
            CreateAuthority(store, activationStore, journal, Now),
            store,
            activationStore,
            journal);
    }

    internal static AuthorityFixture CreateUninstalled()
    {
        var store = new RecordingInstalledLicenseStore(null);
        var activationStore = new RecordingActivationStore(null);
        var journal = new RecordingJournal(null);
        return new AuthorityFixture(
            CreateAuthority(store, activationStore, journal, Now),
            store,
            activationStore,
            journal);
    }

    internal static AgentLicenseAuthority CreateAuthority(
        IInstalledLicenseStore store,
        ITrustedTimeJournal journal) =>
        CreateAuthority(
            store,
            store.Read() is { } license
                ? RecordingActivationStore.ActiveFor(license)
                : new RecordingActivationStore(null),
            journal,
            Now);

    internal static AgentLicenseAuthority CreateAuthority(
        IInstalledLicenseStore store,
        IAgentActivationStore activationStore,
        ITrustedTimeJournal journal,
        DateTimeOffset now,
        IAgentActivationHistory? activationHistory = null) =>
        new(
            store,
            activationStore,
            journal,
            LicenseFixture.Machine,
            new TestDeviceSigner(),
            new Dictionary<string, byte[]>(StringComparer.Ordinal)
            {
                [LicenseFixture.KeyId] = TestKeys.IssuerPublicKey,
            },
            activationHistory ?? NeverActivatedHistory.Instance,
            new FixedAgentClock(now),
            TimeSpan.FromSeconds(30));
}

internal sealed class RecordingInstalledLicenseStore(byte[]? current) : IInstalledLicenseStore
{
    private byte[]? current = current?.ToArray();
    internal int ReplaceCount { get; private set; }

    public byte[]? Read() => current?.ToArray();

    public void ReplaceAtomically(byte[] license)
    {
        ReplaceCount++;
        current = license.ToArray();
    }
}

internal sealed class FailOnceInstalledLicenseStore : IInstalledLicenseStore
{
    private byte[]? current;
    private bool failNextReplace = true;

    public byte[]? Read() => current?.ToArray();

    public void ReplaceAtomically(byte[] license)
    {
        if (failNextReplace)
        {
            failNextReplace = false;
            throw new IOException("TEST-ONLY simulated atomic license write failure.");
        }
        current = license.ToArray();
    }
}

internal sealed class RecordingActivationStore(AgentActivationRecord? current) : IAgentActivationStore
{
    private AgentActivationRecord? current = current;

    public AgentActivationRecord? Read() => current is null
        ? null
        : current with { CandidateDigest = current.CandidateDigest.ToArray() };

    public void WritePendingAtomically(byte[] candidateDigest)
    {
        current = new AgentActivationRecord(AgentActivationPhase.Pending, candidateDigest.ToArray());
    }

    public void MarkActiveAtomically(byte[] candidateDigest)
    {
        if (current is null ||
            current.Phase != AgentActivationPhase.Pending ||
            !current.CandidateDigest.AsSpan().SequenceEqual(candidateDigest))
        {
            throw new InvalidOperationException("Only the matching pending candidate can become active.");
        }
        current = new AgentActivationRecord(AgentActivationPhase.Active, candidateDigest.ToArray());
    }

    internal static RecordingActivationStore ActiveFor(byte[] license) =>
        new(new AgentActivationRecord(AgentActivationPhase.Active, SHA256.HashData(license)));
}

internal sealed class FailOnceActivationStore : IAgentActivationStore
{
    private AgentActivationRecord? current;
    private bool failNextPendingWrite = true;

    public AgentActivationRecord? Read() => current is null
        ? null
        : current with { CandidateDigest = current.CandidateDigest.ToArray() };

    public void WritePendingAtomically(byte[] candidateDigest)
    {
        if (failNextPendingWrite)
        {
            failNextPendingWrite = false;
            throw new IOException("TEST-ONLY simulated activation pending write failure.");
        }
        current = new(AgentActivationPhase.Pending, candidateDigest.ToArray());
    }

    public void MarkActiveAtomically(byte[] candidateDigest)
    {
        if (current is null || current.Phase != AgentActivationPhase.Pending ||
            !current.CandidateDigest.AsSpan().SequenceEqual(candidateDigest))
            throw new InvalidOperationException("Only the matching pending candidate can become active.");
        current = new(AgentActivationPhase.Active, candidateDigest.ToArray());
    }
}

internal sealed class RecordingActivationHistory : IAgentActivationHistory
{
    private AgentActivationHistoryState current = new(AgentActivationHistoryPhase.Provisioned);

    public AgentActivationHistoryState Read() => current with
    {
        CandidateDigest = current.CandidateDigest?.ToArray(),
    };

    public void BeginActivation(byte[] candidateDigest)
    {
        if (current.Phase != AgentActivationHistoryPhase.Provisioned)
            throw new InvalidOperationException("TEST-ONLY activation history already began.");
        current = new(AgentActivationHistoryPhase.Pending, candidateDigest.ToArray());
    }

    public void MarkActive(byte[] candidateDigest)
    {
        if (current.Phase != AgentActivationHistoryPhase.Pending ||
            !current.CandidateDigest!.AsSpan().SequenceEqual(candidateDigest))
            throw new InvalidOperationException("TEST-ONLY activation history candidate mismatch.");
        current = new(AgentActivationHistoryPhase.Active, candidateDigest.ToArray());
    }
}

internal sealed class RecordingJournal(TrustedTimeState? initial) : ITrustedTimeJournal
{
    internal TrustedTimeState? State { get; private set; } = initial;
    internal int InitializeCount { get; private set; }

    public TrustedTimeState LoadRequired() =>
        State ?? throw new TrustedTimeJournalException("Trusted-time journal is missing.");

    public void Initialize(TrustedTimeState state)
    {
        if (State is not null)
            throw new TrustedTimeJournalException("Trusted-time journal is already initialized.");
        InitializeCount++;
        State = state;
    }

    public void Save(TrustedTimeState state) => State = state;

    internal void Delete() => State = null;
}

internal sealed class FixedAgentClock(DateTimeOffset utcNow) : IAgentClock
{
    public DateTimeOffset UtcNow { get; } = utcNow;
}

internal sealed class TestDeviceSigner : IDeviceAttestationSigner
{
    public byte[] PublicKey => TestKeys.DevicePublicKey.ToArray();

    public byte[] Sign(byte[] value)
    {
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(TestKeys.DevicePrivateSeed, 0));
        signer.BlockUpdate(value, 0, value.Length);
        return signer.GenerateSignature();
    }
}

internal sealed class OneShotReplayStore : IAttestationReplayStore
{
    private readonly HashSet<string> seen = new(StringComparer.Ordinal);
    public bool TryConsume(string nonce, DateTimeOffset expiresAt) => seen.Add(nonce);
}

internal sealed class TemporaryDirectory : IDisposable
{
    internal TemporaryDirectory()
    {
        Path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"dify-license-integration-{Guid.NewGuid():N}");
        Directory.CreateDirectory(Path);
    }

    internal string Path { get; }
    public void Dispose() => Directory.Delete(Path, recursive: true);
}
