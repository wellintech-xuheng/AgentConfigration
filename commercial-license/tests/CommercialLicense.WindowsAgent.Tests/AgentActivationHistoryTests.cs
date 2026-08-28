using System.Security.Cryptography;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class AgentActivationHistoryTests
{
    [Fact]
    public void PendingRecord_SurvivesRestartAndOnlyMatchingCandidateCanCommit()
    {
        using var directory = new TemporaryDirectory();
        var path = Path.Combine(directory.Path, "activation-history.dpapi");
        var protector = new TestSecretProtector();
        var digest = SHA256.HashData("candidate"u8.ToArray());
        PersistentAgentActivationHistory.ProvisionNew(path, protector);
        var first = new PersistentAgentActivationHistory(path, protector);

        first.BeginActivation(digest);

        var restarted = new PersistentAgentActivationHistory(path, protector);
        var pending = restarted.Read();
        Assert.Equal(AgentActivationHistoryPhase.Pending, pending.Phase);
        Assert.Equal(digest, pending.CandidateDigest);
        Assert.Throws<ProtectedStateException>(() =>
            restarted.BeginActivation(SHA256.HashData("other"u8.ToArray())));

        restarted.MarkActive(digest);

        var active = new PersistentAgentActivationHistory(path, protector).Read();
        Assert.Equal(AgentActivationHistoryPhase.Active, active.Phase);
        Assert.Equal(digest, active.CandidateDigest);
    }

    [Fact]
    public void ActiveRecord_CannotBeRevertedToPendingThroughPublicOperations()
    {
        using var directory = new TemporaryDirectory();
        var path = Path.Combine(directory.Path, "activation-history.dpapi");
        var protector = new TestSecretProtector();
        var digest = SHA256.HashData("candidate"u8.ToArray());
        PersistentAgentActivationHistory.ProvisionNew(path, protector);
        var history = new PersistentAgentActivationHistory(path, protector);
        history.BeginActivation(digest);
        history.MarkActive(digest);

        Assert.Throws<ProtectedStateException>(() => history.BeginActivation(digest));
        Assert.Equal(AgentActivationHistoryPhase.Active, history.Read().Phase);
    }
}
