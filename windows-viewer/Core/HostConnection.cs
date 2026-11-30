using System.Buffers.Binary;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json.Nodes;

namespace RemoteDesk.Viewer.Core;

/// <summary>
/// TLS connection to a host (Windows PC or Android box), same protocol as the iPhone app:
/// frames are [u32 length][u8 kind][payload]; kind 0 JSON, 1 video, 2 audio, 3 input.
/// The host's certificate must match the pinned fingerprint (or, when pairing, the ID it advertises).
/// </summary>
internal sealed class HostConnection : IDisposable
{
    public const byte KindJson = 0, KindVideo = 1, KindAudio = 2, KindInput = 3;
    private const int MaxFrame = 16 * 1024 * 1024;

    private TcpClient? _tcp;
    private SslStream? _ssl;
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly CancellationTokenSource _cts = new();

    /// <summary>SHA-256 of the host certificate, lowercase hex (known after connecting).</summary>
    public string? Fingerprint { get; private set; }
    public string? RemoteAddress { get; private set; }

    public event Action<JsonObject>? Json;
    public event Action<byte[], bool>? Video;
    public event Action<byte[]>? Audio;
    public event Action<string>? Closed;

    /// <param name="expectFingerprint">Full fingerprint for a paired host.</param>
    /// <param name="expectIdPrefix">For pairing: the host ID (fingerprint prefix) it advertises.</param>
    public async Task ConnectAsync(string host, int port, string? expectFingerprint, string? expectIdPrefix, CancellationToken ct)
    {
        _tcp = new TcpClient { NoDelay = true };
        using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct))
        {
            timeout.CancelAfter(TimeSpan.FromSeconds(8));
            await _tcp.ConnectAsync(host, port, timeout.Token);
        }
        RemoteAddress = $"{host}:{port}";

        _ssl = new SslStream(_tcp.GetStream(), false, (_, cert, _, _) =>
        {
            if (cert is null) return false;
            var fp = Convert.ToHexString(SHA256.HashData(cert.GetRawCertData())).ToLowerInvariant();
            Fingerprint = fp;
            if (expectFingerprint is not null) return fp == expectFingerprint.ToLowerInvariant();
            if (expectIdPrefix is not null) return fp.StartsWith(expectIdPrefix.ToLowerInvariant(), StringComparison.Ordinal);
            return false;
        });

        try
        {
            await _ssl.AuthenticateAsClientAsync(new SslClientAuthenticationOptions
            {
                TargetHost = "remotedesk",
                EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
            }, ct);
        }
        catch (AuthenticationException)
        {
            throw new InvalidOperationException("Security check failed: this isn't the host you paired with. Not connecting.");
        }
    }

    /// <summary>Sends the first message (pair/hello) and returns the first JSON reply.</summary>
    public async Task<JsonObject> HandshakeAsync(JsonObject first, CancellationToken ct)
    {
        await SendJsonAsync(first);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(10));
        while (true)
        {
            var (kind, body) = await ReadFrameAsync(timeout.Token) ?? throw new IOException("The host closed the connection.");
            if (kind == KindJson) return JsonNode.Parse(body) as JsonObject ?? throw new IOException("Bad reply.");
        }
    }

    /// <summary>Starts delivering frames through the events (on a background thread).</summary>
    public void StartReading()
    {
        _ = Task.Run(async () =>
        {
            var reason = "Connection closed.";
            try
            {
                while (!_cts.IsCancellationRequested)
                {
                    var frame = await ReadFrameAsync(_cts.Token);
                    if (frame is null) break;
                    var (kind, body) = frame.Value;
                    switch (kind)
                    {
                        case KindJson:
                            if (JsonNode.Parse(body) is JsonObject o) Json?.Invoke(o);
                            break;
                        case KindVideo when body.Length > 1:
                            Video?.Invoke(body[1..], (body[0] & 1) == 1);
                            break;
                        case KindAudio when body.Length > 1 && body[0] == 1:
                            Audio?.Invoke(body[1..]);
                            break;
                    }
                }
            }
            catch (OperationCanceledException) { reason = "Disconnected."; }
            catch (Exception ex) { reason = "Connection lost."; Log.Warn($"Read loop: {ex.Message}"); }
            Closed?.Invoke(reason);
        });
    }

    public Task SendJsonAsync(JsonObject o) => SendFrameAsync(KindJson, Encoding.UTF8.GetBytes(o.ToJsonString()));

    public void SendInput(byte[] payload) => _ = SendFrameAsync(KindInput, payload);

    private async Task SendFrameAsync(byte kind, byte[] payload)
    {
        if (_ssl is null) return;
        var header = new byte[5];
        BinaryPrimitives.WriteInt32BigEndian(header, payload.Length + 1);
        header[4] = kind;
        await _writeLock.WaitAsync();
        try
        {
            await _ssl.WriteAsync(header);
            await _ssl.WriteAsync(payload);
            await _ssl.FlushAsync();
        }
        catch (Exception ex)
        {
            Log.Warn($"Send failed: {ex.Message}");
        }
        finally
        {
            _writeLock.Release();
        }
    }

    private async Task<(byte Kind, byte[] Body)?> ReadFrameAsync(CancellationToken ct)
    {
        var header = new byte[5];
        if (!await ReadExactAsync(header, ct)) return null;
        var len = BinaryPrimitives.ReadInt32BigEndian(header);
        if (len < 1 || len > MaxFrame) throw new IOException($"Bad frame length {len}");
        var body = new byte[len - 1];
        if (!await ReadExactAsync(body, ct)) return null;
        return (header[4], body);
    }

    private async Task<bool> ReadExactAsync(byte[] buf, CancellationToken ct)
    {
        var read = 0;
        while (read < buf.Length)
        {
            var n = await _ssl!.ReadAsync(buf.AsMemory(read), ct);
            if (n == 0) return false;
            read += n;
        }
        return true;
    }

    public void Dispose()
    {
        try { _ = SendJsonAsync(new JsonObject { ["type"] = "bye" }); } catch { }
        _cts.Cancel();
        try { _ssl?.Dispose(); } catch { }
        try { _tcp?.Dispose(); } catch { }
    }

    public static string DescribeError(string? reason, string hostName) => reason switch
    {
        "wrong-code" => $"{hostName} rejected the code. Check it and try again (or show a new code).",
        "pairing-closed" => $"Pairing isn't open on {hostName}. Choose \"Pair new device\" there first.",
        "not-paired" => $"{hostName} doesn't recognise this PC any more. Remove it here and pair again.",
        _ => $"{hostName} refused the connection ({reason ?? "unknown"}).",
    };
}
