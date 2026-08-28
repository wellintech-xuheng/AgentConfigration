using System.Text;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;

namespace CommercialLicense.Core.Tests;

public sealed class CanonicalizationAndSignatureTests
{
    [Fact]
    public void Canonicalizer_orders_properties_by_utf16_code_units_and_uses_minimal_escaping()
    {
        var value = JsonNode.Parse("{\"😀\":\"Grinning Face\",\"€\":\"Euro Sign\",\"z\":1,\"a\":\"line\\n\"}")!;

        var actual = Encoding.UTF8.GetString(JcsCanonicalizer.CanonicalizeToUtf8(value));

        Assert.Equal("{\"a\":\"line\\n\",\"z\":1,\"€\":\"Euro Sign\",\"😀\":\"Grinning Face\"}", actual);
    }

    [Fact]
    public void Ed25519_verifier_matches_rfc8032_test_vector_1()
    {
        var signature = Convert.FromHexString(
            "E5564300C360AC729086E2CC806E828A84877F1EB8E5D974D873E06522490155" +
            "5FB8821590A33BACC61E39701CF9B46BD25BF5F0595BBE24655141438E7A100B");

        Assert.True(Ed25519SignatureVerifier.Verify(TestLicenseFactory.TestOnlyPublicKey, [], signature));
        Assert.False(Ed25519SignatureVerifier.Verify(TestLicenseFactory.TestOnlyPublicKey, [0x00], signature));
    }

    [Fact]
    public void License_verifier_accepts_a_valid_test_only_signature()
    {
        var document = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8());
        var trustedKeys = new Dictionary<string, byte[]> { [TestLicenseFactory.KeyId] = TestLicenseFactory.TestOnlyPublicKey };

        var result = LicenseVerifier.Verify(document, trustedKeys);

        Assert.True(result.IsValid);
        Assert.Equal(LicenseVerificationFailure.None, result.Failure);
    }

    [Fact]
    public void License_verifier_rejects_unknown_key_and_wrong_purpose_or_audience()
    {
        var document = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8());
        Assert.Equal(LicenseVerificationFailure.UnknownKey, LicenseVerifier.Verify(document, new Dictionary<string, byte[]>()).Failure);

        foreach (var field in new[] { "purpose", "audience" })
        {
            var payload = TestLicenseFactory.CreatePayload();
            payload[field] = "wrong-domain";
            var domainDocument = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8(payload));
            var result = LicenseVerifier.Verify(domainDocument, new Dictionary<string, byte[]> { [TestLicenseFactory.KeyId] = TestLicenseFactory.TestOnlyPublicKey });
            Assert.False(result.IsValid);
            Assert.Equal(LicenseVerificationFailure.WrongDomain, result.Failure);
        }
    }

    public static IEnumerable<object[]> SignedFieldMutations()
    {
        yield return ["audience", JsonValue.Create("other-audience")!];
        yield return ["customer", JsonValue.Create("Modified Customer")!];
        yield return ["device_public_key", JsonValue.Create(Base64Url.Encode(new byte[32]))!];
        yield return ["expires_at", JsonValue.Create("2030-01-01T00:00:00Z")!];
        yield return ["features", new JsonArray("chatflow", "workflow")];
        yield return ["issued_at", JsonValue.Create("2026-08-27T00:00:00Z")!];
        yield return ["license_id", JsonValue.Create("00000000-0000-4000-8000-000000000002")!];
        yield return ["machine_code", JsonValue.Create("DIFY-WIN1-OTHER00000000000000000000000000000000")!];
        yield return ["product", JsonValue.Create("other-product")!];
        yield return ["purpose", JsonValue.Create("other-purpose")!];
    }

    [Theory]
    [MemberData(nameof(SignedFieldMutations))]
    public void Keeping_the_signature_while_modifying_any_signed_field_is_rejected(string field, JsonNode replacement)
    {
        var original = LicenseDocument.ParseStrict(TestLicenseFactory.CreateEnvelopeUtf8());
        var payload = TestLicenseFactory.CreatePayload();
        payload[field] = replacement.DeepClone();
        var mutatedCanonical = JcsCanonicalizer.CanonicalizeToUtf8(payload);
        var envelope = new JsonObject
        {
            ["key_id"] = original.KeyId,
            ["payload"] = Base64Url.Encode(mutatedCanonical),
            ["signature"] = Base64Url.Encode(original.Signature),
        };
        var mutated = LicenseDocument.ParseStrict(Encoding.UTF8.GetBytes(envelope.ToJsonString()));

        var result = LicenseVerifier.Verify(mutated, new Dictionary<string, byte[]> { [TestLicenseFactory.KeyId] = TestLicenseFactory.TestOnlyPublicKey });

        Assert.False(result.IsValid);
        Assert.Equal(LicenseVerificationFailure.InvalidSignature, result.Failure);
    }
}
