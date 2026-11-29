using System.Buffers.Binary;
using System.Text;
using System.Text.Json.Nodes;

namespace RemoteDesk.Host.Core;

/// <summary>
/// Frames: 4-byte big-endian length (of everything after it), 1-byte kind, payload.
/// Kind 0 = UTF-8 JSON control message with a "type" field. Kind 1 = video access unit. Kind 2 = audio.
/// See docs/protocol.md.
/// </summary>
internal static class Protocol
{
    public const int Version = 2;
    public const int DefaultPort = 47800;
    public const string BonjourType = "_remotedesk._tcp";

    public const byte KindJson = 0;
    public const byte KindVideo = 1;
    public const byte KindAudio = 2;
    public const byte KindInput = 3;

    /// <summary>Largest frame accepted from the phone (it only sends small messages).</summary>
    private const int MaxIncomingBytes = 64 * 1024;

    public static Task WriteAsync(Stream stream, JsonObject message, CancellationToken ct) =>
        WriteFrameAsync(stream, KindJson, ReadOnlyMemory<byte>.Empty, Encoding.UTF8.GetBytes(message.ToJsonString()), ct);

    /// <summary>Writes one frame: [len][kind][prefix][payload].</summary>
    public static async Task WriteFrameAsync(Stream stream, byte kind, ReadOnlyMemory<byte> prefix, ReadOnlyMemory<byte> payload, CancellationToken ct)
    {
        var header = new byte[5];
        BinaryPrimitives.WriteInt32BigEndian(header, 1 + prefix.Length + payload.Length);
        header[4] = kind;
        await stream.WriteAsync(header, ct);
        if (!prefix.IsEmpty) await stream.WriteAsync(prefix, ct);
        await stream.WriteAsync(payload, ct);
        await stream.FlushAsync(ct);
    }

    /// <summary>Reads the next frame, or null when the other side closed the connection.</summary>
    public static async Task<(byte Kind, byte[] Body)?> ReadFrameAsync(Stream stream, CancellationToken ct)
    {
        var header = new byte[5];
        if (!await ReadExactAsync(stream, header, ct)) return null;

        var length = BinaryPrimitives.ReadInt32BigEndian(header);
        if (length < 1 || length > MaxIncomingBytes)
            throw new InvalidDataException($"Bad frame length {length}");

        var body = new byte[length - 1];
        if (!await ReadExactAsync(stream, body, ct)) return null;
        return (header[4], body);
    }

    /// <summary>Reads the next JSON message, skipping other kinds. Null when closed.</summary>
    public static async Task<JsonObject?> ReadAsync(Stream stream, CancellationToken ct)
    {
        while (true)
        {
            var frame = await ReadFrameAsync(stream, ct);
            if (frame is null) return null;
            if (frame.Value.Kind == KindJson) return ParseJson(frame.Value.Body);
        }
    }

    public static JsonObject ParseJson(byte[] body) =>
        JsonNode.Parse(body) as JsonObject ?? throw new InvalidDataException("Message is not a JSON object");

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
