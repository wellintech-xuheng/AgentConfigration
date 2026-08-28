namespace Dify.CommercialLicense.Core;

public static class CommercialLicenseProtocol
{
    public const int Version = 1;
    public const string AttestationPurpose = "host-attestation";
    public const string AttestationAudience = "dify-commercial-gateway";
    public const string GatewayIdentity = "commercial-license-gateway";
    public const string AttestationSignatureDomain = "DIFY-COMMERCIAL-HOST-ATTESTATION-V1";
    public const int NonceBytes = 32;
    public const int LicenseDigestBytes = 32;
    public static readonly TimeSpan MaximumAttestationLifetime = TimeSpan.FromMinutes(2);
    public static readonly TimeSpan ClockRollbackTolerance = TimeSpan.FromMinutes(5);
}
