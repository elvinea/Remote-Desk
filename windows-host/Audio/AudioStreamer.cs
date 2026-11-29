using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;
using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.Audio;

/// <summary>
/// Captures whatever the PC is playing (WASAPI loopback on the default output device)
/// and converts it to 48 kHz stereo 16-bit PCM in small packets.
/// </summary>
internal sealed class AudioStreamer : IDisposable
{
    public const int SampleRate = 48000;
    public const int Channels = 2;

    private WasapiLoopbackCapture? _capture;
    private BufferedWaveProvider? _buffer;
    private ISampleProvider? _chain;
    private float[] _floatBuf = Array.Empty<float>();
    private readonly object _gate = new();

    /// <summary>Raised on the capture thread with interleaved s16le stereo 48 kHz PCM.</summary>
    public event Action<byte[]>? Pcm;

    public void Start()
    {
        Stop();

        var capture = new WasapiLoopbackCapture();
        var source = capture.WaveFormat;
        Log.Info($"Audio capture: {source.SampleRate} Hz, {source.Channels} ch, {source.BitsPerSample}-bit {source.Encoding}");

        var buffer = new BufferedWaveProvider(source)
        {
            BufferDuration = TimeSpan.FromSeconds(1),
            DiscardOnBufferOverflow = true,
            ReadFully = false,
        };

        ISampleProvider chain = buffer.ToSampleProvider();
        if (source.Channels == 1) chain = new MonoToStereoSampleProvider(chain);
        else if (source.Channels > 2) chain = new FirstTwoChannels(chain);
        if (source.SampleRate != SampleRate) chain = new WdlResamplingSampleProvider(chain, SampleRate);

        lock (_gate)
        {
            _capture = capture;
            _buffer = buffer;
            _chain = chain;
        }

        capture.DataAvailable += OnData;
        capture.RecordingStopped += (_, e) =>
        {
            if (e.Exception is not null) Log.Error("Audio capture stopped", e.Exception);
        };
        capture.StartRecording();
    }

    private void OnData(object? sender, WaveInEventArgs e)
    {
        if (e.BytesRecorded == 0) return;

        byte[] pcm;
        lock (_gate)
        {
            if (_buffer is null || _chain is null) return;
            _buffer.AddSamples(e.Buffer, 0, e.BytesRecorded);

            // Pull everything that's ready through the conversion chain.
            var srcFrames = _buffer.BufferedBytes / _buffer.WaveFormat.BlockAlign;
            var outFrames = (int)((long)srcFrames * SampleRate / _buffer.WaveFormat.SampleRate);
            var wanted = outFrames * Channels;
            if (wanted <= 0) return;
            if (_floatBuf.Length < wanted) _floatBuf = new float[wanted];

            var got = _chain.Read(_floatBuf, 0, wanted);
            got -= got % Channels;
            if (got <= 0) return;

            pcm = new byte[got * 2];
            for (var i = 0; i < got; i++)
            {
                var v = (int)(Math.Clamp(_floatBuf[i], -1f, 1f) * 32767f);
                pcm[i * 2] = (byte)(v & 0xFF);
                pcm[i * 2 + 1] = (byte)((v >> 8) & 0xFF);
            }
        }

        Pcm?.Invoke(pcm);
    }

    public void Stop()
    {
        WasapiLoopbackCapture? capture;
        lock (_gate)
        {
            capture = _capture;
            _capture = null;
            _buffer = null;
            _chain = null;
        }
        if (capture is null) return;
        try
        {
            capture.DataAvailable -= OnData;
            capture.StopRecording();
        }
        catch { }
        capture.Dispose();
    }

    public void Dispose() => Stop();

    /// <summary>Keeps only the front left/right channels of a surround stream.</summary>
    private sealed class FirstTwoChannels : ISampleProvider
    {
        private readonly ISampleProvider _src;
        private readonly int _srcChannels;
        private float[] _buf = Array.Empty<float>();

        public FirstTwoChannels(ISampleProvider src)
        {
            _src = src;
            _srcChannels = src.WaveFormat.Channels;
            WaveFormat = WaveFormat.CreateIeeeFloatWaveFormat(src.WaveFormat.SampleRate, 2);
        }

        public WaveFormat WaveFormat { get; }

        public int Read(float[] buffer, int offset, int count)
        {
            var frames = count / 2;
            var need = frames * _srcChannels;
            if (_buf.Length < need) _buf = new float[need];
            var got = _src.Read(_buf, 0, need) / _srcChannels;
            for (var f = 0; f < got; f++)
            {
                buffer[offset + f * 2] = _buf[f * _srcChannels];
                buffer[offset + f * 2 + 1] = _buf[f * _srcChannels + 1];
            }
            return got * 2;
        }
    }
}
