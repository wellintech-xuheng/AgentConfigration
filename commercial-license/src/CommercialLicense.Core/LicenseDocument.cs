using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dify.CommercialLicense.Core;

public sealed class LicenseFormatException : Exception
{
    public LicenseFormatException(string message) : base(message) { }
    public LicenseFormatException(string message, Exception innerException) : base(message, innerException) { }
}

public sealed record LicenseLimits(int Workspaces);

public sealed record LicensePayload(
    string Audience,
    string Customer,
    byte[] DevicePublicKey,
    DateTimeOffset? ExpiresAt,
    IReadOnlyList<string> Features,
    int GraceDays,
    DateTimeOffset IssuedAt,
    Guid LicenseId,
    LicenseLimits Limits,
    string MachineCode,
    string Product,
    string Purpose,
    int SchemaVersion);

public sealed class LicenseDocument
{
    private static readonly HashSet<string> EnvelopeFields =
        ["key_id", "payload", "signature"];

    private static readonly HashSet<string> PayloadFields =
    [
        "audience",
        "customer",
        "device_public_key",
        "expires_at",
        "features",
        "grace_days",
        "issued_at",
        "license_id",
        "limits",
        "machine_code",
        "product",
        "purpose",
        "schema_version",
    ];

    private LicenseDocument(string keyId, byte[] payloadBytes, byte[] signature, LicensePayload payload)
    {
        KeyId = keyId;
        PayloadBytes = payloadBytes;
        Signature = signature;
        Payload = payload;
    }

    public string KeyId { get; }
    public byte[] PayloadBytes { get; }
    public byte[] Signature { get; }
    public LicensePayload Payload { get; }

    public static LicenseDocument ParseStrict(ReadOnlySpan<byte> utf8)
    {
        var envelope = StrictJson.ParseObject(utf8);
        RequireExactFields(envelope, EnvelopeFields, "license envelope");

        var keyId = RequiredString(envelope, "key_id", 1, 80);
        if (!keyId.All(character => char.IsAsciiLetterOrDigit(character) || character is '-' or '_' or '.'))
            throw new LicenseFormatException("key_id contains unsupported characters.");

        var payloadBytes = Base64Url.Decode(RequiredString(envelope, "payload", 1, 64 * 1024));
        var signature = Base64Url.DecodeExact(RequiredString(envelope, "signature", 1, 256), 64);
        var payloadObject = StrictJson.ParseObject(payloadBytes);
        RequireExactFields(payloadObject, PayloadFields, "license payload");

        var canonicalPayload = JcsCanonicalizer.CanonicalizeToUtf8(payloadObject);
        if (!payloadBytes.AsSpan().SequenceEqual(canonicalPayload))
            throw new LicenseFormatException("Signed payload bytes are not canonical RFC 8785 JSON.");

        return new LicenseDocument(keyId, payloadBytes, signature, ParsePayload(payloadObject));
    }

    private static LicensePayload ParsePayload(JsonObject value)
    {
        var schemaVersion = RequiredInteger(value, "schema_version");
        if (schemaVersion != 1)
            throw new LicenseFormatException("schema_version must be 1.");

        var graceDays = RequiredInteger(value, "grace_days");
        if (graceDays != 7)
            throw new LicenseFormatException("grace_days must be 7.");

        var limitsObject = RequiredObject(value, "limits");
        RequireExactFields(limitsObject, new HashSet<string>(StringComparer.Ordinal) { "workspaces" }, "license limits");
        var workspaces = RequiredInteger(limitsObject, "workspaces");
        if (workspaces != 1)
            throw new LicenseFormatException("limits.workspaces must be 1.");

        var featuresArray = value["features"] as JsonArray
            ?? throw new LicenseFormatException("features must be an array.");
        if (featuresArray.Count is 0 or > 64)
            throw new LicenseFormatException("features must contain between 1 and 64 entries.");
        var features = featuresArray.Select((node, index) =>
        {
            if (node is not JsonValue item || item.GetValueKind() != JsonValueKind.String)
                throw new LicenseFormatException($"features[{index}] must be a string.");
            var feature = item.GetValue<string>();
            if (feature.Length is 0 or > 80 || !feature.All(character => char.IsAsciiLetterOrDigit(character) || character is '-' or '_'))
                throw new LicenseFormatException($"features[{index}] is invalid.");
            return feature;
        }).ToArray();
        if (!features.SequenceEqual(features.OrderBy(item => item, StringComparer.Ordinal), StringComparer.Ordinal) ||
            features.Distinct(StringComparer.Ordinal).Count() != features.Length)
        {
            throw new LicenseFormatException("features must be sorted and unique.");
        }

        var issuedAt = RequiredTimestamp(value, "issued_at");
        DateTimeOffset? expiresAt = value["expires_at"] switch
        {
            null => null,
            JsonValue jsonValue when jsonValue.GetValueKind() == JsonValueKind.String =>
                ParseTimestamp(jsonValue.GetValue<string>(), "expires_at"),
            _ => throw new LicenseFormatException("expires_at must be null or a UTC timestamp string."),
        };
        if (expiresAt is not null && expiresAt <= issuedAt)
            throw new LicenseFormatException("expires_at must be later than issued_at.");

        var licenseIdText = RequiredString(value, "license_id", 36, 36);
        if (!Guid.TryParseExact(licenseIdText, "D", out var licenseId) ||
            !string.Equals(licenseId.ToString("D"), licenseIdText, StringComparison.Ordinal))
        {
            throw new LicenseFormatException("license_id must be a lowercase canonical UUID.");
        }

        var machineCode = RequiredString(value, "machine_code", 20, 128);
        if (!machineCode.StartsWith("DIFY-WIN1-", StringComparison.Ordinal) ||
            !machineCode.All(character => char.IsAsciiLetterOrDigit(character) || character == '-'))
        {
            throw new LicenseFormatException("machine_code is invalid.");
        }

        return new LicensePayload(
            Audience: RequiredString(value, "audience", 1, 80),
            Customer: RequiredString(value, "customer", 1, 256),
            DevicePublicKey: Base64Url.DecodeExact(RequiredString(value, "device_public_key", 1, 128), 32),
            ExpiresAt: expiresAt,
            Features: features,
            GraceDays: graceDays,
            IssuedAt: issuedAt,
            LicenseId: licenseId,
            Limits: new LicenseLimits(workspaces),
            MachineCode: machineCode,
            Product: RequiredString(value, "product", 1, 80),
            Purpose: RequiredString(value, "purpose", 1, 80),
            SchemaVersion: schemaVersion);
    }

    private static void RequireExactFields(JsonObject value, HashSet<string> allowed, string description)
    {
        if (value.Count != allowed.Count || value.Any(item => !allowed.Contains(item.Key)))
            throw new LicenseFormatException($"{description} contains missing or unknown fields.");
    }

    private static JsonObject RequiredObject(JsonObject value, string name) =>
        value[name] as JsonObject ?? throw new LicenseFormatException($"{name} must be an object.");

    private static string RequiredString(JsonObject value, string name, int minimumLength, int maximumLength)
    {
        if (value[name] is not JsonValue jsonValue || jsonValue.GetValueKind() != JsonValueKind.String)
            throw new LicenseFormatException($"{name} must be a string.");
        var result = jsonValue.GetValue<string>();
        if (result.Length < minimumLength || result.Length > maximumLength)
            throw new LicenseFormatException($"{name} length is invalid.");
        return result;
    }

    private static int RequiredInteger(JsonObject value, string name)
    {
        if (value[name] is not JsonValue jsonValue || jsonValue.GetValueKind() != JsonValueKind.Number)
            throw new LicenseFormatException($"{name} must be an integer.");
        var raw = jsonValue.ToJsonString();
        if (!int.TryParse(raw, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var result))
            throw new LicenseFormatException($"{name} must be a 32-bit integer.");
        return result;
    }

    private static DateTimeOffset RequiredTimestamp(JsonObject value, string name) =>
        ParseTimestamp(RequiredString(value, name, 20, 20), name);

    public static DateTimeOffset ParseTimestamp(string value, string fieldName)
    {
        if (!DateTimeOffset.TryParseExact(
                value,
                "yyyy-MM-dd'T'HH:mm:ss'Z'",
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                out var result) ||
            result.Offset != TimeSpan.Zero)
        {
            throw new LicenseFormatException($"{fieldName} must be an exact UTC second timestamp.");
        }
        return result;
    }

    public static string FormatTimestamp(DateTimeOffset value) =>
        value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
}
