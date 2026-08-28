using System.Text.Json;

namespace CommercialLicense.Gateway.Tests;

public sealed class StatusProjectionTests
{
    [Fact]
    public void Status_response_does_not_expose_raw_hardware_signature_or_license_document()
    {
        var snapshot = new GatewayInternalSnapshot(
            State: GatewayLicenseState.Valid,
            Customer: "Example Customer",
            ExpiresAt: null,
            GraceEndsAt: null,
            MachineCode: "DIFY-WIN1-PUBLICMACHINECODE",
            RawMachineGuid: "secret-machine-guid",
            RawBiosUuid: "secret-bios-uuid",
            RawBoardSerial: "secret-board-serial",
            LicenseSignature: "secret-license-signature",
            AttestationSignature: "secret-attestation-signature",
            LicenseDocument: "secret-license-document");

        var response = GatewayStatusPresenter.Create(snapshot);
        var json = JsonSerializer.Serialize(response);

        Assert.Contains("valid", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("secret-machine-guid", json, StringComparison.Ordinal);
        Assert.DoesNotContain("secret-bios-uuid", json, StringComparison.Ordinal);
        Assert.DoesNotContain("secret-board-serial", json, StringComparison.Ordinal);
        Assert.DoesNotContain("secret-license-signature", json, StringComparison.Ordinal);
        Assert.DoesNotContain("secret-attestation-signature", json, StringComparison.Ordinal);
        Assert.DoesNotContain("secret-license-document", json, StringComparison.Ordinal);
        Assert.DoesNotContain("signature", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("machineGuid", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("biosUuid", json, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("boardSerial", json, StringComparison.OrdinalIgnoreCase);
    }
}
