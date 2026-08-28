using System.Security.Cryptography;
using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.Integration.Tests;

public sealed class AgentLicenseAuthorityTests
{
    [Fact]
    public void Snapshot_DerivesEveryBindingFromInstalledLicenseHardwareDeviceAndJournal()
    {
        var fixture = AuthorityFixture.CreateInstalled();

        var snapshot = fixture.Authority.GetSnapshot();

        Assert.Equal(SHA256.HashData(fixture.LicenseBytes), snapshot.LicenseDigest);
        Assert.Equal(fixture.Machine.MachineCode, snapshot.MachineCode);
        Assert.Equal(TestKeys.DevicePublicKey, snapshot.DevicePublicKey);
        Assert.Equal(LicenseFixture.ExpiresAt, snapshot.LicenseExpiresAt);
        Assert.Equal(fixture.Journal.State, snapshot.TrustedTime);
        Assert.Equal(LicenseState.Valid, snapshot.LicenseState);
    }

    [Fact]
    public void Install_InvalidLicense_DoesNotInitializeJournalOrReplacePersistentState()
    {
        var fixture = AuthorityFixture.CreateUninstalled();
        var invalid = LicenseFixture.ValidLicenseBytes.ToArray();
        invalid[^1] ^= 0x01;

        Assert.Throws<LicenseInstallException>(() => fixture.Authority.Install(invalid));

        Assert.Equal(0, fixture.Journal.InitializeCount);
        Assert.Equal(0, fixture.Store.ReplaceCount);
        Assert.Null(fixture.Store.Read());
    }

    [Fact]
    public void Install_FirstValidLicense_InitializesJournalInsideSuccessfulInstallTransaction()
    {
        var fixture = AuthorityFixture.CreateUninstalled();

        fixture.Authority.Install(LicenseFixture.ValidLicenseBytes);

        Assert.Equal(1, fixture.Journal.InitializeCount);
        Assert.Equal(1, fixture.Store.ReplaceCount);
        Assert.Equal(LicenseFixture.ValidLicenseBytes, fixture.Store.Read());
        Assert.Equal(new TrustedTimeState(AuthorityFixture.Now, 0), fixture.Journal.State);
    }

    [Fact]
    public void Snapshot_WhenInstalledLicenseExistsButJournalWasDeleted_LocksInsteadOfReinitializing()
    {
        var fixture = AuthorityFixture.CreateInstalled();
        fixture.Journal.Delete();

        var exception = Assert.Throws<AgentLockedException>(() => fixture.Authority.GetSnapshot());

        Assert.Equal(AgentLockReason.TrustedTimeMissingOrInvalid, exception.Reason);
        Assert.Equal(0, fixture.Journal.InitializeCount);
        Assert.Equal(0, fixture.Store.ReplaceCount);
    }

    [Fact]
    public void Install_WhenActiveLicenseJournalWasDeleted_CannotReinitializeWithSameLicense()
    {
        var fixture = AuthorityFixture.CreateInstalled();
        fixture.Journal.Delete();

        var exception = Assert.Throws<AgentLockedException>(() =>
            fixture.Authority.Install(LicenseFixture.ValidLicenseBytes));

        Assert.Equal(AgentLockReason.TrustedTimeMissingOrInvalid, exception.Reason);
        Assert.Equal(0, fixture.Journal.InitializeCount);
        Assert.Equal(0, fixture.Store.ReplaceCount);
        Assert.Equal(AgentActivationPhase.Active, fixture.ActivationStore.Read()!.Phase);
    }

    [Fact]
    public void Install_WhenJournalInitializedButLicenseWriteFails_RestartOnlyResumesSamePendingCandidate()
    {
        var store = new FailOnceInstalledLicenseStore();
        var activationStore = new RecordingActivationStore(null);
        var journal = new RecordingJournal(null);
        var firstAuthority = AuthorityFixture.CreateAuthority(
            store,
            activationStore,
            journal,
            AuthorityFixture.Now);

        Assert.Throws<LicenseInstallException>(() =>
            firstAuthority.Install(LicenseFixture.ValidLicenseBytes));

        var initializedState = Assert.IsType<TrustedTimeState>(journal.State);
        Assert.Equal(new TrustedTimeState(AuthorityFixture.Now, 0), initializedState);
        Assert.Equal(1, journal.InitializeCount);
        var pending = Assert.IsType<AgentActivationRecord>(activationStore.Read());
        Assert.Equal(AgentActivationPhase.Pending, pending.Phase);
        Assert.Equal(SHA256.HashData(LicenseFixture.ValidLicenseBytes), pending.CandidateDigest);
        Assert.Null(store.Read());

        var restarted = AuthorityFixture.CreateAuthority(
            store,
            activationStore,
            journal,
            AuthorityFixture.Now.AddDays(1));
        var pendingException = Assert.Throws<AgentLockedException>(() => restarted.GetSnapshot());
        Assert.Equal(AgentLockReason.ActivationPending, pendingException.Reason);
        Assert.Throws<LicenseInstallException>(() =>
            restarted.Install(LicenseFixture.OtherValidLicenseBytes));
        Assert.Equal(1, journal.InitializeCount);
        Assert.Equal(initializedState, journal.State);

        restarted.Install(LicenseFixture.ValidLicenseBytes);

        Assert.Equal(1, journal.InitializeCount);
        Assert.Equal(initializedState, journal.State);
        Assert.Equal(LicenseFixture.ValidLicenseBytes, store.Read());
        Assert.Equal(AgentActivationPhase.Active, activationStore.Read()!.Phase);
    }

    [Fact]
    public void Install_WhenHistoryWriteSucceedsButPendingWriteFails_RestartResumesOnlySameCandidate()
    {
        var store = new RecordingInstalledLicenseStore(null);
        var activationStore = new FailOnceActivationStore();
        var activationHistory = new RecordingActivationHistory();
        var journal = new RecordingJournal(null);
        var firstAuthority = AuthorityFixture.CreateAuthority(
            store, activationStore, journal, AuthorityFixture.Now, activationHistory);

        Assert.Throws<LicenseInstallException>(() =>
            firstAuthority.Install(LicenseFixture.ValidLicenseBytes));

        var pendingHistory = activationHistory.Read();
        Assert.Equal(AgentActivationHistoryPhase.Pending, pendingHistory.Phase);
        Assert.Equal(SHA256.HashData(LicenseFixture.ValidLicenseBytes), pendingHistory.CandidateDigest);
        Assert.Null(activationStore.Read());
        Assert.Null(store.Read());
        Assert.Null(journal.State);

        var restarted = AuthorityFixture.CreateAuthority(
            store, activationStore, journal, AuthorityFixture.Now.AddMinutes(1), activationHistory);
        var pendingException = Assert.Throws<AgentLockedException>(() => restarted.GetSnapshot());
        Assert.Equal(AgentLockReason.ActivationPending, pendingException.Reason);
        Assert.Throws<LicenseInstallException>(() =>
            restarted.Install(LicenseFixture.OtherValidLicenseBytes));

        restarted.Install(LicenseFixture.ValidLicenseBytes);

        Assert.Equal(AgentActivationPhase.Active, activationStore.Read()!.Phase);
        Assert.Equal(AgentActivationHistoryPhase.Active, activationHistory.Read().Phase);
        Assert.Equal(LicenseFixture.ValidLicenseBytes, store.Read());
        Assert.Equal(1, journal.InitializeCount);
    }

    [Fact]
    public void Install_WhenCommittedActivationStateWasDeleted_DoesNotTreatDeletionAsCrashRecovery()
    {
        var store = new RecordingInstalledLicenseStore(LicenseFixture.ValidLicenseBytes);
        var activationStore = new RecordingActivationStore(null);
        var activationHistory = new RecordingActivationHistory();
        var digest = SHA256.HashData(LicenseFixture.ValidLicenseBytes);
        activationHistory.BeginActivation(digest);
        activationHistory.MarkActive(digest);
        var journal = new RecordingJournal(new TrustedTimeState(AuthorityFixture.Now, 0));
        var authority = AuthorityFixture.CreateAuthority(
            store, activationStore, journal, AuthorityFixture.Now, activationHistory);

        var exception = Assert.Throws<AgentLockedException>(() =>
            authority.Install(LicenseFixture.ValidLicenseBytes));

        Assert.Equal(AgentLockReason.InvalidLicense, exception.Reason);
        Assert.Null(activationStore.Read());
        Assert.Equal(0, store.ReplaceCount);
        Assert.Equal(0, journal.InitializeCount);
    }

    [Fact]
    public void Attest_ReusesAuthorityReplayCacheAndRejectsSecondUseOfSameNonce()
    {
        var fixture = AuthorityFixture.CreateInstalled();
        var request = ValidChallenge();

        fixture.Authority.Attest(request);

        Assert.Throws<AttestationException>(() => fixture.Authority.Attest(request));
    }

    [Theory]
    [InlineData("purpose")]
    [InlineData("audience")]
    [InlineData("gateway_identity")]
    public void Attest_RejectsValuesOutsideFixedProtocolDomain(string field)
    {
        var fixture = AuthorityFixture.CreateInstalled();
        var request = ValidChallenge();
        request = field switch
        {
            "purpose" => request with { Purpose = "wrong-purpose" },
            "audience" => request with { Audience = "wrong-audience" },
            "gateway_identity" => request with { GatewayIdentity = "wrong-gateway" },
            _ => throw new InvalidOperationException(field),
        };

        Assert.Throws<AttestationException>(() => fixture.Authority.Attest(request));
    }

    private static AgentChallengeRequest ValidChallenge() => new(
        ProtocolVersion: 1,
        Purpose: AgentLicenseAuthority.RequiredAttestationPurpose,
        Audience: AgentLicenseAuthority.RequiredAttestationAudience,
        Nonce: Enumerable.Repeat((byte)0x5A, 32).ToArray(),
        GatewayIdentity: AgentLicenseAuthority.RequiredGatewayIdentity);
}
