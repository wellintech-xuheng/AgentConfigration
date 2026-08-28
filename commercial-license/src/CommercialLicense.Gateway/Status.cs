using System.Text.Json.Serialization;

namespace Dify.CommercialLicense.Gateway;

[JsonConverter(typeof(JsonStringEnumConverter<GatewayLicenseState>))]
public enum GatewayLicenseState
{
    Unlicensed,
    Valid,
    Grace,
    Locked,
}

public sealed record GatewayInternalSnapshot(
    GatewayLicenseState State,
    string? Customer,
    DateTimeOffset? ExpiresAt,
    DateTimeOffset? GraceEndsAt,
    string MachineCode,
    string? RawMachineGuid,
    string? RawBiosUuid,
    string? RawBoardSerial,
    string? LicenseSignature,
    string? AttestationSignature,
    string? LicenseDocument);

public sealed record GatewayStatusResponse(
    [property: JsonPropertyName("state")] string State,
    [property: JsonPropertyName("customer")] string? Customer,
    [property: JsonPropertyName("expires_at")] DateTimeOffset? ExpiresAt,
    [property: JsonPropertyName("grace_ends_at")] DateTimeOffset? GraceEndsAt,
    [property: JsonPropertyName("machine_code")] string MachineCode);

public static class GatewayStatusPresenter
{
    public static GatewayStatusResponse Create(GatewayInternalSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        return new(
            snapshot.State.ToString().ToLowerInvariant(),
            snapshot.Customer,
            snapshot.ExpiresAt,
            snapshot.GraceEndsAt,
            snapshot.MachineCode);
    }
}
