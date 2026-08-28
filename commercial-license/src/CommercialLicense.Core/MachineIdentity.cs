using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace Dify.CommercialLicense.Core;

public sealed class MachineIdentityException : Exception
{
    public MachineIdentityException(string message) : base(message) { }
}

public sealed record MachineIdentity(string MachineGuid, string BiosUuid, string BoardSerial, string MachineCode)
{
    private static readonly Regex Whitespace = new("\\s+", RegexOptions.CultureInvariant);
    private static readonly HashSet<string> InvalidBoardSerials = new(StringComparer.OrdinalIgnoreCase)
    {
        "DEFAULT STRING",
        "NONE",
        "NOT APPLICABLE",
        "NOT SPECIFIED",
        "SYSTEM SERIAL NUMBER",
        "TO BE FILLED BY O.E.M.",
        "TO BE FILLED BY OEM",
        "UNKNOWN",
    };

    public static MachineIdentity Create(string machineGuid, string biosUuid, string boardSerial)
    {
        var normalizedMachineGuid = NormalizeGuid(machineGuid, "MachineGuid");
        var normalizedBiosUuid = NormalizeGuid(biosUuid, "BIOS UUID");
        var normalizedBoardSerial = NormalizeBoardSerial(boardSerial);

        var material = string.Join(
            '\0',
            "DIFY-COMMERCIAL-MACHINE-V1",
            $"MACHINE_GUID={normalizedMachineGuid}",
            $"BIOS_UUID={normalizedBiosUuid}",
            $"BOARD_SERIAL={normalizedBoardSerial}");
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(material));
        var machineCode = $"DIFY-WIN1-{Base32.Encode(digest)}";

        return new MachineIdentity(normalizedMachineGuid, normalizedBiosUuid, normalizedBoardSerial, machineCode);
    }

    private static string NormalizeGuid(string value, string fieldName)
    {
        if (!Guid.TryParse(value?.Trim().Trim('{', '}'), out var parsed) || parsed == Guid.Empty)
            throw new MachineIdentityException($"{fieldName} is missing, malformed, or all-zero.");
        return parsed.ToString("D").ToUpperInvariant();
    }

    private static string NormalizeBoardSerial(string value)
    {
        var normalized = Whitespace.Replace(value?.Trim() ?? string.Empty, " ").ToUpperInvariant();
        if (normalized.Length is < 3 or > 128 || InvalidBoardSerials.Contains(normalized) || normalized.All(character => character is '0' or '-'))
            throw new MachineIdentityException("Baseboard serial is missing or contains a vendor placeholder.");
        return normalized;
    }
}

internal static class Base32
{
    private const string Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

    internal static string Encode(ReadOnlySpan<byte> value)
    {
        if (value.IsEmpty)
            return string.Empty;

        var output = new StringBuilder((value.Length * 8 + 4) / 5);
        var buffer = 0;
        var bitsInBuffer = 0;
        foreach (var item in value)
        {
            buffer = (buffer << 8) | item;
            bitsInBuffer += 8;
            while (bitsInBuffer >= 5)
            {
                bitsInBuffer -= 5;
                output.Append(Alphabet[(buffer >> bitsInBuffer) & 31]);
            }
        }

        if (bitsInBuffer > 0)
            output.Append(Alphabet[(buffer << (5 - bitsInBuffer)) & 31]);
        return output.ToString();
    }
}
