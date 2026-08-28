using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class DualSlotTrustedTimeJournalTests
{
    [Fact]
    public void LoadRequired_SelectsHighestValidSequence()
    {
        var store = new MemoryProtectedBlobStore();
        store.Set(
            DualSlotTrustedTimeJournal.SlotAName,
            TrustedTimeStateCodec.Encode(Instant(1), 4, TestDeviceKey.PrivateSeed));
        store.Set(
            DualSlotTrustedTimeJournal.SlotBName,
            TrustedTimeStateCodec.Encode(Instant(2), 9, TestDeviceKey.PrivateSeed));
        var journal = CreateJournal(store);

        var state = journal.LoadRequired();

        Assert.Equal(9, state.Sequence);
        Assert.Equal(Instant(2), state.LastSeenUtc);
    }

    [Theory]
    [InlineData(DualSlotTrustedTimeJournal.SlotAName)]
    [InlineData(DualSlotTrustedTimeJournal.SlotBName)]
    public void LoadRequired_WhenOneSlotIsCorrupt_FailsClosed(string corruptSlot)
    {
        var store = new MemoryProtectedBlobStore();
        store.Set(
            DualSlotTrustedTimeJournal.SlotAName,
            TrustedTimeStateCodec.Encode(Instant(1), 4, TestDeviceKey.PrivateSeed));
        store.Set(
            DualSlotTrustedTimeJournal.SlotBName,
            TrustedTimeStateCodec.Encode(Instant(2), 9, TestDeviceKey.PrivateSeed));
        store.Set(corruptSlot, [0x7B, 0x22, 0x70]);
        var journal = CreateJournal(store);

        Assert.Throws<TrustedTimeJournalException>(() => journal.LoadRequired());
    }

    [Fact]
    public void LoadRequired_WhenBothSlotsAreMissing_FailsClosed()
    {
        var journal = CreateJournal(new MemoryProtectedBlobStore());

        Assert.Throws<TrustedTimeJournalException>(() => journal.LoadRequired());
    }

    [Fact]
    public void Initialize_SeedsBothSlotsWithAuthenticatedRedundantState()
    {
        var store = new MemoryProtectedBlobStore();
        var journal = CreateJournal(store);
        var initialState = new TrustedTimeState(Instant(1), 0);

        journal.Initialize(initialState);

        Assert.Equal(2, store.AtomicWriteNames.Count);
        Assert.Contains(DualSlotTrustedTimeJournal.SlotAName, store.AtomicWriteNames);
        Assert.Contains(DualSlotTrustedTimeJournal.SlotBName, store.AtomicWriteNames);
        var stateA = TrustedTimeStateCodec.DecodeAndVerify(
            Assert.IsType<byte[]>(store.Read(DualSlotTrustedTimeJournal.SlotAName)),
            TestDeviceKey.PublicKey);
        var stateB = TrustedTimeStateCodec.DecodeAndVerify(
            Assert.IsType<byte[]>(store.Read(DualSlotTrustedTimeJournal.SlotBName)),
            TestDeviceKey.PublicKey);
        Assert.Equal(initialState, stateA);
        Assert.Equal(initialState, stateB);
        Assert.Equal(initialState, journal.LoadRequired());
    }

    [Fact]
    public void Save_WritesNextSequenceToOtherSlotAtomically()
    {
        var store = new MemoryProtectedBlobStore();
        store.Set(
            DualSlotTrustedTimeJournal.SlotAName,
            TrustedTimeStateCodec.Encode(Instant(1), 4, TestDeviceKey.PrivateSeed));
        store.Set(
            DualSlotTrustedTimeJournal.SlotBName,
            TrustedTimeStateCodec.Encode(Instant(2), 5, TestDeviceKey.PrivateSeed));
        var journal = CreateJournal(store);

        journal.Save(new TrustedTimeState(Instant(3), 6));

        Assert.Equal(DualSlotTrustedTimeJournal.SlotAName, store.LastAtomicWriteName);
        var saved = TrustedTimeStateCodec.DecodeAndVerify(
            store.ReadRequired(DualSlotTrustedTimeJournal.SlotAName),
            TestDeviceKey.PublicKey);
        Assert.Equal(6, saved.Sequence);
        Assert.Equal(Instant(3), saved.LastSeenUtc);
    }

    private static DualSlotTrustedTimeJournal CreateJournal(IProtectedBlobStore store) =>
        new(store, TestDeviceKey.PrivateSeed, TestDeviceKey.PublicKey);

    private static DateTimeOffset Instant(int minute) =>
        new(2026, 8, 26, 0, minute, 0, TimeSpan.Zero);
}
