using NAudio.Wave;

namespace RemoteDesk.Viewer.Media;

/// <summary>Plays the host's 48 kHz stereo 16-bit sound with a small buffer; drops audio if it builds up.</summary>
internal sealed class AudioOut : IDisposable
{
    private readonly BufferedWaveProvider _buffer = new(new WaveFormat(48000, 16, 2))
    {
        BufferDuration = TimeSpan.FromSeconds(1),
        DiscardOnBufferOverflow = true,
    };
    private WaveOutEvent? _out;

    public void Start()
    {
        if (_out is not null) return;
        _buffer.ClearBuffer();
        _out = new WaveOutEvent { DesiredLatency = 80, NumberOfBuffers = 3 };
        _out.Init(_buffer);
        _out.Play();
    }

    public void Stop()
    {
        _out?.Stop();
        _out?.Dispose();
        _out = null;
        _buffer.ClearBuffer();
    }

    public void Add(byte[] pcm)
    {
        if (_out is null) return;
        // More than ~200 ms queued means we've fallen behind: drop to stay in sync with the picture.
        if (_buffer.BufferedDuration > TimeSpan.FromMilliseconds(200)) _buffer.ClearBuffer();
        _buffer.AddSamples(pcm, 0, pcm.Length);
    }

    public void Dispose() => Stop();
}
