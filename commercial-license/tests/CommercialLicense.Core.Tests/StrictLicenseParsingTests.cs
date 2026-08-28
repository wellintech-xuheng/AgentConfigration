using System.Text;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;

namespace CommercialLicense.Core.Tests;

public sealed class StrictLicenseParsingTests
{
    [Fact]
    public void Parse_accepts_a_canonical_strict_envelope()
    {
        var document = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8());

        Assert.Equal(TestLicenseFactory.KeyId, document.KeyId);
        Assert.Equal("dify-commercial", document.Payload.Product);
        Assert.Equal(7, document.Payload.GraceDays);
        Assert.Null(document.Payload.ExpiresAt);
    }

    [Theory]
    [InlineData("{\"key_id\":\"a\",\"key_id\":\"b\",\"payload\":\"e30\",\"signature\":\"AA\"}")]
    [InlineData("{\"key_id\":\"a\",\"payload\":\"e30\",\"signature\":\"AA\",\"extra\":true}")]
    [InlineData("{\"key_id\":1,\"payload\":\"e30\",\"signature\":\"AA\"}")]
    public void Parse_rejects_duplicate_unknown_or_wrongly_typed_envelope_fields(string json)
    {
        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(Encoding.UTF8.GetBytes(json)));
    }

    [Fact]
    public void Parse_rejects_invalid_utf8()
    {
        var invalidUtf8 = new byte[] { (byte)'{', (byte)'\"', 0xC3, 0x28, (byte)'\"', (byte)'}' };

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(invalidUtf8));
    }

    [Theory]
    [InlineData("e30=")]
    [InlineData("e30\n")]
    [InlineData("e3+0")]
    [InlineData("e3/0")]
    public void Parse_rejects_padded_whitespace_or_non_url_base64(string encoded)
    {
        var json = $$"""{"key_id":"test","payload":"{{encoded}}","signature":"AA"}""";

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(Encoding.UTF8.GetBytes(json)));
    }

    [Fact]
    public void Parse_rejects_noncanonical_payload_bytes_even_when_base64url_is_valid()
    {
        var nonCanonical = Encoding.UTF8.GetBytes("{\"schema_version\":1,\"purpose\":\"offline-license\"}");
        var envelope = $$"""{"key_id":"test","payload":"{{Base64Url.Encode(nonCanonical)}}","signature":"{{Base64Url.Encode(new byte[64])}}"}""";

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(Encoding.UTF8.GetBytes(envelope)));
    }

    [Theory]
    [InlineData("extra", "true")]
    [InlineData("grace_days", "7.0")]
    [InlineData("schema_version", "1e0")]
    public void Parse_rejects_unknown_fields_and_all_float_representations(string field, string rawJsonValue)
    {
        var payload = TestLicenseFactory.CreatePayload();
        payload[field] = JsonNode.Parse(rawJsonValue);

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8(payload)));
    }

    [Fact]
    public void Parse_rejects_duplicate_payload_fields_before_materialization()
    {
        var canonical = JcsCanonicalizer.CanonicalizeToUtf8(TestLicenseFactory.CreatePayload());
        var text = Encoding.UTF8.GetString(canonical);
        var duplicate = text.Replace("\"customer\":", "\"customer\":\"first\",\"customer\":", StringComparison.Ordinal);
        var envelope = $$"""{"key_id":"test","payload":"{{Base64Url.Encode(Encoding.UTF8.GetBytes(duplicate))}}","signature":"{{Base64Url.Encode(new byte[64])}}"}""";

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(Encoding.UTF8.GetBytes(envelope)));
    }

    [Theory]
    [InlineData("features", "[\"workflow\",\"chatflow\"]")]
    [InlineData("features", "[\"chatflow\",\"chatflow\"]")]
    [InlineData("grace_days", "6")]
    [InlineData("limits", "{\"workspaces\":2}")]
    [InlineData("device_public_key", "\"AA\"")]
    public void Parse_rejects_policy_invariants_encoded_in_the_signed_payload(string field, string rawJsonValue)
    {
        var payload = TestLicenseFactory.CreatePayload();
        payload[field] = JsonNode.Parse(rawJsonValue);

        Assert.Throws<LicenseFormatException>(() => LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8(payload)));
    }
}
