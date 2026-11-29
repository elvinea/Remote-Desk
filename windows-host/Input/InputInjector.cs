using System.Buffers.Binary;
using System.Runtime.InteropServices;
using System.Text;
using RemoteDesk.Host.Core;
using RemoteDesk.Host.Video;

namespace RemoteDesk.Host.Input;

/// <summary>
/// Turns input messages from the phone into real keyboard and mouse events (Win32 SendInput).
/// Keys are sent as hardware scan codes so games that read raw input see them too.
/// Anything still held down is released when the device disconnects.
/// </summary>
internal sealed class InputInjector
{
    // Message types (frame kind 3), all little-endian.
    private const byte MsgKey = 0x01;        // u16 vk, u8 down
    private const byte MsgMouseRel = 0x02;   // i16 dx, i16 dy
    private const byte MsgMouseAbs = 0x03;   // u16 x, u16 y (0..65535 across the streamed screen)
    private const byte MsgButton = 0x04;     // u8 button (0 left, 1 right, 2 middle), u8 down
    private const byte MsgScroll = 0x05;     // i16 dx, i16 dy (120 = one notch)
    private const byte MsgText = 0x06;       // UTF-8 text
    private const byte MsgPad = 0x07;        // u8 index, u16 buttons, i16 lx, ly, rx, ry, u8 lt, rt

    private VirtualGamepad? _pad;
    private bool _padProblemReported;

    /// <summary>Called once if the controller can't be created (driver missing).</summary>
    public Action<string>? OnProblem { get; set; }

    private readonly HashSet<ushort> _keysDown = new();
    private readonly HashSet<byte> _buttonsDown = new();
    private readonly object _gate = new();

    /// <summary>Which monitor is being streamed (for absolute positioning).</summary>
    public Func<int> CurrentScreen { get; set; } = () => 0;

    public void Handle(ReadOnlySpan<byte> msg)
    {
        if (msg.IsEmpty) return;
        var p = msg[1..];
        try
        {
            switch (msg[0])
            {
                case MsgKey when p.Length >= 3:
                    Key(BinaryPrimitives.ReadUInt16LittleEndian(p), p[2] != 0);
                    break;
                case MsgMouseRel when p.Length >= 4:
                    MoveRelative(BinaryPrimitives.ReadInt16LittleEndian(p), BinaryPrimitives.ReadInt16LittleEndian(p[2..]));
                    break;
                case MsgMouseAbs when p.Length >= 4:
                    MoveAbsolute(BinaryPrimitives.ReadUInt16LittleEndian(p), BinaryPrimitives.ReadUInt16LittleEndian(p[2..]));
                    break;
                case MsgButton when p.Length >= 2:
                    Button(p[0], p[1] != 0);
                    break;
                case MsgScroll when p.Length >= 4:
                    Scroll(BinaryPrimitives.ReadInt16LittleEndian(p), BinaryPrimitives.ReadInt16LittleEndian(p[2..]));
                    break;
                case MsgText:
                    Text(Encoding.UTF8.GetString(p));
                    break;
                case MsgPad when p.Length >= 13:
                    Pad(p);
                    break;
            }
        }
        catch (Exception ex)
        {
            Log.Error("Input injection failed", ex);
        }
    }

    // MARK: controller

    private void Pad(ReadOnlySpan<byte> p)
    {
        _pad ??= new VirtualGamepad();
        var ok = _pad.Update(
            BinaryPrimitives.ReadUInt16LittleEndian(p[1..]),
            BinaryPrimitives.ReadInt16LittleEndian(p[3..]),
            BinaryPrimitives.ReadInt16LittleEndian(p[5..]),
            BinaryPrimitives.ReadInt16LittleEndian(p[7..]),
            BinaryPrimitives.ReadInt16LittleEndian(p[9..]),
            p[11], p[12]);
        if (!ok && !_padProblemReported && _pad.Problem is { } problem)
        {
            _padProblemReported = true;
            OnProblem?.Invoke(problem);
        }
    }

    // MARK: keyboard

    private void Key(ushort vk, bool down)
    {
        lock (_gate)
        {
            if (down) _keysDown.Add(vk); else _keysDown.Remove(vk);
        }
        Send(KeyInput(vk, down));
    }

    private static INPUT KeyInput(ushort vk, bool down)
    {
        var scanEx = MapVirtualKey(vk, MAPVK_VK_TO_VSC_EX);
        var scan = (ushort)(scanEx & 0xFF);
        var extended = (scanEx & 0xFF00) == 0xE000 || ExtendedKeys.Contains(vk);

        var ki = new KEYBDINPUT();
        if (scan != 0)
        {
            ki.wScan = scan;
            ki.dwFlags = KEYEVENTF_SCANCODE;
        }
        else
        {
            ki.wVk = vk; // e.g. media keys with no scan code
        }
        if (extended) ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
        if (!down) ki.dwFlags |= KEYEVENTF_KEYUP;

        return new INPUT { type = INPUT_KEYBOARD, U = new InputUnion { ki = ki } };
    }

    private static readonly HashSet<ushort> ExtendedKeys = new()
    {
        0x21, 0x22, 0x23, 0x24, // PgUp, PgDn, End, Home
        0x25, 0x26, 0x27, 0x28, // arrows
        0x2D, 0x2E,             // Insert, Delete
        0x5B, 0x5C, 0x5D,       // Win L/R, Menu
        0x6F, 0x90,             // Numpad /, NumLock
        0xA3, 0xA5,             // Right Ctrl, Right Alt
    };

    private static void Text(string text)
    {
        var inputs = new List<INPUT>(text.Length * 2);
        foreach (var ch in text)
        {
            if (ch == '\r') continue;
            foreach (var up in new[] { false, true })
            {
                inputs.Add(new INPUT
                {
                    type = INPUT_KEYBOARD,
                    U = new InputUnion
                    {
                        ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE | (up ? KEYEVENTF_KEYUP : 0) },
                    },
                });
            }
        }
        if (inputs.Count > 0) Send(inputs.ToArray());
    }

    // MARK: mouse

    private static void MoveRelative(short dx, short dy) =>
        Send(Mouse(dx, dy, MOUSEEVENTF_MOVE));

    private void MoveAbsolute(ushort x, ushort y)
    {
        var screens = ScreenList.All;
        var index = CurrentScreen();
        var b = index >= 0 && index < screens.Count ? screens[index].Bounds : Screen.PrimaryScreen!.Bounds;
        var vs = SystemInformation.VirtualScreen;

        var px = b.X + x / 65535.0 * (b.Width - 1);
        var py = b.Y + y / 65535.0 * (b.Height - 1);
        var nx = (int)Math.Round((px - vs.X) * 65535.0 / Math.Max(1, vs.Width - 1));
        var ny = (int)Math.Round((py - vs.Y) * 65535.0 / Math.Max(1, vs.Height - 1));

        Send(Mouse(nx, ny, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK));
    }

    private void Button(byte button, bool down)
    {
        uint flag = (button, down) switch
        {
            (0, true) => MOUSEEVENTF_LEFTDOWN,
            (0, false) => MOUSEEVENTF_LEFTUP,
            (1, true) => MOUSEEVENTF_RIGHTDOWN,
            (1, false) => MOUSEEVENTF_RIGHTUP,
            (2, true) => MOUSEEVENTF_MIDDLEDOWN,
            (2, false) => MOUSEEVENTF_MIDDLEUP,
            _ => 0,
        };
        if (flag == 0) return;
        lock (_gate)
        {
            if (down) _buttonsDown.Add(button); else _buttonsDown.Remove(button);
        }
        Send(Mouse(0, 0, flag));
    }

    private static void Scroll(short dx, short dy)
    {
        if (dy != 0) Send(Mouse(0, 0, MOUSEEVENTF_WHEEL, unchecked((uint)(int)dy)));
        if (dx != 0) Send(Mouse(0, 0, MOUSEEVENTF_HWHEEL, unchecked((uint)(int)dx)));
    }

    private static INPUT Mouse(int dx, int dy, uint flags, uint data = 0) => new()
    {
        type = INPUT_MOUSE,
        U = new InputUnion { mi = new MOUSEINPUT { dx = dx, dy = dy, mouseData = data, dwFlags = flags } },
    };

    /// <summary>Lets go of every key and button the phone left held down.</summary>
    public void ReleaseAll()
    {
        ushort[] keys;
        byte[] buttons;
        lock (_gate)
        {
            keys = _keysDown.ToArray();
            buttons = _buttonsDown.ToArray();
            _keysDown.Clear();
            _buttonsDown.Clear();
        }
        foreach (var k in keys) Send(KeyInput(k, false));
        foreach (var b in buttons)
        {
            uint flag = b switch { 0 => MOUSEEVENTF_LEFTUP, 1 => MOUSEEVENTF_RIGHTUP, _ => MOUSEEVENTF_MIDDLEUP };
            Send(Mouse(0, 0, flag));
        }
        _pad?.Dispose(); // unplugs the virtual controller
        _pad = null;
    }

    // MARK: Win32

    private static void Send(params INPUT[] inputs)
    {
        var sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
        if (sent != inputs.Length)
            Log.Warn($"SendInput blocked ({Marshal.GetLastWin32Error()}). Is an admin window in front? Run the host as administrator to control those.");
    }

    private const uint INPUT_MOUSE = 0;
    private const uint INPUT_KEYBOARD = 1;

    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    private const uint KEYEVENTF_KEYUP = 0x0002;
    private const uint KEYEVENTF_UNICODE = 0x0004;
    private const uint KEYEVENTF_SCANCODE = 0x0008;
    private const uint MAPVK_VK_TO_VSC_EX = 4;

    private const uint MOUSEEVENTF_MOVE = 0x0001;
    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    private const uint MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    private const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    private const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    private const uint MOUSEEVENTF_WHEEL = 0x0800;
    private const uint MOUSEEVENTF_HWHEEL = 0x1000;
    private const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
    private const uint MOUSEEVENTF_ABSOLUTE = 0x8000;

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT
    {
        public uint type;
        public InputUnion U;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKey(uint uCode, uint uMapType);
}
