using System.Security.Cryptography;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public interface IAgentClock { DateTimeOffset UtcNow { get; } }

public enum AgentLockReason
{
    Unlicensed, InvalidLicense, MachineBindingMismatch, DeviceBindingMismatch,
    TrustedTimeMissingOrInvalid, ClockRollback, Expired, InvalidChallenge, ActivationPending,
}

public sealed class AgentLockedException : Exception
{
    public AgentLockedException(AgentLockReason reason, string message) : base(message) => Reason = reason;
    public AgentLockedException(AgentLockReason reason, string message, Exception inner) : base(message, inner) => Reason = reason;
    public AgentLockReason Reason { get; }
}

public sealed record AgentLicenseSnapshot(byte[] LicenseDigest, string MachineCode, byte[] DevicePublicKey,
    DateTimeOffset? LicenseExpiresAt, TrustedTimeState TrustedTime, LicenseState LicenseState);

public sealed record AgentChallengeRequest(int ProtocolVersion, string Purpose, string Audience, byte[] Nonce,
    string GatewayIdentity);

public sealed record AgentAttestationResponse(int ProtocolVersion, string Purpose, string Audience, string Nonce,
    string Caller, string LicenseDigest, string MachineCode, string DevicePublicKey, DateTimeOffset IssuedAt,
    DateTimeOffset ExpiresAt, byte[] Signature);

public sealed class AgentLicenseAuthority
{
    public const string RequiredAttestationPurpose = CommercialLicenseProtocol.AttestationPurpose;
    public const string RequiredAttestationAudience = CommercialLicenseProtocol.AttestationAudience;
    public const string RequiredGatewayIdentity = CommercialLicenseProtocol.GatewayIdentity;

    private readonly IInstalledLicenseStore _store;
    private readonly IAgentActivationStore _activationStore;
    private readonly IAgentActivationHistory _activationHistory;
    private readonly ITrustedTimeJournal _journal;
    private readonly Func<MachineIdentity> _getMachineIdentity;
    private readonly IDeviceAttestationSigner _deviceSigner;
    private readonly Func<LicenseDocument, LicenseVerificationResult> _verifyIssuer;
    private readonly IAgentClock _clock;
    private readonly TimeSpan _attestationLifetime;
    private readonly NonceReplayCache _replayCache;
    private readonly object _sync = new();

    internal AgentLicenseAuthority(IInstalledLicenseStore store, IAgentActivationStore activationStore,
        ITrustedTimeJournal journal, MachineIdentity machine, IDeviceAttestationSigner deviceSigner,
        IReadOnlyDictionary<string, byte[]> embeddedIssuerKeys, IAgentClock clock, TimeSpan attestationLifetime)
        : this(store, activationStore, journal, machine, deviceSigner, embeddedIssuerKeys,
            NeverActivatedHistory.Instance, clock, attestationLifetime)
    {
    }

    internal AgentLicenseAuthority(IInstalledLicenseStore store, IAgentActivationStore activationStore,
        ITrustedTimeJournal journal, MachineIdentity machine, IDeviceAttestationSigner deviceSigner,
        IReadOnlyDictionary<string, byte[]> embeddedIssuerKeys, IAgentActivationHistory activationHistory,
        IAgentClock clock, TimeSpan attestationLifetime)
        : this(store, activationStore, journal, () => machine, deviceSigner,
            CreateTestVerifier(embeddedIssuerKeys), activationHistory, clock, attestationLifetime)
    {
    }

    private AgentLicenseAuthority(IInstalledLicenseStore store, IAgentActivationStore activationStore,
        ITrustedTimeJournal journal, Func<MachineIdentity> getMachineIdentity, IDeviceAttestationSigner deviceSigner,
        Func<LicenseDocument, LicenseVerificationResult> verifyIssuer, IAgentActivationHistory activationHistory, IAgentClock clock,
        TimeSpan attestationLifetime)
    {
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _activationStore = activationStore ?? throw new ArgumentNullException(nameof(activationStore));
        _activationHistory = activationHistory ?? throw new ArgumentNullException(nameof(activationHistory));
        _journal = journal ?? throw new ArgumentNullException(nameof(journal));
        _getMachineIdentity = getMachineIdentity ?? throw new ArgumentNullException(nameof(getMachineIdentity));
        _deviceSigner = deviceSigner ?? throw new ArgumentNullException(nameof(deviceSigner));
        _verifyIssuer = verifyIssuer ?? throw new ArgumentNullException(nameof(verifyIssuer));
        _clock = clock ?? throw new ArgumentNullException(nameof(clock));
        if (attestationLifetime <= TimeSpan.Zero || attestationLifetime > CommercialLicenseProtocol.MaximumAttestationLifetime)
            throw new ArgumentOutOfRangeException(nameof(attestationLifetime));
        _attestationLifetime = attestationLifetime;
        _replayCache = new NonceReplayCache(attestationLifetime);
    }

    public static AgentLicenseAuthority CreateProduction(IInstalledLicenseStore store,
        IAgentActivationStore activationStore, ITrustedTimeJournal journal, IMachineIdentityProvider machineIdentityProvider,
        IDeviceAttestationSigner deviceSigner, IAgentActivationHistory activationHistory, IAgentClock clock,
        TimeSpan attestationLifetime) =>
        new(store, activationStore, journal, machineIdentityProvider.GetMachineIdentity, deviceSigner, ProductionIssuerTrustAnchors.Verify,
            activationHistory, clock, attestationLifetime);

    public void Install(byte[] candidate)
    {
        ArgumentNullException.ThrowIfNull(candidate);
        if (candidate.Length is 0 or > 64 * 1024)
            throw new LicenseInstallException("License candidate size is invalid.");
        lock (_sync)
        {
            try
            {
                var now = CanonicalSecond(_clock.UtcNow);
                LicenseDocument document;
                try
                {
                    document = ValidateDocument(candidate);
                    if (LicensePolicy.Evaluate(document.Payload, now) == LicenseState.Expired)
                        throw new AgentLockedException(AgentLockReason.Expired, "Expired license cannot be installed.");
                }
                catch (AgentLockedException exception)
                {
                    throw new LicenseInstallException("License candidate validation failed.", exception);
                }
                var digest = SHA256.HashData(candidate);
                var activation = _activationStore.Read();
                var history = _activationHistory.Read();

                if (activation is null)
                {
                    var orphanedLicense = _store.Read();
                    if (history.Phase == AgentActivationHistoryPhase.Active)
                        throw new AgentLockedException(AgentLockReason.InvalidLicense,
                            "Activation state was removed after activation began.");
                    if (orphanedLicense is not null)
                        throw new AgentLockedException(AgentLockReason.InvalidLicense, "License exists without activation state.");
                    if (history.Phase == AgentActivationHistoryPhase.Pending)
                    {
                        if (!CryptographicOperations.FixedTimeEquals(history.CandidateDigest!, digest))
                            throw new LicenseInstallException("Only the byte-identical pending license can resume activation.");
                        EnsureJournalWasNotInitializedWithoutActivationState();
                    }
                    else
                    {
                        _activationHistory.BeginActivation(digest);
                        history = _activationHistory.Read();
                    }
                    _activationStore.WritePendingAtomically(digest);
                    activation = new(AgentActivationPhase.Pending, digest);
                }

                if (activation.Phase == AgentActivationPhase.Pending)
                {
                    if (!CryptographicOperations.FixedTimeEquals(activation.CandidateDigest, digest))
                        throw new LicenseInstallException("Only the byte-identical pending license can resume activation.");
                    if (history.Phase is AgentActivationHistoryPhase.Pending or AgentActivationHistoryPhase.Untracked)
                    {
                        if (history.Phase == AgentActivationHistoryPhase.Pending &&
                            !CryptographicOperations.FixedTimeEquals(history.CandidateDigest!, digest))
                            throw new AgentLockedException(AgentLockReason.InvalidLicense,
                                "Activation state does not match activation history.");
                        CompleteFirstActivation(candidate, digest, now, history.Phase);
                    }
                    else if (history.Phase == AgentActivationHistoryPhase.Active)
                    {
                        CompleteEstablishedActivation(candidate, digest, now);
                    }
                    else
                    {
                        throw new AgentLockedException(AgentLockReason.InvalidLicense,
                            "Pending activation has no protected activation history.");
                    }
                    return;
                }

                if (history.Phase is not (AgentActivationHistoryPhase.Active or AgentActivationHistoryPhase.Untracked))
                    throw new AgentLockedException(AgentLockReason.InvalidLicense,
                        "Active activation state has no committed activation history.");

                var existing = _store.Read() ?? throw new AgentLockedException(AgentLockReason.InvalidLicense,
                    "Active activation state has no installed license.");
                if (!CryptographicOperations.FixedTimeEquals(activation.CandidateDigest, SHA256.HashData(existing)))
                    throw new AgentLockedException(AgentLockReason.InvalidLicense, "License does not match activation state.");
                var trustedTime = LoadTrustedTime();
                EnsureClock(trustedTime, now);
                _activationStore.WritePendingAtomically(digest);
                _store.ReplaceAtomically(candidate);
                var advanced = TrustedTimePolicy.Advance(now, trustedTime, CommercialLicenseProtocol.ClockRollbackTolerance);
                if (advanced != trustedTime)
                    _journal.Save(advanced);
                _activationStore.MarkActiveAtomically(digest);
            }
            catch (AgentLockedException) { throw; }
            catch (LicenseInstallException) { throw; }
            catch (Exception exception) { throw new LicenseInstallException("License installation failed.", exception); }
        }
    }

    public AgentLicenseSnapshot GetSnapshot()
    {
        lock (_sync)
            return GetSnapshotAt(CanonicalSecond(_clock.UtcNow));
    }

    public AgentAttestationResponse Attest(AgentChallengeRequest challenge)
    {
        ArgumentNullException.ThrowIfNull(challenge);
        if (challenge.ProtocolVersion != CommercialLicenseProtocol.Version ||
            !string.Equals(challenge.Purpose, RequiredAttestationPurpose, StringComparison.Ordinal) ||
            !string.Equals(challenge.Audience, RequiredAttestationAudience, StringComparison.Ordinal) ||
            !string.Equals(challenge.GatewayIdentity, RequiredGatewayIdentity, StringComparison.Ordinal) ||
            challenge.Nonce is null || challenge.Nonce.Length != CommercialLicenseProtocol.NonceBytes)
            throw new AttestationException("Attestation challenge is outside the fixed protocol domain.");

        lock (_sync)
        {
            var now = CanonicalSecond(_clock.UtcNow);
            var snapshot = GetSnapshotAt(now);
            var machine = _getMachineIdentity();
            var service = new AttestationService(machine, _deviceSigner, _replayCache, _attestationLifetime);
            var envelope = service.Create(new AttestationRequest(RequiredAttestationAudience,
                RequiredGatewayIdentity, challenge.Nonce, snapshot.LicenseDigest), now);
            return new(CommercialLicenseProtocol.Version, RequiredAttestationPurpose, RequiredAttestationAudience,
                Base64Url.Encode(challenge.Nonce), RequiredGatewayIdentity, Base64Url.Encode(snapshot.LicenseDigest),
                snapshot.MachineCode, Base64Url.Encode(snapshot.DevicePublicKey), now, now + _attestationLifetime,
                envelope.Signature);
        }
    }

    private AgentLicenseSnapshot GetSnapshotAt(DateTimeOffset now)
    {
        var activation = _activationStore.Read();
        var history = _activationHistory.Read();
        if (activation is null)
        {
            if (history.Phase == AgentActivationHistoryPhase.Pending)
                throw new AgentLockedException(AgentLockReason.ActivationPending,
                    "First license activation was interrupted before pending state was persisted.");
            throw new AgentLockedException(
                history.Phase == AgentActivationHistoryPhase.Active ? AgentLockReason.InvalidLicense : AgentLockReason.Unlicensed,
                history.Phase == AgentActivationHistoryPhase.Active
                    ? "Activation state was removed after activation began."
                    : "Device has not been activated.");
        }
        if (activation.Phase == AgentActivationPhase.Pending)
            throw new AgentLockedException(AgentLockReason.ActivationPending, "License activation is pending recovery.");
        if (history.Phase is not (AgentActivationHistoryPhase.Active or AgentActivationHistoryPhase.Untracked))
            throw new AgentLockedException(AgentLockReason.InvalidLicense,
                "Active activation state has no committed activation history.");
        var bytes = _store.Read() ?? throw new AgentLockedException(AgentLockReason.InvalidLicense, "Active license is missing.");
        var digest = SHA256.HashData(bytes);
        if (!CryptographicOperations.FixedTimeEquals(activation.CandidateDigest, digest))
            throw new AgentLockedException(AgentLockReason.InvalidLicense, "License does not match activation state.");
        var machine = _getMachineIdentity();
        var document = ValidateDocument(bytes, machine);
        var trustedTime = LoadTrustedTime();
        EnsureClock(trustedTime, now);
        var advanced = TrustedTimePolicy.Advance(now, trustedTime, CommercialLicenseProtocol.ClockRollbackTolerance);
        if (advanced != trustedTime)
            _journal.Save(advanced);
        var state = LicensePolicy.Evaluate(document.Payload, now);
        if (state == LicenseState.Expired)
            throw new AgentLockedException(AgentLockReason.Expired, "License is beyond its grace period.");
        return new(digest, machine.MachineCode, _deviceSigner.PublicKey.ToArray(), document.Payload.ExpiresAt,
            advanced, state);
    }

    private LicenseDocument ValidateDocument(byte[] bytes) => ValidateDocument(bytes, _getMachineIdentity());

    private void CompleteFirstActivation(byte[] candidate, byte[] digest, DateTimeOffset now,
        AgentActivationHistoryPhase historyPhase)
    {
        var existing = _store.Read();
        TrustedTimeState trustedTime;
        try
        {
            trustedTime = _journal.LoadRequired();
            EnsureClock(trustedTime, now);
        }
        catch (TrustedTimeJournalException) when (existing is null)
        {
            _journal.Initialize(new TrustedTimeState(now, 0));
            trustedTime = new(now, 0);
        }
        catch (TrustedTimeJournalException exception)
        {
            throw new AgentLockedException(AgentLockReason.TrustedTimeMissingOrInvalid,
                "Installed license has no valid trusted-time state.", exception);
        }

        if (existing is not null &&
            !CryptographicOperations.FixedTimeEquals(SHA256.HashData(existing), digest))
            throw new AgentLockedException(AgentLockReason.InvalidLicense,
                "Installed license does not match pending first activation.");
        if (existing is null)
            _store.ReplaceAtomically(candidate);
        if (historyPhase != AgentActivationHistoryPhase.Untracked)
            _activationHistory.MarkActive(digest);
        _activationStore.MarkActiveAtomically(digest);
    }

    private void CompleteEstablishedActivation(byte[] candidate, byte[] digest, DateTimeOffset now)
    {
        var trustedTime = LoadTrustedTime();
        EnsureClock(trustedTime, now);
        _store.ReplaceAtomically(candidate);
        var advanced = TrustedTimePolicy.Advance(now, trustedTime, CommercialLicenseProtocol.ClockRollbackTolerance);
        if (advanced != trustedTime)
            _journal.Save(advanced);
        _activationStore.MarkActiveAtomically(digest);
    }

    private void EnsureJournalWasNotInitializedWithoutActivationState()
    {
        try
        {
            _ = _journal.LoadRequired();
            throw new AgentLockedException(AgentLockReason.InvalidLicense,
                "Activation state was removed after trusted-time initialization.");
        }
        catch (TrustedTimeJournalException)
        {
            // Missing state is expected only in the crash window after the monotonic history write.
            // A partial or corrupt journal is rejected by Initialize rather than overwritten.
        }
    }

    private LicenseDocument ValidateDocument(byte[] bytes, MachineIdentity machine)
    {
        LicenseDocument document;
        try { document = LicenseDocument.ParseStrict(bytes); }
        catch (LicenseFormatException exception)
        { throw new AgentLockedException(AgentLockReason.InvalidLicense, "License is malformed.", exception); }
        var verification = _verifyIssuer(document);
        if (!verification.IsValid)
            throw new AgentLockedException(AgentLockReason.InvalidLicense, $"License verification failed: {verification.Failure}.");
        if (!string.Equals(document.Payload.MachineCode, machine.MachineCode, StringComparison.Ordinal))
            throw new AgentLockedException(AgentLockReason.MachineBindingMismatch, "License belongs to another machine.");
        if (!_deviceSigner.PublicKey.AsSpan().SequenceEqual(document.Payload.DevicePublicKey))
            throw new AgentLockedException(AgentLockReason.DeviceBindingMismatch, "License belongs to another device key.");
        return document;
    }

    private TrustedTimeState LoadTrustedTime()
    {
        try { return _journal.LoadRequired(); }
        catch (TrustedTimeJournalException exception)
        {
            throw new AgentLockedException(AgentLockReason.TrustedTimeMissingOrInvalid,
                "Trusted-time state is missing or invalid.", exception);
        }
    }

    private static void EnsureClock(TrustedTimeState state, DateTimeOffset now)
    {
        if (TrustedTimePolicy.Evaluate(now, state, CommercialLicenseProtocol.ClockRollbackTolerance) == TrustedTimeResult.ClockRollback)
            throw new AgentLockedException(AgentLockReason.ClockRollback, "System clock rollback was detected.");
    }

    private static DateTimeOffset CanonicalSecond(DateTimeOffset value) =>
        LicenseDocument.ParseTimestamp(LicenseDocument.FormatTimestamp(value), "now");

    private static Func<LicenseDocument, LicenseVerificationResult> CreateTestVerifier(
        IReadOnlyDictionary<string, byte[]> keys)
    {
        ArgumentNullException.ThrowIfNull(keys);
        var snapshot = keys.ToDictionary(item => item.Key, item => item.Value.ToArray(), StringComparer.Ordinal);
        return document => LicenseVerifier.Verify(document, snapshot);
    }
}
