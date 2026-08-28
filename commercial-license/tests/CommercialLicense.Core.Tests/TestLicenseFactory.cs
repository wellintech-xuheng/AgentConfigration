using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace CommercialLicense.Core.Tests;

internal static class TestLicenseFactory
{
    // TEST-ONLY RFC 8032 vector seed. Never use this key for a production license.
    internal static readonly byte[] TestOnlyPrivateSeed = Convert.FromHexString(
        "9D61B19DEFFD5A60BA844AF492EC2CC44449C5697B326919703BAC031CAE7F60");

    internal static readonly byte[] TestOnlyPublicKey = Convert.FromHexString(
        "D75A980182B10AB7D54BFED3C964073A0EE172F3DAA62325AF021A68F707511A");

    internal const string KeyId = "test-only-rfc8032-key-1";

    internal static JsonObject CreatePayload(DateTimeOffset? expiresAt = null) => new()
    {
        ["audience"] = "dify-commercial-windows",
        ["customer"] = "TEST-ONLY Customer",
        ["device_public_key"] = Base64Url.Encode(TestOnlyPublicKey),
        ["expires_at"] = expiresAt is null ? null : FormatTimestamp(expiresAt.Value),
        ["features"] = new JsonArray("chatflow", "local_plugins", "workflow"),
        ["grace_days"] = 7,
        ["issued_at"] = "2026-08-26T00:00:00Z",
        ["license_id"] = "00000000-0000-4000-8000-000000000001",
        ["limits"] = new JsonObject { ["workspaces"] = 1 },
        ["machine_code"] = "DIFY-WIN1-TESTONLYMACHINECODE000000000000000000000",
        ["product"] = "dify-commercial",
        ["purpose"] = "offline-license",
        ["schema_version"] = 1,
    };

    internal static byte[] CreateEnvelopeUtf8(JsonObject? payload = null)
    {
        payload ??= CreatePayload();
        var payloadUtf8 = JcsCanonicalizer.CanonicalizeToUtf8(payload);
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(TestOnlyPrivateSeed, 0));
        signer.BlockUpdate(payloadUtf8, 0, payloadUtf8.Length);
        var signature = signer.GenerateSignature();

        var envelope = new JsonObject
        {
            ["key_id"] = KeyId,
            ["payload"] = Base64Url.Encode(payloadUtf8),
            ["signature"] = Base64Url.Encode(signature),
        };
        return Encoding.UTF8.GetBytes(envelope.ToJsonString(new JsonSerializerOptions { WriteIndented = false }));
    }

    internal static string FormatTimestamp(DateTimeOffset value) =>
        value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture);
}
