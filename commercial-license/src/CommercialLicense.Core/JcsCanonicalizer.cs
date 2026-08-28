using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Dify.CommercialLicense.Core;

public static class JcsCanonicalizer
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    public static byte[] CanonicalizeToUtf8(JsonNode value)
    {
        ArgumentNullException.ThrowIfNull(value);
        var builder = new StringBuilder();
        WriteNode(builder, value);
        return StrictUtf8.GetBytes(builder.ToString());
    }

    private static void WriteNode(StringBuilder builder, JsonNode? node)
    {
        if (node is null)
        {
            builder.Append("null");
            return;
        }

        switch (node)
        {
            case JsonObject jsonObject:
                WriteObject(builder, jsonObject);
                return;
            case JsonArray jsonArray:
                WriteArray(builder, jsonArray);
                return;
            case JsonValue jsonValue:
                WriteValue(builder, jsonValue);
                return;
            default:
                throw new LicenseFormatException($"Unsupported JSON node type: {node.GetType().Name}.");
        }
    }

    private static void WriteObject(StringBuilder builder, JsonObject value)
    {
        builder.Append('{');
        var first = true;
        foreach (var property in value.OrderBy(item => item.Key, StringComparer.Ordinal))
        {
            if (!first)
                builder.Append(',');
            first = false;
            WriteString(builder, property.Key);
            builder.Append(':');
            WriteNode(builder, property.Value);
        }
        builder.Append('}');
    }

    private static void WriteArray(StringBuilder builder, JsonArray value)
    {
        builder.Append('[');
        for (var index = 0; index < value.Count; index++)
        {
            if (index > 0)
                builder.Append(',');
            WriteNode(builder, value[index]);
        }
        builder.Append(']');
    }

    private static void WriteValue(StringBuilder builder, JsonValue value)
    {
        switch (value.GetValueKind())
        {
            case JsonValueKind.String:
                WriteString(builder, value.GetValue<string>());
                return;
            case JsonValueKind.True:
                builder.Append("true");
                return;
            case JsonValueKind.False:
                builder.Append("false");
                return;
            case JsonValueKind.Number:
            {
                var raw = value.ToJsonString();
                if (!long.TryParse(raw, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var integer))
                    throw new LicenseFormatException("Only signed 64-bit integer JSON numbers are allowed.");
                builder.Append(integer.ToString(CultureInfo.InvariantCulture));
                return;
            }
            case JsonValueKind.Null:
                builder.Append("null");
                return;
            default:
                throw new LicenseFormatException($"Unsupported JSON value kind: {value.GetValueKind()}.");
        }
    }

    private static void WriteString(StringBuilder builder, string value)
    {
        builder.Append('"');
        for (var index = 0; index < value.Length; index++)
        {
            var character = value[index];
            switch (character)
            {
                case '"': builder.Append("\\\""); break;
                case '\\': builder.Append("\\\\"); break;
                case '\b': builder.Append("\\b"); break;
                case '\t': builder.Append("\\t"); break;
                case '\n': builder.Append("\\n"); break;
                case '\f': builder.Append("\\f"); break;
                case '\r': builder.Append("\\r"); break;
                default:
                    if (character < 0x20)
                    {
                        builder.Append("\\u");
                        builder.Append(((int)character).ToString("x4", CultureInfo.InvariantCulture));
                    }
                    else if (char.IsHighSurrogate(character))
                    {
                        if (index + 1 >= value.Length || !char.IsLowSurrogate(value[index + 1]))
                            throw new LicenseFormatException("JSON string contains an unpaired high surrogate.");
                        builder.Append(character);
                        builder.Append(value[++index]);
                    }
                    else if (char.IsLowSurrogate(character))
                    {
                        throw new LicenseFormatException("JSON string contains an unpaired low surrogate.");
                    }
                    else
                    {
                        builder.Append(character);
                    }
                    break;
            }
        }
        builder.Append('"');
    }
}
