using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public sealed class TrustedTimeJournalException : Exception
{
    public TrustedTimeJournalException(string message) : base(message) { }
    public TrustedTimeJournalException(string message, Exception innerException) : base(message, innerException) { }
}

public interface ITrustedTimeJournal
{
    TrustedTimeState LoadRequired();
    void Initialize(TrustedTimeState state);
    void Save(TrustedTimeState state);
}

public sealed class DualSlotTrustedTimeJournal : ITrustedTimeJournal
{
    public const string SlotAName = "trusted-time-a";
    public const string SlotBName = "trusted-time-b";

    private readonly IProtectedBlobStore _store;
    private readonly byte[] _privateSeed;
    private readonly byte[] _publicKey;

    public DualSlotTrustedTimeJournal(IProtectedBlobStore store, byte[] privateSeed, byte[] publicKey)
    {
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _privateSeed = privateSeed?.ToArray() ?? throw new ArgumentNullException(nameof(privateSeed));
        _publicKey = publicKey?.ToArray() ?? throw new ArgumentNullException(nameof(publicKey));
        if (_privateSeed.Length != 32 || _publicKey.Length != 32)
            throw new ArgumentException("Trusted-time Ed25519 keys must be 32 bytes.");
    }

    public TrustedTimeState LoadRequired()
    {
        try
        {
            var rawA = _store.Read(SlotAName);
            var rawB = _store.Read(SlotBName);
            if (rawA is null || rawB is null)
                throw new TrustedTimeJournalException("Both authenticated trusted-time slots are required after initialization.");
            var slotA = TrustedTimeStateCodec.DecodeAndVerify(rawA, _publicKey);
            var slotB = TrustedTimeStateCodec.DecodeAndVerify(rawB, _publicKey);
            return slotA.Sequence >= slotB.Sequence ? slotA : slotB;
        }
        catch (TrustedTimeJournalException)
        {
            throw;
        }
        catch (Exception exception) when (exception is TrustedTimeStateException or ProtectedStateException)
        {
            throw new TrustedTimeJournalException("Trusted-time journal is missing, corrupt, or unauthenticated.", exception);
        }
    }

    public void Initialize(TrustedTimeState state)
    {
        ArgumentNullException.ThrowIfNull(state);
        try
        {
            var rawA = _store.Read(SlotAName);
            var rawB = _store.Read(SlotBName);
            if (rawA is not null || rawB is not null)
                throw new TrustedTimeJournalException("Trusted-time journal is already initialized or partially present.");
            var encoded = TrustedTimeStateCodec.Encode(state.LastSeenUtc, state.Sequence, _privateSeed);
            _store.WriteAtomically(SlotAName, encoded);
            _store.WriteAtomically(SlotBName, encoded);
        }
        catch (TrustedTimeJournalException)
        {
            throw;
        }
        catch (Exception exception) when (exception is TrustedTimeStateException or ProtectedStateException)
        {
            throw new TrustedTimeJournalException("Unable to initialize trusted-time journal.", exception);
        }
    }

    public void Save(TrustedTimeState state)
    {
        ArgumentNullException.ThrowIfNull(state);
        try
        {
            var rawA = _store.Read(SlotAName);
            var rawB = _store.Read(SlotBName);
            if (rawA is null || rawB is null)
                throw new TrustedTimeJournalException("Both trusted-time journal slots are required for an update.");
            var encoded = TrustedTimeStateCodec.Encode(state.LastSeenUtc, state.Sequence, _privateSeed);
            var slotA = TrustedTimeStateCodec.DecodeAndVerify(rawA, _publicKey);
            var slotB = TrustedTimeStateCodec.DecodeAndVerify(rawB, _publicKey);
            var target = slotA.Sequence <= slotB.Sequence ? SlotAName : SlotBName;
            _store.WriteAtomically(target, encoded);
        }
        catch (Exception exception) when (exception is TrustedTimeStateException or ProtectedStateException)
        {
            throw new TrustedTimeJournalException("Unable to update trusted-time journal.", exception);
        }
    }

}
