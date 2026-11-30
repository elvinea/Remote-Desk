using System.Diagnostics;
using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.Video;

internal sealed record StreamSettings(int MaxHeight, int Fps, int BitrateKbps, int Screen)
{
    public static StreamSettings Default { get; } = new(1080, 60, 15000, 0);

    public StreamSettings Clamp() => new(
        Math.Clamp(MaxHeight, 360, 2160),
        Math.Clamp(Fps, 15, 120),
        Math.Clamp(BitrateKbps, 1000, 80000),
        Math.Clamp(Screen, 0, Math.Max(0, ScreenList.All.Count - 1)));
}

/// <summary>Which capture method to use (tray menu → Capture method). Saved in settings.json.</summary>
internal static class CaptureSettings
{
    public static readonly (string Id, string Label)[] Methods =
    {
        ("auto", "Automatic (recommended)"),
        ("gfxcapture", "Windows Graphics Capture (best for games)"),
        ("ddagrab", "Desktop Duplication"),
        ("gdigrab", "GDI (slow, most compatible)"),
    };

    private static string File => Path.Combine(AppPaths.DataDir, "capture.txt");

    public static string Current
    {
        get
        {
            try { return System.IO.File.Exists(File) ? System.IO.File.ReadAllText(File).Trim() : "auto"; }
            catch { return "auto"; }
        }
        set
        {
            try { System.IO.File.WriteAllText(File, value); } catch { }
        }
    }

    /// <summary>Methods to try, in order.</summary>
    public static string[] Order() => Current switch
    {
        "gfxcapture" => new[] { "gfxcapture", "ddagrab", "gdigrab" },
        "ddagrab" => new[] { "ddagrab", "gdigrab" },
        "gdigrab" => new[] { "gdigrab" },
        _ => new[] { "gfxcapture", "ddagrab", "gdigrab" },
    };
}

internal sealed record ScreenInfo(int Index, string Name, Rectangle Bounds, bool Primary);

/// <summary>The PC's monitors, in Windows display order (DISPLAY1, DISPLAY2, …).</summary>
internal static class ScreenList
{
    public static IReadOnlyList<ScreenInfo> All =>
        System.Windows.Forms.Screen.AllScreens
            .OrderBy(s => DisplayNumber(s.DeviceName))
            .Select((s, i) => new ScreenInfo(i, $"Screen {i + 1}", s.Bounds, s.Primary))
            .ToList();

    private static int DisplayNumber(string deviceName)
    {
        var digits = new string(deviceName.Where(char.IsDigit).ToArray());
        return int.TryParse(digits, out var n) ? n : int.MaxValue;
    }
}

/// <summary>
/// Captures the main screen and encodes it to H.264 with the bundled ffmpeg.exe.
/// Uses the GPU encoder when there is one (NVIDIA, Intel, AMD), otherwise x264 on the CPU.
/// </summary>
internal sealed class ScreenStreamer : IDisposable
{
    private static readonly string[] EncoderPreference = { "h264_nvenc", "h264_qsv", "h264_amf", "libx264" };
    private static readonly SemaphoreSlim ProbeLock = new(1, 1);
    private static string? _encoder;

    private Process? _process;
    private readonly CancellationTokenSource _cts = new();
    private readonly AnnexBSplitter _splitter = new();
    private long _frames;

    public static string FfmpegPath => Path.Combine(AppContext.BaseDirectory, "ffmpeg.exe");

    public string? Encoder { get; private set; }
    public string? CaptureMethod { get; private set; }
    public int Screen { get; private set; }

    /// <summary>Raised on a background thread for every encoded frame (access unit, isKeyframe).</summary>
    public event Action<byte[], bool>? AccessUnit;

    /// <summary>Raised if ffmpeg stops on its own, with a short reason.</summary>
    public event Action<string>? Failed;

    public ScreenStreamer()
    {
        _splitter.OnAccessUnit = (au, key) =>
        {
            Interlocked.Increment(ref _frames);
            AccessUnit?.Invoke(au, key);
        };
    }

    /// <summary>Starts capture. Throws with a readable message if it can't.</summary>
    public async Task StartAsync(StreamSettings settings)
    {
        if (!File.Exists(FfmpegPath))
            throw new InvalidOperationException("ffmpeg.exe is missing next to RemoteDesk.Host.exe.");

        settings = settings.Clamp();
        Screen = settings.Screen;
        Encoder = await PickEncoderAsync();

        // Windows Graphics Capture handles games best; Desktop Duplication and GDI are fallbacks.
        foreach (var method in CaptureSettings.Order())
        {
            CaptureMethod = method;
            var args = BuildArgs(method, Encoder, settings);
            Log.Info($"Starting ffmpeg ({method}, {Encoder}, screen {settings.Screen + 1}, {settings.MaxHeight}p{settings.Fps} @ {settings.BitrateKbps} kbps)");
            StartProcess(args);

            // Give it a moment: if it dies straight away, try the next method.
            for (var i = 0; i < 30 && Interlocked.Read(ref _frames) == 0; i++)
            {
                if (_process!.HasExited) break;
                await Task.Delay(100);
            }

            if (!_process!.HasExited) return;
            Log.Warn($"ffmpeg exited early with {method} (code {_process.ExitCode})");
        }

        throw new InvalidOperationException("Screen capture failed to start. See host.log for details.");
    }

    private static List<string> BuildArgs(string method, string encoder, StreamSettings s)
    {
        var scale = $"scale=w=-2:h=min(ih\\,{s.MaxHeight}):flags=fast_bilinear,format=nv12";
        var a = new List<string> { "-hide_banner", "-loglevel", "warning", "-nostdin" };

        if (method == "gfxcapture")
        {
            // Windows Graphics Capture (what OBS uses): keeps working with fullscreen games.
            // It only sends frames when the screen changes, so fps= keeps a steady rate for the encoder.
            a.AddRange(new[] { "-filter_complex",
                $"gfxcapture=monitor_idx={s.Screen}:capture_cursor=1:max_framerate={s.Fps},hwdownload,format=bgra,fps={s.Fps},{scale}" });
        }
        else if (method == "ddagrab")
        {
            a.AddRange(new[] { "-filter_complex", $"ddagrab=output_idx={s.Screen}:framerate={s.Fps}:draw_mouse=1,hwdownload,format=bgra,{scale}" });
        }
        else
        {
            var screens = ScreenList.All;
            var b = screens.Count > s.Screen ? screens[s.Screen].Bounds : System.Windows.Forms.Screen.PrimaryScreen!.Bounds;
            a.AddRange(new[]
            {
                "-f", "gdigrab", "-framerate", s.Fps.ToString(), "-draw_mouse", "1",
                "-offset_x", b.X.ToString(), "-offset_y", b.Y.ToString(), "-video_size", $"{b.Width}x{b.Height}",
                "-i", "desktop", "-vf", scale,
            });
        }

        a.AddRange(new[] { "-c:v", encoder });
        a.AddRange(encoder switch
        {
            "h264_nvenc" => new[] { "-preset", "p1", "-tune", "ull", "-zerolatency", "1", "-rc", "cbr", "-delay", "0" },
            "h264_qsv" => new[] { "-preset", "veryfast", "-async_depth", "1", "-look_ahead", "0" },
            "h264_amf" => new[] { "-usage", "ultralowlatency", "-quality", "speed", "-rc", "cbr" },
            _ => new[] { "-preset", "ultrafast", "-tune", "zerolatency", "-profile:v", "main" },
        });

        var kbps = s.BitrateKbps;
        a.AddRange(new[]
        {
            "-b:v", $"{kbps}k", "-maxrate", $"{kbps}k", "-bufsize", $"{Math.Max(kbps / s.Fps * 2, 200)}k",
            "-g", (s.Fps * 2).ToString(), "-bf", "0",
            // SPS/PPS on every keyframe (so the phone can join any time) + a delimiter before every frame.
            "-bsf:v", "dump_extra=freq=keyframe,h264_metadata=aud=insert",
            "-f", "h264", "-",
        });
        return a;
    }

    private void StartProcess(List<string> args)
    {
        StopProcess();
        Interlocked.Exchange(ref _frames, 0);

        var psi = new ProcessStartInfo(FfmpegPath)
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
        };
        foreach (var arg in args) psi.ArgumentList.Add(arg);

        var p = Process.Start(psi) ?? throw new InvalidOperationException("Couldn't start ffmpeg.exe.");
        _process = p;
        _ = ReadVideoAsync(p, _cts.Token);
        _ = ReadErrorsAsync(p);
    }

    private async Task ReadVideoAsync(Process p, CancellationToken ct)
    {
        var buffer = new byte[256 * 1024];
        var stdout = p.StandardOutput.BaseStream;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var n = await stdout.ReadAsync(buffer, ct);
                if (n == 0) break;
                _splitter.Push(buffer.AsSpan(0, n));
            }
        }
        catch (OperationCanceledException) { return; }
        catch (Exception ex) { Log.Error("Reading ffmpeg output failed", ex); }

        if (!ct.IsCancellationRequested && ReferenceEquals(p, _process) && Interlocked.Read(ref _frames) > 0)
            Failed?.Invoke("Screen capture stopped unexpectedly.");
    }

    private static async Task ReadErrorsAsync(Process p)
    {
        try
        {
            string? line;
            while ((line = await p.StandardError.ReadLineAsync()) is not null)
            {
                if (!string.IsNullOrWhiteSpace(line)) Log.Warn($"ffmpeg: {line}");
            }
        }
        catch { }
    }

    /// <summary>Finds the best H.264 encoder this PC supports (cached after the first check).</summary>
    private static async Task<string> PickEncoderAsync()
    {
        await ProbeLock.WaitAsync();
        try
        {
            if (_encoder is not null) return _encoder;

            foreach (var enc in EncoderPreference)
            {
                if (await EncoderWorksAsync(enc))
                {
                    Log.Info($"Using encoder {enc}");
                    return _encoder = enc;
                }
            }
            return _encoder = "libx264";
        }
        finally
        {
            ProbeLock.Release();
        }
    }

    private static async Task<bool> EncoderWorksAsync(string encoder)
    {
        try
        {
            var psi = new ProcessStartInfo(FfmpegPath)
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true,
            };
            foreach (var arg in new[]
                     {
                         "-hide_banner", "-loglevel", "error", "-nostdin",
                         "-f", "lavfi", "-i", "color=c=black:s=1280x720:r=30",
                         "-frames:v", "5", "-pix_fmt", "nv12", "-c:v", encoder, "-f", "null", "-",
                     })
                psi.ArgumentList.Add(arg);

            using var p = Process.Start(psi)!;
            _ = p.StandardOutput.ReadToEndAsync();
            _ = p.StandardError.ReadToEndAsync();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            try
            {
                await p.WaitForExitAsync(timeout.Token);
            }
            catch (OperationCanceledException)
            {
                try { p.Kill(entireProcessTree: true); } catch { }
                return false;
            }
            return p.ExitCode == 0;
        }
        catch
        {
            return false;
        }
    }

    private void StopProcess()
    {
        var p = _process;
        _process = null;
        if (p is null) return;
        try
        {
            if (!p.HasExited) p.Kill(entireProcessTree: true);
        }
        catch { }
        p.Dispose();
    }

    public void Dispose()
    {
        _cts.Cancel();
        StopProcess();
    }
}
