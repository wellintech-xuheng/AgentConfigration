namespace Dify.CommercialLicense.Core;

public enum LicenseVerificationFailure
{
    None,
    UnknownKey,
    InvalidSignature,
    WrongDomain,
}

public sealed record LicenseVerificationResult(bool IsValid, LicenseVerificationFailure Failure);

public static class LicenseVerifier
{
    public const string RequiredProduct = "dify-commercial";
    public const string RequiredPurpose = "offline-license";
    public const string RequiredAudience = "dify-commercial-windows";

    public static LicenseVerificationResult Verify(
        LicenseDocument document,
        IReadOnlyDictionary<string, byte[]> trustedIssuerKeys)
    {
        ArgumentNullException.ThrowIfNull(document);
        ArgumentNullException.ThrowIfNull(trustedIssuerKeys);

        if (!trustedIssuerKeys.TryGetValue(document.KeyId, out var publicKey) || publicKey.Length != 32)
            return new LicenseVerificationResult(false, LicenseVerificationFailure.UnknownKey);

        if (!Ed25519SignatureVerifier.Verify(publicKey, document.PayloadBytes, document.Signature))
            return new LicenseVerificationResult(false, LicenseVerificationFailure.InvalidSignature);

        if (!string.Equals(document.Payload.Product, RequiredProduct, StringComparison.Ordinal) ||
            !string.Equals(document.Payload.Purpose, RequiredPurpose, StringComparison.Ordinal) ||
            !string.Equals(document.Payload.Audience, RequiredAudience, StringComparison.Ordinal))
        {
            return new LicenseVerificationResult(false, LicenseVerificationFailure.WrongDomain);
        }

        return new LicenseVerificationResult(true, LicenseVerificationFailure.None);
    }
}
