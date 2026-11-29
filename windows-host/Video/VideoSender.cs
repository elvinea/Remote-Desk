using System.Threading.Channels;
using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.Video;

/// <summary>
/// Queues encoded frames for one connection and sends them in order.
/// If the network falls behind, frames are dropped until the next keyframe,
/// so the picture stays live instead of lagging further and further behind.
/// </summary>
internal sealed class VideoSender
{
    private const int QueueFrames = 4;

    private readonly Channel<(byte[] Au, bool Key)> _queue =
        Channel.CreateBounded<(byte[], bool)>(new BoundedChannelOptions(QueueFrames)
        {
            SingleReader = true,
            SingleWriter = true,
            FullMode = BoundedChannelFullMode.Wait, // TryWrite returns false when full
        });

    private readonly Func<byte, ReadOnlyMemory<byte>, ReadOnlyMemory<byte>, Task> _send;
    private bool _waitForKey = true; // the phone needs a keyframe to start
    private long _sent, _dropped;

    public VideoSender(Func<byte, ReadOnlyMemory<byte>, ReadOnlyMemory<byte>, Task> send)
    {
        _send = send;
    }

    public long Sent => Interlocked.Read(ref _sent);
    public long Dropped => Interlocked.Read(ref _dropped);

    /// <summary>Called from the encoder thread.</summary>
    public void Offer(byte[] au, bool key)
    {
        if (_waitForKey && !key)
        {
            Interlocked.Increment(ref _dropped);
            return;
        }

        if (_queue.Writer.TryWrite((au, key)))
        {
            _waitForKey = false;
        }
        else
        {
            _waitForKey = true;
            Interlocked.Increment(ref _dropped);
        }
    }

    /// <summary>Restart from the next keyframe (e.g. after the stream restarts).</summary>
    public void Reset() => _waitForKey = true;

    public async Task RunAsync(CancellationToken ct)
    {
        var flags = new byte[1];
        try
        {
            await foreach (var (au, key) in _queue.Reader.ReadAllAsync(ct))
            {
                flags[0] = key ? (byte)1 : (byte)0;
                await _send(Protocol.KindVideo, flags, au);
                Interlocked.Increment(ref _sent);
            }
        }
        catch (OperationCanceledException) { }
    }

    public void Complete() => _queue.Writer.TryComplete();
}
