using Microsoft.Net.Http.Headers;

namespace Dify.CommercialLicense.Gateway;

public interface ILicenseStore
{
    Task ReplaceAtomicallyAsync(ReadOnlyMemory<byte> license, CancellationToken cancellationToken);
}

public interface ILicenseCandidateValidator
{
    Task<bool> IsValidAsync(ReadOnlyMemory<byte> candidate, CancellationToken cancellationToken);
}

public enum LicenseUploadFailure
{
    None,
    UnsupportedContentType,
    TooLarge,
    InvalidLicense,
}

public sealed record LicenseUploadResult(bool IsInstalled, LicenseUploadFailure Failure);

public sealed class LicenseUploadService
{
    private readonly ILicenseStore _store;
    private readonly ILicenseCandidateValidator _validator;
    private readonly int _maximumUploadBytes;

    public LicenseUploadService(
        ILicenseStore store,
        ILicenseCandidateValidator validator,
        int maximumUploadBytes)
    {
        _store = store ?? throw new ArgumentNullException(nameof(store));
        _validator = validator ?? throw new ArgumentNullException(nameof(validator));
        if (maximumUploadBytes <= 0)
            throw new ArgumentOutOfRangeException(nameof(maximumUploadBytes));
        _maximumUploadBytes = maximumUploadBytes;
    }

    public async Task<LicenseUploadResult> InstallAsync(
        Stream content,
        string contentType,
        long declaredLength,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(content);
        if (!IsJson(contentType))
            return new(false, LicenseUploadFailure.UnsupportedContentType);
        if (declaredLength < 0)
            return new(false, LicenseUploadFailure.InvalidLicense);
        if (declaredLength > _maximumUploadBytes)
            return new(false, LicenseUploadFailure.TooLarge);

        await using var buffer = new MemoryStream(Math.Min(
            declaredLength > 0 ? checked((int)Math.Min(declaredLength, _maximumUploadBytes + 1L)) : 0,
            _maximumUploadBytes + 1));
        var block = new byte[8192];
        while (true)
        {
            var remaining = _maximumUploadBytes + 1 - checked((int)buffer.Length);
            if (remaining <= 0)
                return new(false, LicenseUploadFailure.TooLarge);
            var read = await content.ReadAsync(
                block.AsMemory(0, Math.Min(block.Length, remaining)), cancellationToken).ConfigureAwait(false);
            if (read == 0)
                break;
            await buffer.WriteAsync(block.AsMemory(0, read), cancellationToken).ConfigureAwait(false);
        }

        if (buffer.Length > _maximumUploadBytes)
            return new(false, LicenseUploadFailure.TooLarge);
        if (buffer.Length == 0 || buffer.Length != declaredLength)
            return new(false, LicenseUploadFailure.InvalidLicense);
        var candidate = buffer.ToArray();
        if (!await _validator.IsValidAsync(candidate, cancellationToken).ConfigureAwait(false))
            return new(false, LicenseUploadFailure.InvalidLicense);

        await _store.ReplaceAtomicallyAsync(candidate, cancellationToken).ConfigureAwait(false);
        return new(true, LicenseUploadFailure.None);
    }

    private static bool IsJson(string contentType)
    {
        if (!MediaTypeHeaderValue.TryParse(contentType, out var parsed))
            return false;
        return string.Equals(parsed.MediaType.Value, "application/json", StringComparison.OrdinalIgnoreCase);
    }
}
