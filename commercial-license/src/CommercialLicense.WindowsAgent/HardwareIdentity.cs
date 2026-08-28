using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public interface IWindowsHardwareSource
{
    string ReadMachineGuid();
    string ReadBiosUuid();
    string ReadBaseboardSerial();
}

public interface IMachineIdentityProvider
{
    MachineIdentity GetMachineIdentity();
}

public sealed class WindowsHardwareIdentityProvider : IMachineIdentityProvider
{
    private readonly IWindowsHardwareSource _source;

    public WindowsHardwareIdentityProvider(IWindowsHardwareSource source) =>
        _source = source ?? throw new ArgumentNullException(nameof(source));

    public MachineIdentity GetMachineIdentity() => MachineIdentity.Create(
        _source.ReadMachineGuid(),
        _source.ReadBiosUuid(),
        _source.ReadBaseboardSerial());
}
