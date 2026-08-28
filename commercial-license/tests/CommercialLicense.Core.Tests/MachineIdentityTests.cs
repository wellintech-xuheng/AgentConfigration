using Dify.CommercialLicense.Core;

namespace CommercialLicense.Core.Tests;

public sealed class MachineIdentityTests
{
    [Fact]
    public void Equivalent_hardware_identifier_formatting_produces_the_same_machine_code()
    {
        var first = MachineIdentity.Create(
            " {00112233-4455-6677-8899-aabbccddeeff} ",
            "AABBCCDD-EEFF-0011-2233-445566778899",
            " board   serial  123 ");
        var second = MachineIdentity.Create(
            "00112233-4455-6677-8899-AABBCCDDEEFF",
            "{aabbccdd-eeff-0011-2233-445566778899}",
            "BOARD SERIAL 123");

        Assert.Equal(first.MachineCode, second.MachineCode);
        Assert.StartsWith("DIFY-WIN1-", first.MachineCode, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("10112233-4455-6677-8899-aabbccddeeff", "AABBCCDD-EEFF-0011-2233-445566778899", "BOARD SERIAL 123")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "BABBCCDD-EEFF-0011-2233-445566778899", "BOARD SERIAL 123")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "AABBCCDD-EEFF-0011-2233-445566778899", "BOARD SERIAL 124")]
    public void Changing_any_hardware_identifier_changes_the_machine_code(string machineGuid, string biosUuid, string boardSerial)
    {
        var baseline = MachineIdentity.Create(
            "00112233-4455-6677-8899-aabbccddeeff",
            "AABBCCDD-EEFF-0011-2233-445566778899",
            "BOARD SERIAL 123");

        var changed = MachineIdentity.Create(machineGuid, biosUuid, boardSerial);

        Assert.NotEqual(baseline.MachineCode, changed.MachineCode);
    }

    [Theory]
    [InlineData("", "AABBCCDD-EEFF-0011-2233-445566778899", "BOARD SERIAL 123")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "00000000-0000-0000-0000-000000000000", "BOARD SERIAL 123")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "AABBCCDD-EEFF-0011-2233-445566778899", "To Be Filled By O.E.M.")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "AABBCCDD-EEFF-0011-2233-445566778899", "Default string")]
    [InlineData("00112233-4455-6677-8899-aabbccddeeff", "AABBCCDD-EEFF-0011-2233-445566778899", "Unknown")]
    public void Missing_zero_or_vendor_placeholder_identifiers_are_rejected(string machineGuid, string biosUuid, string boardSerial)
    {
        Assert.Throws<MachineIdentityException>(() => MachineIdentity.Create(machineGuid, biosUuid, boardSerial));
    }
}
