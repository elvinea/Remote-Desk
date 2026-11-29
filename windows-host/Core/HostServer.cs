using System.Collections.Concurrent;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Text.Json.Nodes;

namespace RemoteDesk.Host.Core;

/// <summary>
/// Accepts TLS connections from the iPhone. The first message must be either
/// "pair" (with a valid pairing code) or "hello" (from an already-paired device);
/// anything else is dropped.
/// </summary>
internal sealed class HostServer : IDisposable
{
    private static readonly TimeSpan FirstMessageTimeout = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan BlockDuration = TimeSpan.FromMinutes(1);
    private const int FailuresBeforeBlock = 5;

    private readonly HostIdentity _identity;
    private readonly DeviceStore _devices;
    private readonly CancellationTokenSource _stop = new();
    private readonly ConcurrentDictionary<Guid, Session> _sessions = new();
    private readonly ConcurrentDictionary<IPAddress, (int Failures, DateTime BlockedUntil)> _failures = new();
    private TcpListener? _listener;

    public PairingSession? Pairing { get; set; }

    public int Port { get; private set; }

    public event Action? SessionsChanged;
    public event Action<string>? DevicePaired;
    public event Action<string>? DeviceConnected;

    public IReadOnlyList<string> ConnectedDeviceNames => _sessions.Values.Select(s => s.DeviceName).ToList();

    public HostServer(HostIdentity identity, DeviceStore devices)
    {
        _identity = identity;
        _devices = devices;
    }

    public void Start(int port = Protocol.DefaultPort)
    {
        _listener = new TcpListener(IPAddress.IPv6Any, port);
        _listener.Server.DualMode = true; // accept IPv4 and IPv6
        _listener.Start();
        Port = port;
        Log.Info($"Listening on port {port}");
        _ = AcceptLoopAsync(_stop.Token);
    }

    public void DisconnectAll()
    {
        foreach (var s in _sessions.Values) s.Close();
    }

    /// <summary>Drops any live session for a device (used when it is removed).</summary>
    public void Disconnect(string deviceId)
    {
        foreach (var s in _sessions.Values.Where(s => s.DeviceId == deviceId)) s.Close();
    }

    private async Task AcceptLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try
            {
                client = await _listener!.AcceptTcpClientAsync(ct);
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex)
            {
                Log.Error("Accept failed", ex);
                await Task.Delay(500, ct).ContinueWith(_ => { });
                continue;
            }

            _ = HandleClientAsync(client, ct);
        }
    }

    private async Task HandleClientAsync(TcpClient client, CancellationToken serverCt)
    {
        var remote = ((IPEndPoint)client.Client.RemoteEndPoint!).Address;
        if (remote.IsIPv4MappedToIPv6) remote = remote.MapToIPv4();

        if (IsBlocked(remote))
        {
            client.Dispose(); // silent drop
            return;
        }

        client.NoDelay = true;
        using var _ = client;
        using var ssl = new SslStream(client.GetStream(), leaveInnerStreamOpen: false);
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(serverCt);

        try
        {
            await ssl.AuthenticateAsServerAsync(new SslServerAuthenticationOptions
            {
                ServerCertificate = _identity.Certificate,
                ClientCertificateRequired = false,
                EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
            }, cts.Token);

            // First message: pair or hello, within the timeout.
            using var firstTimeout = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
            firstTimeout.CancelAfter(FirstMessageTimeout);
            var first = await Protocol.ReadAsync(ssl, firstTimeout.Token);
            if (first is null) return;

            var (deviceId, deviceName) = await AuthenticateAsync(first, ssl, remote, cts.Token);
            if (deviceId is null) return;

            var session = new Session(Guid.NewGuid(), deviceId, deviceName!, cts, ssl);
            _sessions[session.Id] = session;
            SessionsChanged?.Invoke();
            DeviceConnected?.Invoke(deviceName!);
            Log.Info($"Session started: {deviceName} from {remote}");

            try
            {
                await SessionLoopAsync(ssl, cts.Token);
            }
            finally
            {
                _sessions.TryRemove(session.Id, out var _removed);
                SessionsChanged?.Invoke();
                Log.Info($"Session ended: {deviceName}");
            }
        }
        catch (OperationCanceledException) { }
        catch (AuthenticationException ex) { Log.Warn($"TLS failed from {remote}: {ex.Message}"); }
        catch (IOException) { }
        catch (Exception ex) { Log.Error($"Client {remote} error", ex); }
    }

    /// <returns>(deviceId, deviceName), or (null, null) when rejected.</returns>
    private async Task<(string?, string?)> AuthenticateAsync(JsonObject msg, Stream ssl, IPAddress remote, CancellationToken ct)
    {
        var type = (string?)msg["type"];
        var deviceId = (string?)msg["deviceId"];
        var token = (string?)msg["token"];

        if (string.IsNullOrWhiteSpace(deviceId) || string.IsNullOrWhiteSpace(token) || token.Length < 32)
        {
            RecordFailure(remote);
            return (null, null);
        }

        switch (type)
        {
            case "pair":
            {
                var code = (string?)msg["code"] ?? "";
                var name = Trim((string?)msg["deviceName"], 64) ?? "iPhone";
                var pairing = Pairing;

                if (pairing is null || !pairing.TryUse(code))
                {
                    RecordFailure(remote);
                    await Protocol.WriteAsync(ssl, Protocol.Error(pairing?.IsActive == true ? "wrong-code" : "pairing-closed"), ct);
                    return (null, null);
                }

                _devices.Add(deviceId, name, token);
                Log.Info($"Paired new device: {name}");
                DevicePaired?.Invoke(name);
                await Protocol.WriteAsync(ssl, Welcome("pairOk"), ct);
                return (deviceId, name);
            }

            case "hello":
            {
                var device = _devices.Verify(deviceId, token);
                if (device is null)
                {
                    RecordFailure(remote);
                    await Protocol.WriteAsync(ssl, Protocol.Error("not-paired"), ct);
                    return (null, null);
                }

                await Protocol.WriteAsync(ssl, Welcome("welcome"), ct);
                return (device.DeviceId, device.Name);
            }

            default:
                RecordFailure(remote);
                return (null, null);
        }
    }

    private static async Task SessionLoopAsync(Stream ssl, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var msg = await Protocol.ReadAsync(ssl, ct);
            if (msg is null) return;

            switch ((string?)msg["type"])
            {
                case "ping":
                    await Protocol.WriteAsync(ssl, new JsonObject { ["type"] = "pong", ["t"] = msg["t"]?.DeepClone() }, ct);
                    break;
                case "bye":
                    return;
                // Phase 2b+: stream control, input, etc.
            }
        }
    }

    private JsonObject Welcome(string type) => new()
    {
        ["type"] = type,
        ["v"] = Protocol.Version,
        ["hostId"] = _identity.HostId,
        ["hostName"] = _identity.HostName,
        ["hostKind"] = "windows",
        ["hostVersion"] = typeof(HostServer).Assembly.GetName().Version?.ToString(3),
    };

    private bool IsBlocked(IPAddress ip) =>
        _failures.TryGetValue(ip, out var f) && f.BlockedUntil > DateTime.Now;

    private void RecordFailure(IPAddress ip)
    {
        var entry = _failures.AddOrUpdate(ip, (1, DateTime.MinValue), (_, f) => (f.Failures + 1, f.BlockedUntil));
        if (entry.Failures >= FailuresBeforeBlock)
        {
            _failures[ip] = (0, DateTime.Now + BlockDuration);
            Log.Warn($"Blocked {ip} for {BlockDuration.TotalSeconds:0}s after repeated failures");
        }
    }

    private static string? Trim(string? s, int max) =>
        s is null ? null : (s.Length > max ? s[..max] : s).Trim();

    public void Dispose()
    {
        _stop.Cancel();
        DisconnectAll();
        _listener?.Stop();
    }

    private sealed record Session(Guid Id, string DeviceId, string DeviceName, CancellationTokenSource Cts, SslStream Stream)
    {
        public void Close()
        {
            try { Cts.Cancel(); } catch { }
            try { Stream.Close(); } catch { }
        }
    }
}
