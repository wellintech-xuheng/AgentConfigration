using System.Text.Json.Nodes;
using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;

namespace Dify.CommercialLicense.Core;

public sealed class TrustedTimeStateException : Exception
{
    public TrustedTimeStateException(string message) : base(message) { }
    public TrustedTimeStateException(string message, Exception innerException) : base(message, innerException) { }
}

public sealed record TrustedTimeState(DateTimeOffset LastSeenUtc, long Sequence);

public enum TrustedTimeResult
{
    Valid,
    ClockRollback,
}

public static class TrustedTimePolicy
{
    public static TrustedTimeResult Evaluate(
        DateTimeOffset now,
        TrustedTimeState state,
        TimeSpan rollbackTolerance)
    {
        ArgumentNullException.ThrowIfNull(state);
        ValidateTolerance(rollbackTolerance);
        return now.ToUniversalTime() < state.LastSeenUtc - rollbackTolerance
            ? TrustedTimeResult.ClockRollback
            : TrustedTimeResult.Valid;
    }

    public static TrustedTimeState Advance(
        DateTimeOffset now,
        TrustedTimeState state,
        TimeSpan rollbackTolerance)
    {
        if (Evaluate(now, state, rollbackTolerance) == TrustedTimeResult.ClockRollback)
            throw new TrustedTimeStateException("Clock rollback exceeds the configured tolerance.");

        var utcNow = now.ToUniversalTime();
        return utcNow > state.LastSeenUtc
            ? new TrustedTimeState(utcNow, checked(state.Sequence + 1))
            : state;
    }

    private static void ValidateTolerance(TimeSpan value)
    {
        if (value < TimeSpan.Zero || value > TimeSpan.FromMinutes(5))
            throw new ArgumentOutOfRangeException(nameof(value), "Rollback tolerance must be between zero and five minutes.");
    }
}

public static class TrustedTimeStateCodec
{
    private static readonly HashSet<string> EnvelopeFields = ["payload", "signature"];
    private static readonly HashSet<string> StateFields = ["last_seen_utc", "purpose", "sequence", "version"];

    public static byte[] Encode(DateTimeOffset lastSeenUtc, long sequence, ReadOnlySpan<byte> privateSeed)
    {
        if (privateSeed.Length != Ed25519PrivateKeyParameters.KeySize)
            throw new ArgumentException("Ed25519 private seed must be exactly 32 bytes.", nameof(privateSeed));
        if (sequence < 0)
            throw new ArgumentOutOfRangeException(nameof(sequence));

        var state = new JsonObject
        {
            ["last_seen_utc"] = LicenseDocument.FormatTimestamp(lastSeenUtc),
            ["purpose"] = "trusted-time-state",
            ["sequence"] = sequence,
            ["version"] = 1,
        };
        var payload = JcsCanonicalizer.CanonicalizeToUtf8(state);
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(privateSeed.ToArray(), 0));
        signer.BlockUpdate(payload, 0, payload.Length);
        var signature = signer.GenerateSignature();

        var envelope = new JsonObject
        {
            ["payload"] = Base64Url.Encode(payload),
            ["signature"] = Base64Url.Encode(signature),
        };
        return JcsCanonicalizer.CanonicalizeToUtf8(envelope);
    }

    public static TrustedTimeState DecodeAndVerify(ReadOnlySpan<byte> encoded, ReadOnlySpan<byte> publicKey)
    {
        try
        {
            if (encoded.IsEmpty)
                throw new TrustedTimeStateException("Trusted-time state is missing.");
            if (publicKey.Length != Ed25519PublicKeyParameters.KeySize)
                throw new TrustedTimeStateException("Trusted-time public key is invalid.");

            var envelope = StrictJson.ParseObject(encoded);
            RequireFields(envelope, EnvelopeFields, "trusted-time envelope");
            var payloadEncoded = RequiredString(envelope, "payload");
            var signatureEncoded = RequiredString(envelope, "signature");
            var payload = Base64Url.Decode(payloadEncoded);
            var signature = Base64Url.DecodeExact(signatureEncoded, 64);
            if (!Ed25519SignatureVerifier.Verify(publicKey, payload, signature))
                throw new TrustedTimeStateException("Trusted-time state signature is invalid.");

            var state = StrictJson.ParseObject(payload);
            RequireFields(state, StateFields, "trusted-time payload");
            if (!payload.AsSpan().SequenceEqual(JcsCanonicalizer.CanonicalizeToUtf8(state)))
                throw new TrustedTimeStateException("Trusted-time payload is non-canonical.");
            if (!string.Equals(RequiredString(state, "purpose"), "trusted-time-state", StringComparison.Ordinal))
                throw new TrustedTimeStateException("Trusted-time purpose is invalid.");
            if (RequiredInteger(state, "version") != 1)
                throw new TrustedTimeStateException("Trusted-time version is invalid.");
            var sequence = RequiredInteger(state, "sequence");
            if (sequence < 0)
                throw new TrustedTimeStateException("Trusted-time sequence is invalid.");
            var lastSeen = LicenseDocument.ParseTimestamp(RequiredString(state, "last_seen_utc"), "last_seen_utc");
            return new TrustedTimeState(lastSeen, sequence);
        }
        catch (TrustedTimeStateException)
        {
            throw;
        }
        catch (Exception exception) when (exception is LicenseFormatException or OverflowException)
        {
            throw new TrustedTimeStateException("Trusted-time state is malformed.", exception);
        }
    }

    private static void RequireFields(JsonObject value, HashSet<string> expected, string description)
    {
        if (value.Count != expected.Count || value.Any(item => !expected.Contains(item.Key)))
            throw new TrustedTimeStateException($"{description} contains missing or unknown fields.");
    }

    private static string RequiredString(JsonObject value, string name)
    {
        if (value[name] is not JsonValue item || item.GetValueKind() != System.Text.Json.JsonValueKind.String)
            throw new TrustedTimeStateException($"{name} must be a string.");
        return item.GetValue<string>();
    }

    private static long RequiredInteger(JsonObject value, string name)
    {
        if (value[name] is not JsonValue item || item.GetValueKind() != System.Text.Json.JsonValueKind.Number ||
            !long.TryParse(item.ToJsonString(), System.Globalization.NumberStyles.AllowLeadingSign, System.Globalization.CultureInfo.InvariantCulture, out var result))
        {
            throw new TrustedTimeStateException($"{name} must be an integer.");
        }
        return result;
    }
}
