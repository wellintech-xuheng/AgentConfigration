using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;

namespace CommercialLicense.WindowsAgent.Tests;

public sealed class WindowsHardwareIdentityProviderTests
{
    [Fact]
    public void GetMachineIdentity_UsesMachineGuidBiosUuidAndBaseboardSerial()
    {
        var source = new RecordingHardwareSource
        {
            MachineGuid = "11111111-1111-4111-8111-111111111111",
            BiosUuid = "22222222-2222-4222-8222-222222222222",
            BaseboardSerial = "BOARD-ABC-123",
        };
        var provider = new WindowsHardwareIdentityProvider(source);

        var identity = provider.GetMachineIdentity();

        Assert.Equal(
            MachineIdentity.Create(source.MachineGuid, source.BiosUuid, source.BaseboardSerial),
            identity);
        Assert.Equal(1, source.MachineGuidReads);
        Assert.Equal(1, source.BiosUuidReads);
        Assert.Equal(1, source.BaseboardSerialReads);
    }

    [Theory]
    [InlineData(null, "22222222-2222-4222-8222-222222222222", "BOARD-ABC-123")]
    [InlineData("11111111-1111-4111-8111-111111111111", null, "BOARD-ABC-123")]
    [InlineData("11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222", null)]
    public void GetMachineIdentity_WhenAnyHardwareInputIsMissing_FailsClosed(
        string? machineGuid,
        string? biosUuid,
        string? baseboardSerial)
    {
        var source = new RecordingHardwareSource
        {
            MachineGuid = machineGuid!,
            BiosUuid = biosUuid!,
            BaseboardSerial = baseboardSerial!,
        };
        var provider = new WindowsHardwareIdentityProvider(source);

        Assert.Throws<MachineIdentityException>(() => provider.GetMachineIdentity());
    }
}
