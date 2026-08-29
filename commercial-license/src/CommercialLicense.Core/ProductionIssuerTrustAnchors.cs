namespace Dify.CommercialLicense.Core;

public static class ProductionIssuerTrustAnchors
{
    public const string CurrentKeyId = "dify-commercial-prod-e7494c09ac2ed759";
    private const string CurrentPublicKey = "vxUeIIAw31KpDWWyr-PNJlMUJO4e20AweaoPPrHwtQ0";
    private static readonly IReadOnlyDictionary<string, byte[]> Keys =
        new Dictionary<string, byte[]>(StringComparer.Ordinal)
        {
            [CurrentKeyId] = Base64Url.DecodeExact(CurrentPublicKey, 32),
        };

    public static LicenseVerificationResult Verify(LicenseDocument document) =>
        LicenseVerifier.Verify(document, Keys);
}
