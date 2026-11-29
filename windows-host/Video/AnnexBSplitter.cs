namespace RemoteDesk.Host.Video;

/// <summary>
/// Cuts ffmpeg's raw H.264 byte stream into access units (one per video frame).
/// ffmpeg is told to put an Access Unit Delimiter (NAL type 9) at the start of every frame,
/// so each frame runs from one AUD to the next.
/// </summary>
internal sealed class AnnexBSplitter
{
    private byte[] _buf = new byte[1 << 20];
    private int _len;
    private int _scanFrom;

    /// <summary>Called with each complete access unit and whether it is a keyframe (IDR).</summary>
    public Action<byte[], bool>? OnAccessUnit;

    public void Push(ReadOnlySpan<byte> data)
    {
        if (_len + data.Length > _buf.Length)
            Array.Resize(ref _buf, Math.Max(_buf.Length * 2, _len + data.Length));
        data.CopyTo(_buf.AsSpan(_len));
        _len += data.Length;

        while (true)
        {
            var next = FindAud(_scanFrom);
            if (next < 0)
            {
                // Keep a few bytes of overlap so a start code split across reads is still found.
                _scanFrom = Math.Max(4, _len - 4);
                return;
            }

            if (next > 0)
            {
                var au = _buf.AsSpan(0, next).ToArray();
                OnAccessUnit?.Invoke(au, ContainsIdr(au));
                Buffer.BlockCopy(_buf, next, _buf, 0, _len - next);
                _len -= next;
            }

            _scanFrom = 4; // skip past the AUD now sitting at the start
        }
    }

    /// <summary>Index of the start code (3- or 4-byte) of the next AUD at or after <paramref name="from"/>.</summary>
    private int FindAud(int from)
    {
        for (var i = Math.Max(from, 0); i + 3 < _len; i++)
        {
            if (_buf[i] == 0 && _buf[i + 1] == 0 && _buf[i + 2] == 1 && (_buf[i + 3] & 0x1F) == 9)
                return i > 0 && _buf[i - 1] == 0 ? i - 1 : i;
        }
        return -1;
    }

    public static bool ContainsIdr(ReadOnlySpan<byte> au)
    {
        for (var i = 0; i + 3 < au.Length; i++)
        {
            if (au[i] == 0 && au[i + 1] == 0 && au[i + 2] == 1 && (au[i + 3] & 0x1F) == 5)
                return true;
        }
        return false;
    }
}
