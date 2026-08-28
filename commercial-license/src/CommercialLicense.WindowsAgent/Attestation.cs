using System.Text;
using System.Text.Json.Nodes;
using Dify.CommercialLicense.Core;

namespace Dify.CommercialLicense.WindowsAgent;

public sealed class AttestationException : Exception
{
    public AttestationException(string message) : base(message) { }
}

public interface IDeviceAttestationSigner
{
    byte[] PublicKey { get; }
    byte[] Sign(byte[] value);
}

public sealed record AttestationRequest(
    string Audience,
    string GatewayIdentity,
    byte[] Nonce,
    byte[] LicenseDigest);

public sealed record AttestationEnvelope(
    byte[] PayloadBytes,
    byte[] SigningInput,
    byte[] Signature);

public sealed class NonceReplayCache
{
    private readonly TimeSpan _timeToLive;
    private readonly Dictionary<string, DateTimeOffset> _entries = new(StringComparer.Ordinal);
    private readonly object _gate = new();

    public NonceReplayCache(TimeSpan timeToLive)
    {
        if (timeToLive <= TimeSpan.Zero || timeToLive > TimeSpan.FromMinutes(10))
            throw new ArgumentOutOfRangeException(nameof(timeToLive));
        _timeToLive = timeToLive;
    }

    public bool TryConsume(byte[] nonce, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(nonce);
        var key = Base64Url.Encode(nonce);
        var utcNow = now.ToUniversalTime();
        lock (_gate)
        {
            foreach (var expired in _entries.Where(item => item.Value <= utcNow).Select(item => item.Key).ToArray())
                _entries.Remove(expired);
            if (_entries.ContainsKey(key))
                return false;
            _entries.Add(key, utcNow + _timeToLive);
            return true;
        }
    }
}

public sealed class AttestationService
{
    public const string SignatureDomain = CommercialLicenseProtocol.AttestationSignatureDomain;

    private readonly MachineIdentity _machine;
    private readonly IDeviceAttestationSigner _signer;
    private readonly NonceReplayCache _replayCache;
    private readonly TimeSpan _lifetime;

    public AttestationService(
        MachineIdentity machine,
        IDeviceAttestationSigner signer,
        NonceReplayCache replayCache,
        TimeSpan lifetime)
    {
        _machine = machine ?? throw new ArgumentNullException(nameof(machine));
        _signer = signer ?? throw new ArgumentNullException(nameof(signer));
        _replayCache = replayCache ?? throw new ArgumentNullException(nameof(replayCache));
        if (lifetime <= TimeSpan.Zero || lifetime > TimeSpan.FromMinutes(2))
            throw new ArgumentOutOfRangeException(nameof(lifetime));
        _lifetime = lifetime;
    }

    public AttestationEnvelope Create(AttestationRequest request, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(request);
        if (string.IsNullOrWhiteSpace(request.Audience) || request.Audience.Length > 80)
            throw new AttestationException("Attestation audience is invalid.");
        if (string.IsNullOrWhiteSpace(request.GatewayIdentity) || request.GatewayIdentity.Length > 128)
            throw new AttestationException("Gateway identity is invalid.");
        if (request.Nonce is null || request.Nonce.Length < 32 || request.Nonce.Length > 64)
            throw new AttestationException("Attestation nonce must contain between 32 and 64 bytes.");
        if (request.LicenseDigest is null || request.LicenseDigest.Length != 32)
            throw new AttestationException("License digest must contain exactly 32 bytes.");
        var devicePublicKey = _signer.PublicKey;
        if (devicePublicKey.Length != 32)
            throw new AttestationException("Device public key must contain exactly 32 bytes.");
        if (!_replayCache.TryConsume(request.Nonce, now))
            throw new AttestationException("Attestation nonce has already been used.");

        var issuedAt = now.ToUniversalTime();
        var payload = new JsonObject
        {
            ["audience"] = request.Audience,
            ["device_public_key"] = Base64Url.Encode(devicePublicKey),
            ["expires_at"] = LicenseDocument.FormatTimestamp(issuedAt + _lifetime),
            ["gateway_identity"] = request.GatewayIdentity,
            ["issued_at"] = LicenseDocument.FormatTimestamp(issuedAt),
            ["license_digest"] = Base64Url.Encode(request.LicenseDigest),
            ["machine_code"] = _machine.MachineCode,
            ["nonce"] = Base64Url.Encode(request.Nonce),
            ["purpose"] = CommercialLicenseProtocol.AttestationPurpose,
            ["version"] = CommercialLicenseProtocol.Version,
        };
        var payloadBytes = JcsCanonicalizer.CanonicalizeToUtf8(payload);
        var prefix = Encoding.UTF8.GetBytes(SignatureDomain + "\0");
        var signingInput = new byte[prefix.Length + payloadBytes.Length];
        prefix.CopyTo(signingInput, 0);
        payloadBytes.CopyTo(signingInput, prefix.Length);
        var signature = _signer.Sign(signingInput);
        if (signature.Length != 64)
            throw new AttestationException("Device signer returned an invalid signature length.");
        return new AttestationEnvelope(payloadBytes, signingInput, signature);
    }
}
