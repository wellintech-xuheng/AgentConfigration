namespace Dify.CommercialLicense.Core;

public static class ProductionIssuerTrustAnchors
{
    public const string CurrentKeyId = "dify-commercial-prod-c77a5036a21019b0";
    private const string CurrentPublicKey = "B4cvjb--p9eN50zN8Z6oLXMufV9S5FqNXcVJdck5Cwc";
    private static readonly IReadOnlyDictionary<string, byte[]> Keys =
        new Dictionary<string, byte[]>(StringComparer.Ordinal)
        {
            [CurrentKeyId] = Base64Url.DecodeExact(CurrentPublicKey, 32),
        };

    public static LicenseVerificationResult Verify(LicenseDocument document) =>
        LicenseVerifier.Verify(document, Keys);
}
