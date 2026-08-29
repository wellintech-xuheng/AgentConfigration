using System.Security.Cryptography;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public sealed record LicensePreflightResult(
    string LicenseId,
    string Customer,
    DateTimeOffset? ExpiresAt,
    LicenseState State);

public static class ProductionLicensePreflight
{
    public static LicensePreflightResult Validate(
        byte[] candidate,
        string machineCode,
        byte[] devicePublicKey,
        DateTimeOffset now) =>
        Validate(candidate, machineCode, devicePublicKey, now, ProductionIssuerTrustAnchors.Verify);

    internal static LicensePreflightResult Validate(
        byte[] candidate,
        string machineCode,
        byte[] devicePublicKey,
        DateTimeOffset now,
        Func<LicenseDocument, LicenseVerificationResult> verifier)
    {
        ArgumentNullException.ThrowIfNull(candidate);
        ArgumentNullException.ThrowIfNull(machineCode);
        ArgumentNullException.ThrowIfNull(devicePublicKey);
        ArgumentNullException.ThrowIfNull(verifier);

        if (candidate.Length is 0 or > 64 * 1024)
            throw new LicenseInstallException("License candidate size is invalid.");
        if (devicePublicKey.Length != 32)
            throw new LicenseInstallException("Device public key is invalid.");

        try
        {
            var document = LicenseDocument.ParseStrict(candidate);
            var verification = verifier(document);
            if (!verification.IsValid)
                throw new LicenseInstallException("License signature or domain is invalid.");
            if (!string.Equals(document.Payload.MachineCode, machineCode, StringComparison.Ordinal))
                throw new LicenseInstallException("License machine binding does not match this computer.");
            if (!CryptographicOperations.FixedTimeEquals(document.Payload.DevicePublicKey, devicePublicKey))
                throw new LicenseInstallException("License device binding does not match this installation.");

            var state = LicensePolicy.Evaluate(document.Payload, now);
            if (state != LicenseState.Valid)
                throw new LicenseInstallException("Replacement license must be within its valid period.");

            return new LicensePreflightResult(
                document.Payload.LicenseId.ToString("D"),
                document.Payload.Customer,
                document.Payload.ExpiresAt,
                state);
        }
        catch (LicenseInstallException)
        {
            throw;
        }
        catch (Exception exception)
        {
            throw new LicenseInstallException("License preflight failed.", exception);
        }
    }
}
