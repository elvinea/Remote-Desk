using Nefarius.ViGEm.Client;
using Nefarius.ViGEm.Client.Targets;
using Nefarius.ViGEm.Client.Targets.Xbox360;
using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.Input;

/// <summary>
/// A virtual Xbox 360 controller (via the ViGEmBus driver) fed by the phone's controller.
/// Games see it as a normal wired Xbox pad.
/// </summary>
internal sealed class VirtualGamepad : IDisposable
{
    private static ViGEmClient? _client;
    private static readonly object ClientGate = new();

    private IXbox360Controller? _pad;
    private bool _failed;

    /// <summary>Set when the driver isn't installed, so the phone can be told once.</summary>
    public string? Problem { get; private set; }

    // XInput button bits, in the order the phone sends them.
    private static readonly (ushort Bit, Xbox360Button Button)[] Buttons =
    {
        (0x0001, Xbox360Button.Up), (0x0002, Xbox360Button.Down), (0x0004, Xbox360Button.Left), (0x0008, Xbox360Button.Right),
        (0x0010, Xbox360Button.Start), (0x0020, Xbox360Button.Back),
        (0x0040, Xbox360Button.LeftThumb), (0x0080, Xbox360Button.RightThumb),
        (0x0100, Xbox360Button.LeftShoulder), (0x0200, Xbox360Button.RightShoulder),
        (0x0400, Xbox360Button.Guide),
        (0x1000, Xbox360Button.A), (0x2000, Xbox360Button.B), (0x4000, Xbox360Button.X), (0x8000, Xbox360Button.Y),
    };

    /// <returns>false if the virtual controller isn't available.</returns>
    public bool Update(ushort buttons, short lx, short ly, short rx, short ry, byte lt, byte rt)
    {
        if (!EnsureConnected()) return false;
        var pad = _pad!;

        foreach (var (bit, button) in Buttons)
            pad.SetButtonState(button, (buttons & bit) != 0);

        pad.SetAxisValue(Xbox360Axis.LeftThumbX, lx);
        pad.SetAxisValue(Xbox360Axis.LeftThumbY, ly);
        pad.SetAxisValue(Xbox360Axis.RightThumbX, rx);
        pad.SetAxisValue(Xbox360Axis.RightThumbY, ry);
        pad.SetSliderValue(Xbox360Slider.LeftTrigger, lt);
        pad.SetSliderValue(Xbox360Slider.RightTrigger, rt);
        pad.SubmitReport();
        return true;
    }

    private bool EnsureConnected()
    {
        if (_pad is not null) return true;
        if (_failed) return false;

        try
        {
            lock (ClientGate) _client ??= new ViGEmClient();
            var pad = _client.CreateXbox360Controller();
            pad.AutoSubmitReport = false;
            pad.Connect();
            _pad = pad;
            Log.Info("Virtual Xbox controller connected");
            return true;
        }
        catch (Exception ex)
        {
            _failed = true;
            Problem = "Controller support needs the free ViGEmBus driver on the PC. Install it from github.com/nefarius/ViGEmBus/releases, then reconnect.";
            Log.Error("Virtual controller unavailable (is ViGEmBus installed?)", ex);
            return false;
        }
    }

    public void Dispose()
    {
        try
        {
            _pad?.Disconnect();
        }
        catch { }
        _pad = null;
    }
}
