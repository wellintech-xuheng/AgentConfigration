namespace Dify.CommercialLicense.Core;

public static class Base64Url
{
    public static string Encode(ReadOnlySpan<byte> value) =>
        Convert.ToBase64String(value).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    public static byte[] Decode(string value)
    {
        ArgumentNullException.ThrowIfNull(value);

        if (value.Any(character =>
                !((character >= 'A' && character <= 'Z') ||
                  (character >= 'a' && character <= 'z') ||
                  (character >= '0' && character <= '9') ||
                  character is '-' or '_')) ||
            value.Length % 4 == 1)
        {
            throw new LicenseFormatException("Value is not canonical unpadded Base64URL.");
        }

        var padded = value.Replace('-', '+').Replace('_', '/');
        padded += (value.Length % 4) switch
        {
            0 => string.Empty,
            2 => "==",
            3 => "=",
            _ => throw new LicenseFormatException("Invalid Base64URL length."),
        };

        try
        {
            var decoded = Convert.FromBase64String(padded);
            if (!string.Equals(Encode(decoded), value, StringComparison.Ordinal))
                throw new LicenseFormatException("Value is not canonical Base64URL.");
            return decoded;
        }
        catch (FormatException exception)
        {
            throw new LicenseFormatException("Invalid Base64URL value.", exception);
        }
    }

    public static byte[] DecodeExact(string value, int expectedLength)
    {
        var decoded = Decode(value);
        if (decoded.Length != expectedLength)
            throw new LicenseFormatException($"Decoded value must contain exactly {expectedLength} bytes.");
        return decoded;
    }
}
