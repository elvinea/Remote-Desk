using System.Diagnostics;
using RemoteDesk.Viewer.Core;

namespace RemoteDesk.Viewer.Media;

/// <summary>
/// Decodes the host's H.264 stream with the bundled ffmpeg.exe into BGRA frames.
/// The decoder is (re)started whenever a new stream begins (size read from its SPS).
/// </summary>
internal sealed class VideoDecoder : IDisposable
{
    private Process? _ffmpeg;
    private Stream? _stdin;
    private readonly object _gate = new();
    private bool _waitingForKey = true;

    public int Width { get; private set; }
    public int Height { get; private set; }

    /// <summary>Latest decoded frame (BGRA, Width*Height*4). Swapped atomically.</summary>
    private byte[]? _latest;
    private long _frameCounter;

    public long FramesDecoded => Interlocked.Read(ref _frameCounter);

    /// <summary>Raised on a background thread when a new frame is ready.</summary>
    public event Action? FrameReady;

    /// <summary>Raised when the decoder can't run (e.g. ffmpeg.exe missing).</summary>
    public event Action<string>? Failed;

    public static string FfmpegPath => Path.Combine(AppContext.BaseDirectory, "ffmpeg.exe");

    /// <summary>Takes the newest frame (or null if none since last call).</summary>
    public byte[]? TakeLatest() => Interlocked.Exchange(ref _latest, null);

    public void Push(byte[] accessUnit, bool isKey)
    {
        lock (_gate)
        {
            if (isKey)
            {
                var size = H264.SizeFromAccessUnit(accessUnit);
                if (size is { } s && (s.Width != Width || s.Height != Height || _ffmpeg is null || _ffmpeg.HasExited))
                {
                    try { Start(s.Width, s.Height); }
                    catch (Exception ex)
                    {
                        Log.Error("Decoder start failed", ex);
                        Failed?.Invoke(ex.Message);
                        return;
                    }
                }
                _waitingForKey = false;
            }
            if (_waitingForKey || _stdin is null) return;

            try
            {
                _stdin.Write(accessUnit, 0, accessUnit.Length);
                _stdin.Flush();
            }
            catch (Exception ex)
            {
                Log.Warn($"Decoder write failed: {ex.Message}");
                Stop();
                _waitingForKey = true;
            }
        }
    }

    /// <summary>Forget the current stream; the next keyframe starts a fresh decoder.</summary>
    public void Reset()
    {
        lock (_gate)
        {
            _waitingForKey = true;
        }
    }

    private void Start(int width, int height)
    {
        Stop();
        if (!File.Exists(FfmpegPath)) throw new FileNotFoundException("ffmpeg.exe is missing next to RemoteDesk.Viewer.exe.");

        Width = width;
        Height = height;
        var psi = new ProcessStartInfo(FfmpegPath)
        {
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
        };
        foreach (var a in new[]
                 {
                     "-hide_banner", "-loglevel", "error",
                     "-fflags", "nobuffer", "-flags", "low_delay",
                     "-probesize", "32", "-analyzeduration", "0",
                     "-hwaccel", "auto",
                     "-f", "h264", "-i", "pipe:0",
                     "-f", "rawvideo", "-pix_fmt", "bgra", "-flush_packets", "1",
                     "pipe:1",
                 })
            psi.ArgumentList.Add(a);

        var p = Process.Start(psi) ?? throw new InvalidOperationException("Couldn't start ffmpeg.exe.");
        _ffmpeg = p;
        _stdin = p.StandardInput.BaseStream;
        var frameBytes = width * height * 4;
        _ = Task.Run(() => ReadFrames(p, frameBytes));
        _ = Task.Run(async () =>
        {
            string? line;
            while ((line = await p.StandardError.ReadLineAsync()) is not null)
                if (!string.IsNullOrWhiteSpace(line)) Log.Warn($"ffmpeg: {line}");
        });
        Log.Info($"Decoder started {width}x{height}");
    }

    private void ReadFrames(Process p, int frameBytes)
    {
        var stdout = p.StandardOutput.BaseStream;
        try
        {
            while (true)
            {
                var buf = new byte[frameBytes];
                var read = 0;
                while (read < frameBytes)
                {
                    var n = stdout.Read(buf, read, frameBytes - read);
                    if (n <= 0) return;
                    read += n;
                }
                Interlocked.Exchange(ref _latest, buf);
                Interlocked.Increment(ref _frameCounter);
                FrameReady?.Invoke();
            }
        }
        catch (Exception ex)
        {
            Log.Warn($"Decoder read ended: {ex.Message}");
        }
    }

    private void Stop()
    {
        var p = _ffmpeg;
        _ffmpeg = null;
        _stdin = null;
        if (p is null) return;
        try { p.StandardInput.Close(); } catch { }
        try { if (!p.HasExited) p.Kill(true); } catch { }
        p.Dispose();
    }

    public void Dispose()
    {
        lock (_gate) Stop();
    }
}
