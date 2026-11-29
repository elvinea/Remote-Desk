using System.Buffers.Binary;
using System.Text;
using System.Text.Json.Nodes;

namespace RemoteDesk.Host.Core;

/// <summary>
/// Control messages: 4-byte big-endian length, then UTF-8 JSON with a "type" field.
/// See docs/protocol.md.
/// </summary>
internal static class Protocol
{
    public const int Version = 1;
    public const int DefaultPort = 47800;
    public const string BonjourType = "_remotedesk._tcp";
    private const int MaxMessageBytes = 64 * 1024;

    public static async Task WriteAsync(Stream stream, JsonObject message, CancellationToken ct)
    {
        var body = Encoding.UTF8.GetBytes(message.ToJsonString());
        var header = new byte[4];
        BinaryPrimitives.WriteInt32BigEndian(header, body.Length);
        await stream.WriteAsync(header, ct);
        await stream.WriteAsync(body, ct);
        await stream.FlushAsync(ct);
    }

    /// <summary>Reads one message, or null when the other side closed the connection.</summary>
    public static async Task<JsonObject?> ReadAsync(Stream stream, CancellationToken ct)
    {
        var header = new byte[4];
        if (!await ReadExactAsync(stream, header, ct)) return null;

        var length = BinaryPrimitives.ReadInt32BigEndian(header);
        if (length <= 0 || length > MaxMessageBytes)
            throw new InvalidDataException($"Bad message length {length}");

        var body = new byte[length];
        if (!await ReadExactAsync(stream, body, ct)) return null;

        return JsonNode.Parse(body) as JsonObject ?? throw new InvalidDataException("Message is not a JSON object");
    }

    public static JsonObject Error(string reason) => new() { ["type"] = "error", ["reason"] = reason };

    private static async Task<bool> ReadExactAsync(Stream stream, byte[] buffer, CancellationToken ct)
    {
        var read = 0;
        while (read < buffer.Length)
        {
            var n = await stream.ReadAsync(buffer.AsMemory(read), ct);
            if (n == 0) return false;
            read += n;
        }
        return true;
    }
}
