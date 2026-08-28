using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text;

namespace Dify.CommercialLicense.Core;

internal static class StrictJson
{
    private const int MaximumDocumentBytes = 64 * 1024;

    internal static JsonObject ParseObject(ReadOnlySpan<byte> utf8)
    {
        if (utf8.Length is 0 or > MaximumDocumentBytes)
            throw new LicenseFormatException("JSON document size is invalid.");

        try
        {
            var reader = new Utf8JsonReader(
                utf8,
                new JsonReaderOptions { AllowTrailingCommas = false, CommentHandling = JsonCommentHandling.Disallow });

            if (!reader.Read())
                throw new LicenseFormatException("JSON document is empty.");

            var node = ReadValue(ref reader);
            if (node is not JsonObject result)
                throw new LicenseFormatException("JSON root must be an object.");
            if (reader.Read())
                throw new LicenseFormatException("JSON document contains trailing content.");
            return result;
        }
        catch (LicenseFormatException)
        {
            throw;
        }
        catch (JsonException exception)
        {
            throw new LicenseFormatException("Invalid strict UTF-8 JSON document.", exception);
        }
        catch (DecoderFallbackException exception)
        {
            throw new LicenseFormatException("Invalid UTF-8 input.", exception);
        }
    }

    private static JsonNode? ReadValue(ref Utf8JsonReader reader) => reader.TokenType switch
    {
        JsonTokenType.StartObject => ReadObject(ref reader),
        JsonTokenType.StartArray => ReadArray(ref reader),
        JsonTokenType.String => JsonValue.Create(reader.GetString()),
        JsonTokenType.Number => ReadInteger(ref reader),
        JsonTokenType.True => JsonValue.Create(true),
        JsonTokenType.False => JsonValue.Create(false),
        JsonTokenType.Null => null,
        _ => throw new LicenseFormatException($"Unsupported JSON token: {reader.TokenType}."),
    };

    private static JsonObject ReadObject(ref Utf8JsonReader reader)
    {
        var result = new JsonObject();
        var names = new HashSet<string>(StringComparer.Ordinal);

        while (reader.Read())
        {
            if (reader.TokenType == JsonTokenType.EndObject)
                return result;
            if (reader.TokenType != JsonTokenType.PropertyName)
                throw new LicenseFormatException("Expected a JSON property name.");

            var name = reader.GetString() ?? throw new LicenseFormatException("JSON property name is null.");
            if (!names.Add(name))
                throw new LicenseFormatException($"Duplicate JSON property: {name}.");
            if (!reader.Read())
                throw new LicenseFormatException("JSON property has no value.");
            result.Add(name, ReadValue(ref reader));
        }

        throw new LicenseFormatException("Unterminated JSON object.");
    }

    private static JsonArray ReadArray(ref Utf8JsonReader reader)
    {
        var result = new JsonArray();
        while (reader.Read())
        {
            if (reader.TokenType == JsonTokenType.EndArray)
                return result;
            result.Add(ReadValue(ref reader));
        }

        throw new LicenseFormatException("Unterminated JSON array.");
    }

    private static JsonValue ReadInteger(ref Utf8JsonReader reader)
    {
        if (!reader.TryGetInt64(out var value))
            throw new LicenseFormatException("Only signed 64-bit integer JSON numbers are allowed.");
        return JsonValue.Create(value);
    }
}
