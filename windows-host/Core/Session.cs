using System.Net.Security;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using RemoteDesk.Host.Audio;
using RemoteDesk.Host.Input;
using RemoteDesk.Host.Video;

namespace RemoteDesk.Host.Core;

/// <summary>One connected, authenticated device.</summary>
internal sealed class Session : IDisposable
{
    private readonly SslStream _ssl;
    private readonly SemaphoreSlim _writeLock = new(1, 1);
    private readonly object _videoGate = new();
    private ScreenStreamer? _streamer;
    private VideoSender? _sender;
    private CancellationTokenSource? _videoCts;
    private AudioStreamer? _audio;
    private Channel<byte[]>? _audioQueue;
    private static readonly byte[] AudioFormatPcm16Stereo48k = { 1 };
    private readonly InputInjector _input = new();
    private int _currentScreen;

    public Guid Id { get; } = Guid.NewGuid();
    public string DeviceId { get; }
    public string DeviceName { get; }
    public CancellationTokenSource Cts { get; }

    /// <summary>Called before this session starts streaming, so other sessions can stop theirs.</summary>
    public Action<Session>? VideoStarting;

    public Session(string deviceId, string deviceName, CancellationTokenSource cts, SslStream ssl)
    {
        DeviceId = deviceId;
        DeviceName = deviceName;
        Cts = cts;
        _ssl = ssl;
        _input.CurrentScreen = () => _currentScreen;
        _input.OnProblem = problem => _ = SendJsonAsync(new JsonObject { ["type"] = "controllerError", ["reason"] = problem });
    }

    public async Task RunAsync()
    {
        var ct = Cts.Token;
        try
        {
            await ReadLoopAsync(ct);
        }
        finally
        {
            _input.ReleaseAll(); // never leave keys or buttons stuck down
        }
    }

    private async Task ReadLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var frame = await Protocol.ReadFrameAsync(_ssl, ct);
            if (frame is null) return;

            var (kind, body) = frame.Value;
            if (kind == Protocol.KindInput)
            {
                _input.Handle(body);
                continue;
            }
            if (kind != Protocol.KindJson) continue;

            var msg = Protocol.ParseJson(body);
            switch ((string?)msg["type"])
            {
                case "ping":
                    await SendJsonAsync(new JsonObject { ["type"] = "pong", ["t"] = msg["t"]?.DeepClone() });
                    break;

                case "startVideo":
                    var settings = new StreamSettings(
                        (int?)msg["maxHeight"] ?? StreamSettings.Default.MaxHeight,
                        (int?)msg["fps"] ?? StreamSettings.Default.Fps,
                        (int?)msg["bitrateKbps"] ?? StreamSettings.Default.BitrateKbps,
                        (int?)msg["screen"] ?? 0);
                    _ = StartVideoAsync(settings);
                    break;

                case "stopVideo":
                    StopVideo();
                    break;

                case "startAudio":
                    VideoStarting?.Invoke(this);
                    StartAudio();
                    break;

                case "stopAudio":
                    StopAudio();
                    break;

                case "bye":
                    return;
            }
        }
    }

    public Task SendJsonAsync(JsonObject message) =>
        SendFrameAsync(Protocol.KindJson, ReadOnlyMemory<byte>.Empty,
            System.Text.Encoding.UTF8.GetBytes(message.ToJsonString()));

    private async Task SendFrameAsync(byte kind, ReadOnlyMemory<byte> prefix, ReadOnlyMemory<byte> payload)
    {
        await _writeLock.WaitAsync(Cts.Token);
        try
        {
            await Protocol.WriteFrameAsync(_ssl, kind, prefix, payload, Cts.Token);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    private async Task StartVideoAsync(StreamSettings settings)
    {
        VideoStarting?.Invoke(this);
        StopVideo();

        var streamer = new ScreenStreamer();
        var sender = new VideoSender(SendFrameAsync);
        var videoCts = CancellationTokenSource.CreateLinkedTokenSource(Cts.Token);

        lock (_videoGate)
        {
            _streamer = streamer;
            _sender = sender;
            _videoCts = videoCts;
        }

        streamer.AccessUnit += sender.Offer;
        streamer.Failed += reason => _ = SendJsonAsync(new JsonObject { ["type"] = "videoError", ["reason"] = reason });
        _ = sender.RunAsync(videoCts.Token);

        try
        {
            await streamer.StartAsync(settings);
            _currentScreen = streamer.Screen;
            Log.Info($"Streaming to {DeviceName} with {streamer.Encoder} ({streamer.CaptureMethod})");
            await SendJsonAsync(new JsonObject
            {
                ["type"] = "videoStarted",
                ["encoder"] = streamer.Encoder,
                ["capture"] = streamer.CaptureMethod,
                ["screen"] = streamer.Screen,
                ["screens"] = new JsonArray(ScreenList.All.Select(sc => (JsonNode)new JsonObject
                {
                    ["index"] = sc.Index,
                    ["name"] = sc.Name,
                    ["width"] = sc.Bounds.Width,
                    ["height"] = sc.Bounds.Height,
                    ["primary"] = sc.Primary,
                }).ToArray()),
            });
        }
        catch (Exception ex)
        {
            Log.Error("Video start failed", ex);
            StopVideo();
            try
            {
                await SendJsonAsync(new JsonObject { ["type"] = "videoError", ["reason"] = ex.Message });
            }
            catch { }
        }
    }

    private void StartAudio()
    {
        StopAudio();
        var queue = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(20)
        {
            SingleReader = true,
            SingleWriter = true,
            FullMode = BoundedChannelFullMode.DropOldest, // network slow: lose the oldest sound, keep it live
        });
        var audio = new AudioStreamer();
        audio.Pcm += pcm => queue.Writer.TryWrite(pcm);

        lock (_videoGate)
        {
            _audio = audio;
            _audioQueue = queue;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await foreach (var pcm in queue.Reader.ReadAllAsync(Cts.Token))
                    await SendFrameAsync(Protocol.KindAudio, AudioFormatPcm16Stereo48k, pcm);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) { Log.Error("Audio send failed", ex); }
        });

        try
        {
            audio.Start();
            Log.Info($"Audio streaming to {DeviceName}");
        }
        catch (Exception ex)
        {
            Log.Error("Audio start failed", ex);
            StopAudio();
            _ = SendJsonAsync(new JsonObject { ["type"] = "audioError", ["reason"] = "Couldn't capture the PC's sound." });
        }
    }

    public void StopAudio()
    {
        AudioStreamer? audio;
        Channel<byte[]>? queue;
        lock (_videoGate)
        {
            audio = _audio;
            queue = _audioQueue;
            _audio = null;
            _audioQueue = null;
        }
        audio?.Dispose();
        queue?.Writer.TryComplete();
    }

    public void StopVideo()
    {
        ScreenStreamer? streamer;
        VideoSender? sender;
        CancellationTokenSource? cts;
        lock (_videoGate)
        {
            streamer = _streamer;
            sender = _sender;
            cts = _videoCts;
            _streamer = null;
            _sender = null;
            _videoCts = null;
        }

        if (streamer is null) return;
        if (sender is not null) Log.Info($"Video stopped for {DeviceName}: {sender.Sent} frames sent, {sender.Dropped} dropped");
        streamer.Dispose();
        sender?.Complete();
        try { cts?.Cancel(); } catch { }
        cts?.Dispose();
    }

    public void Close()
    {
        StopVideo();
        StopAudio();
        try { Cts.Cancel(); } catch { }
        try { _ssl.Close(); } catch { }
    }

    public void Dispose()
    {
        StopVideo();
        StopAudio();
        _writeLock.Dispose();
    }
}
