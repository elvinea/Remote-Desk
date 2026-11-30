using System.Buffers.Binary;
using System.Diagnostics;
using System.Drawing.Imaging;
using System.Text;
using System.Text.Json.Nodes;
using RemoteDesk.Viewer.Core;
using RemoteDesk.Viewer.Media;

namespace RemoteDesk.Viewer.UI;

/// <summary>One connected host: shows its screen, plays its sound, sends mouse and keyboard.</summary>
internal sealed class SessionForm : Form
{
    private readonly SavedHost _host;
    private readonly HostConnection _conn;
    private readonly VideoDecoder _decoder = new();
    private readonly AudioOut _audio = new();
    private readonly VideoPanel _panel;
    private readonly ToolStrip _bar = new() { GripStyle = ToolStripGripStyle.Hidden, Dock = DockStyle.Top };
    private readonly ToolStripButton _muteBtn = new("Mute");
    private readonly ToolStripButton _screenBtn = new("Next screen") { Visible = false };
    private readonly ToolStripLabel _stats = new("Starting…") { Alignment = ToolStripItemAlignment.Right };
    private readonly System.Windows.Forms.Timer _tick = new() { Interval = 2000 };
    private readonly Stopwatch _clock = Stopwatch.StartNew();

    private int _screen;
    private int _screenCount = 1;
    private bool _muted;
    private bool _closed;
    private bool _fullscreen;
    private FormWindowState _prevState;
    private long _lastFrames;
    private int _latencyMs = -1;
    private string _encoder = "";

    public SessionForm(SavedHost host, HostConnection conn)
    {
        _host = host;
        _conn = conn;
        Text = $"{host.Name} — Remote Desk";
        Icon = Program.AppIcon;
        ClientSize = new Size(1280, 760);
        StartPosition = FormStartPosition.CenterScreen;
        KeyPreview = false;

        _panel = new VideoPanel(_decoder, SendInput) { Dock = DockStyle.Fill };
        _panel.ToggleFullscreen += ToggleFullscreen;

        var disconnect = new ToolStripButton("Disconnect");
        disconnect.Click += (_, _) => Close();
        var full = new ToolStripButton("Fullscreen (F11)");
        full.Click += (_, _) => ToggleFullscreen();
        _screenBtn.Click += (_, _) => NextScreen();
        _muteBtn.Click += (_, _) => ToggleMute();
        var keys = new ToolStripDropDownButton("Keys");
        keys.DropDownItems.Add("Windows key", null, (_, _) => Tap(0x5B));
        keys.DropDownItems.Add("Ctrl+Shift+Esc (Task Manager)", null, (_, _) => Combo(0x11, 0x10, 0x1B));
        keys.DropDownItems.Add("Alt+Tab", null, (_, _) => Combo(0x12, 0x09));
        keys.DropDownItems.Add("Alt+F4", null, (_, _) => Combo(0x12, 0x73));
        keys.DropDownItems.Add("Win+D (desktop)", null, (_, _) => Combo(0x5B, 0x44));
        keys.DropDownItems.Add(new ToolStripSeparator());
        keys.DropDownItems.Add("Paste my clipboard as typing", null, (_, _) => PasteText());
        if (host.Kind == "android")
        {
            keys.DropDownItems.Add(new ToolStripSeparator());
            keys.DropDownItems.Add("Back", null, (_, _) => Tap(0xA6));
            keys.DropDownItems.Add("Home", null, (_, _) => Tap(0xAC));
            keys.DropDownItems.Add("OK / Select", null, (_, _) => Tap(0x29));
            keys.DropDownItems.Add("Play / Pause", null, (_, _) => Tap(0xB3));
        }
        _bar.Items.AddRange(new ToolStripItem[] { disconnect, full, _screenBtn, _muteBtn, keys, _stats });

        Controls.Add(_panel);
        Controls.Add(_bar);

        _decoder.FrameReady += () => { if (!_closed) _panel.FrameArrived(); };
        _decoder.Failed += msg => UI(() => _stats.Text = msg);
        _conn.Video += (au, key) => _decoder.Push(au, key);
        _conn.Audio += pcm => { if (!_muted) _audio.Add(pcm); };
        _conn.Json += msg => UI(() => OnJson(msg));
        _conn.Closed += reason => UI(() => OnClosed(reason));

        _tick.Tick += (_, _) => OnTick();
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        _conn.StartReading();
        _audio.Start();
        StartVideo();
        _ = _conn.SendJsonAsync(new JsonObject { ["type"] = "startAudio" });
        _tick.Start();
        _panel.Focus();
    }

    private void StartVideo()
    {
        _decoder.Reset();
        _ = _conn.SendJsonAsync(new JsonObject
        {
            ["type"] = "startVideo",
            ["maxHeight"] = 1080,
            ["fps"] = 60,
            ["bitrateKbps"] = 15000,
            ["screen"] = _screen,
        });
    }

    private void OnJson(JsonObject msg)
    {
        switch ((string?)msg["type"])
        {
            case "videoStarted":
                _encoder = (string?)msg["encoder"] ?? "";
                _screen = (int?)msg["screen"] ?? _screen;
                _screenCount = (msg["screens"] as JsonArray)?.Count ?? 1;
                _screenBtn.Visible = _screenCount > 1;
                _screenBtn.Text = $"Screen {_screen + 1}/{_screenCount} ▸";
                break;
            case "pong":
                if ((double?)msg["t"] is { } t) _latencyMs = (int)(_clock.Elapsed.TotalMilliseconds - t);
                break;
            case "videoError":
                _stats.Text = "Video problem: " + ((string?)msg["reason"] ?? "unknown");
                break;
            case "audioError":
            case "controllerError":
            case "notice":
                _stats.Text = (string?)msg["reason"] ?? (string?)msg["message"] ?? "";
                break;
            case "bye":
                OnClosed((string?)msg["reason"] ?? "The host ended the session.");
                break;
        }
    }

    private void OnTick()
    {
        _ = _conn.SendJsonAsync(new JsonObject { ["type"] = "ping", ["t"] = _clock.Elapsed.TotalMilliseconds });
        var frames = _decoder.FramesDecoded;
        var fps = (frames - _lastFrames) / 2.0;
        _lastFrames = frames;
        var size = _decoder.Width > 0 ? $"{_decoder.Width}×{_decoder.Height}" : "waiting for picture";
        var lat = _latencyMs >= 0 ? $" · {_latencyMs} ms" : "";
        var enc = _encoder.Length > 0 ? $" · {_encoder}" : "";
        _stats.Text = $"{size} · {fps:0} fps{lat}{enc}";
    }

    private void OnClosed(string reason)
    {
        if (_closed) return;
        _closed = true;
        _tick.Stop();
        _panel.ShowMessage(reason);
        _stats.Text = reason;
        Text = $"{_host.Name} — disconnected";
    }

    private void NextScreen()
    {
        if (_screenCount < 2) return;
        _screen = (_screen + 1) % _screenCount;
        StartVideo();
    }

    private void ToggleMute()
    {
        _muted = !_muted;
        _muteBtn.Text = _muted ? "Unmute" : "Mute";
        _ = _conn.SendJsonAsync(new JsonObject { ["type"] = _muted ? "stopAudio" : "startAudio" });
    }

    private void ToggleFullscreen()
    {
        _fullscreen = !_fullscreen;
        if (_fullscreen)
        {
            _prevState = WindowState;
            _bar.Visible = false;
            FormBorderStyle = FormBorderStyle.None;
            WindowState = FormWindowState.Normal;
            WindowState = FormWindowState.Maximized;
        }
        else
        {
            FormBorderStyle = FormBorderStyle.Sizable;
            WindowState = _prevState;
            _bar.Visible = true;
        }
        _panel.Focus();
    }

    // ---- input (frame kind 3, little-endian) ----

    private void SendInput(byte[] payload)
    {
        if (!_closed) _conn.SendInput(payload);
    }

    private void Key(ushort vk, bool down)
    {
        var b = new byte[4];
        b[0] = 0x01;
        BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(1), vk);
        b[3] = (byte)(down ? 1 : 0);
        SendInput(b);
    }

    private void Tap(ushort vk) { Key(vk, true); Key(vk, false); _panel.Focus(); }

    private void Combo(params ushort[] vks)
    {
        foreach (var vk in vks) Key(vk, true);
        foreach (var vk in vks.Reverse()) Key(vk, false);
        _panel.Focus();
    }

    private void PasteText()
    {
        if (!Clipboard.ContainsText()) return;
        var text = Clipboard.GetText();
        if (text.Length > 4000) text = text[..4000];
        var bytes = Encoding.UTF8.GetBytes(text);
        var b = new byte[1 + bytes.Length];
        b[0] = 0x06;
        bytes.CopyTo(b, 1);
        SendInput(b);
        _panel.Focus();
    }

    private void UI(Action a)
    {
        if (IsDisposed || !IsHandleCreated) return;
        try { BeginInvoke(a); } catch (InvalidOperationException) { }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        _closed = true;
        _tick.Stop();
        try { _conn.SendJsonAsync(new JsonObject { ["type"] = "bye" }).Wait(300); } catch { }
        _conn.Dispose();
        _decoder.Dispose();
        _audio.Dispose();
        base.OnFormClosing(e);
    }
}

/// <summary>Draws the newest decoded frame (aspect-fit) and turns mouse/keyboard into input messages.</summary>
internal sealed class VideoPanel : Control
{
    private const int WM_KEYDOWN = 0x100, WM_KEYUP = 0x101, WM_SYSKEYDOWN = 0x104, WM_SYSKEYUP = 0x105;

    private readonly VideoDecoder _decoder;
    private readonly Action<byte[]> _send;
    private readonly HashSet<ushort> _keysDown = new();
    private Bitmap? _frame;
    private string? _message = "Connecting to the picture…";
    private int _pendingPaint;
    private long _lastMoveTicks;

    public event Action? ToggleFullscreen;

    public VideoPanel(VideoDecoder decoder, Action<byte[]> send)
    {
        _decoder = decoder;
        _send = send;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.Selectable, true);
        BackColor = Color.Black;
        TabStop = true;
        Cursor = Cursors.Cross;
    }

    public void ShowMessage(string text) { _message = text; Invalidate(); }

    /// <summary>Called from the decoder thread; coalesces into at most one pending paint.</summary>
    public void FrameArrived()
    {
        if (Interlocked.Exchange(ref _pendingPaint, 1) == 1 || !IsHandleCreated) return;
        try { BeginInvoke(new Action(TakeFrame)); } catch (InvalidOperationException) { }
    }

    private void TakeFrame()
    {
        Interlocked.Exchange(ref _pendingPaint, 0);
        var data = _decoder.TakeLatest();
        int w = _decoder.Width, h = _decoder.Height;
        if (data is null || w <= 0 || h <= 0 || data.Length != w * h * 4) return;

        if (_frame is null || _frame.Width != w || _frame.Height != h)
        {
            _frame?.Dispose();
            _frame = new Bitmap(w, h, PixelFormat.Format32bppRgb);
        }
        var bits = _frame.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
        try
        {
            if (bits.Stride == w * 4)
                System.Runtime.InteropServices.Marshal.Copy(data, 0, bits.Scan0, w * h * 4);
            else
                for (int y = 0; y < h; y++)
                    System.Runtime.InteropServices.Marshal.Copy(data, y * w * 4, bits.Scan0 + y * bits.Stride, w * 4);
        }
        finally { _frame.UnlockBits(bits); }
        _message = null;
        Invalidate();
    }

    private Rectangle VideoRect()
    {
        if (_frame is null) return ClientRectangle;
        var scale = Math.Min((double)ClientSize.Width / _frame.Width, (double)ClientSize.Height / _frame.Height);
        int w = (int)(_frame.Width * scale), h = (int)(_frame.Height * scale);
        return new Rectangle((ClientSize.Width - w) / 2, (ClientSize.Height - h) / 2, w, h);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(Color.Black);
        if (_frame is not null)
        {
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear;
            g.CompositingMode = System.Drawing.Drawing2D.CompositingMode.SourceCopy;
            g.DrawImage(_frame, VideoRect());
        }
        if (_message is not null)
        {
            using var font = new Font("Segoe UI", 14f);
            TextRenderer.DrawText(g, _message, font, ClientRectangle, Color.White,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.WordBreak);
        }
    }

    protected override void OnResize(EventArgs e) { base.OnResize(e); Invalidate(); }

    // ---- mouse ----

    private void SendAbs(Point p)
    {
        var r = VideoRect();
        if (r.Width <= 0 || r.Height <= 0) return;
        var x = Math.Clamp((p.X - r.X) / (double)r.Width, 0, 1);
        var y = Math.Clamp((p.Y - r.Y) / (double)r.Height, 0, 1);
        var b = new byte[5];
        b[0] = 0x03;
        BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(1), (ushort)(x * 65535));
        BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(3), (ushort)(y * 65535));
        _send(b);
    }

    private static byte? ButtonCode(MouseButtons b) => b switch
    {
        MouseButtons.Left => 0,
        MouseButtons.Right => 1,
        MouseButtons.Middle => 2,
        _ => null,
    };

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        // ~250 moves a second is plenty and keeps the link quiet.
        var now = Environment.TickCount64;
        if (now - _lastMoveTicks < 4) return;
        _lastMoveTicks = now;
        if (_frame is not null) SendAbs(e.Location);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        Focus();
        if (_frame is null || ButtonCode(e.Button) is not { } code) return;
        SendAbs(e.Location);
        _send(new byte[] { 0x04, code, 1 });
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (_frame is null || ButtonCode(e.Button) is not { } code) return;
        SendAbs(e.Location);
        _send(new byte[] { 0x04, code, 0 });
    }

    protected override void OnMouseWheel(MouseEventArgs e)
    {
        base.OnMouseWheel(e);
        var b = new byte[5];
        b[0] = 0x05;
        BinaryPrimitives.WriteInt16LittleEndian(b.AsSpan(1), 0);
        BinaryPrimitives.WriteInt16LittleEndian(b.AsSpan(3), (short)Math.Clamp(e.Delta, short.MinValue, short.MaxValue));
        _send(b);
    }

    // ---- keyboard ----

    protected override bool IsInputKey(Keys keyData) => true;

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        // Keep Tab, arrows, Alt combos etc. for the remote machine instead of WinForms navigation.
        if (msg.Msg is WM_KEYDOWN or WM_SYSKEYDOWN && (keyData & Keys.KeyCode) == Keys.F11)
        {
            ToggleFullscreen?.Invoke();
            return true;
        }
        return false;
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg is WM_KEYDOWN or WM_KEYUP or WM_SYSKEYDOWN or WM_SYSKEYUP)
        {
            var vk = (ushort)((long)m.WParam & 0xFFFF);
            bool down = m.Msg is WM_KEYDOWN or WM_SYSKEYDOWN;
            if (vk == (ushort)Keys.F11) { if (down) ToggleFullscreen?.Invoke(); return; }

            // Tell left/right modifiers apart using the extended-key bit.
            bool extended = (((long)m.LParam >> 24) & 1) == 1;
            vk = vk switch
            {
                0x10 => (ushort)((((long)m.LParam >> 16) & 0xFF) == 0x36 ? 0xA1 : 0xA0),
                0x11 => (ushort)(extended ? 0xA3 : 0xA2),
                0x12 => (ushort)(extended ? 0xA5 : 0xA4),
                _ => vk,
            };

            if (down) _keysDown.Add(vk); else _keysDown.Remove(vk);
            var b = new byte[4];
            b[0] = 0x01;
            BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(1), vk);
            b[3] = (byte)(down ? 1 : 0);
            _send(b);
            return; // swallow, so Alt doesn't open a menu and F10 doesn't steal focus
        }
        if (m.Msg is 0x102 or 0x106) return; // WM_CHAR / WM_SYSCHAR: the key messages already carried it
        base.WndProc(ref m);
    }

    protected override void OnLostFocus(EventArgs e)
    {
        base.OnLostFocus(e);
        // Release anything still held so keys don't stick on the remote machine.
        foreach (var vk in _keysDown.ToArray())
        {
            var b = new byte[4];
            b[0] = 0x01;
            BinaryPrimitives.WriteUInt16LittleEndian(b.AsSpan(1), vk);
            _send(b);
        }
        _keysDown.Clear();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) _frame?.Dispose();
        base.Dispose(disposing);
    }
}
