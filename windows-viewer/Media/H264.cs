namespace RemoteDesk.Viewer.Media;

/// <summary>Small H.264 helpers: find NAL units and read the picture size from an SPS.</summary>
internal static class H264
{
    /// <summary>Yields (offset, length) of each NAL unit (without start code) in an Annex B buffer.</summary>
    public static IEnumerable<(int Offset, int Length)> Nals(byte[] b)
    {
        var start = -1;
        var i = 0;
        while (i + 2 < b.Length)
        {
            if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1)
            {
                if (start >= 0)
                {
                    var end = i;
                    if (end > start && b[end - 1] == 0) end--;
                    if (end > start) yield return (start, end - start);
                }
                i += 3;
                start = i;
            }
            else i++;
        }
        if (start >= 0 && start < b.Length) yield return (start, b.Length - start);
    }

    public static bool IsKeyframe(byte[] au) => Nals(au).Any(n => (au[n.Offset] & 0x1F) == 5);

    /// <summary>Picture size from the first SPS in the access unit, or null.</summary>
    public static (int Width, int Height)? SizeFromAccessUnit(byte[] au)
    {
        foreach (var (off, len) in Nals(au))
        {
            if ((au[off] & 0x1F) != 7) continue;
            try { return ParseSps(au.AsSpan(off + 1, len - 1)); } catch { return null; }
        }
        return null;
    }

    private static (int, int) ParseSps(ReadOnlySpan<byte> nal)
    {
        // Remove emulation-prevention bytes (00 00 03 → 00 00).
        var rbsp = new List<byte>(nal.Length);
        var zeros = 0;
        foreach (var x in nal)
        {
            if (zeros >= 2 && x == 3) { zeros = 0; continue; }
            rbsp.Add(x);
            zeros = x == 0 ? zeros + 1 : 0;
        }
        var r = new BitReader(rbsp.ToArray());

        var profile = r.Bits(8);
        r.Bits(8); // constraint flags
        r.Bits(8); // level
        r.Ue();    // sps id

        var chroma = 1;
        var separateColourPlane = false;
        if (profile is 100 or 110 or 122 or 244 or 44 or 83 or 86 or 118 or 128 or 138 or 139 or 134 or 135)
        {
            chroma = r.Ue();
            if (chroma == 3) separateColourPlane = r.Bit();
            r.Ue(); r.Ue();   // bit depths
            r.Bit();          // qpprime_y_zero_transform_bypass
            if (r.Bit())      // seq_scaling_matrix_present
            {
                var lists = chroma != 3 ? 8 : 12;
                for (var i = 0; i < lists; i++)
                    if (r.Bit()) SkipScalingList(r, i < 6 ? 16 : 64);
            }
        }

        r.Ue(); // log2_max_frame_num
        var pocType = r.Ue();
        if (pocType == 0) r.Ue();
        else if (pocType == 1)
        {
            r.Bit(); r.Se(); r.Se();
            var n = r.Ue();
            for (var i = 0; i < n; i++) r.Se();
        }
        r.Ue();  // max_num_ref_frames
        r.Bit(); // gaps
        var wMbs = r.Ue() + 1;
        var hMap = r.Ue() + 1;
        var frameMbsOnly = r.Bit();
        if (!frameMbsOnly) r.Bit();
        r.Bit(); // direct_8x8
        int cl = 0, cr = 0, ct = 0, cb = 0;
        if (r.Bit()) { cl = r.Ue(); cr = r.Ue(); ct = r.Ue(); cb = r.Ue(); }

        var width = wMbs * 16;
        var height = (frameMbsOnly ? 1 : 2) * hMap * 16;
        int cropX, cropY;
        if (chroma == 0 || separateColourPlane)
        {
            cropX = 1;
            cropY = frameMbsOnly ? 1 : 2;
        }
        else
        {
            var subW = chroma == 3 ? 1 : 2;
            var subH = chroma == 1 ? 2 : 1;
            cropX = subW;
            cropY = subH * (frameMbsOnly ? 1 : 2);
        }
        return (width - (cl + cr) * cropX, height - (ct + cb) * cropY);
    }

    private static void SkipScalingList(BitReader r, int size)
    {
        int last = 8, next = 8;
        for (var j = 0; j < size; j++)
        {
            if (next != 0) next = (last + r.Se() + 256) % 256;
            last = next == 0 ? last : next;
        }
    }

    private sealed class BitReader
    {
        private readonly byte[] _d;
        private int _pos;
        public BitReader(byte[] d) { _d = d; }
        public bool Bit()
        {
            var v = (_d[_pos >> 3] >> (7 - (_pos & 7))) & 1;
            _pos++;
            return v == 1;
        }
        public int Bits(int n)
        {
            var v = 0;
            for (var i = 0; i < n; i++) v = (v << 1) | (Bit() ? 1 : 0);
            return v;
        }
        public int Ue()
        {
            var zeros = 0;
            while (!Bit()) { zeros++; if (zeros > 31) throw new InvalidDataException(); }
            return (1 << zeros) - 1 + (zeros == 0 ? 0 : Bits(zeros));
        }
        public int Se()
        {
            var k = Ue();
            return (k & 1) == 1 ? (k + 1) / 2 : -(k / 2);
        }
    }
}
