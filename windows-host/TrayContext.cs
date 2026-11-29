using Microsoft.Win32;

namespace RemoteDesk.Host;

/// <summary>
/// The host lives in the system tray. Phase 1: menu skeleton only.
/// Later phases hang pairing, streaming and connection status off this.
/// </summary>
internal sealed class TrayContext : ApplicationContext
{
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "RemoteDeskHost";

    private readonly NotifyIcon _tray;
    private readonly ToolStripMenuItem _startWithWindows;

    public TrayContext()
    {
        var version = typeof(TrayContext).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";

        var status = new ToolStripMenuItem($"Remote Desk {version} — waiting for devices") { Enabled = false };
        var pair = new ToolStripMenuItem("Pair new device… (Phase 2)") { Enabled = false };
        var devices = new ToolStripMenuItem("Paired devices… (Phase 2)") { Enabled = false };
        var disconnect = new ToolStripMenuItem("Disconnect all") { Enabled = false };

        _startWithWindows = new ToolStripMenuItem("Start with Windows")
        {
            CheckOnClick = true,
            Checked = IsStartWithWindowsOn(),
        };
        _startWithWindows.CheckedChanged += (_, _) => SetStartWithWindows(_startWithWindows.Checked);

        var exit = new ToolStripMenuItem("Exit");
        exit.Click += (_, _) => ExitThread();

        var menu = new ContextMenuStrip();
        menu.Items.AddRange(new ToolStripItem[]
        {
            status,
            new ToolStripSeparator(),
            pair,
            devices,
            disconnect,
            new ToolStripSeparator(),
            _startWithWindows,
            exit,
        });

        _tray = new NotifyIcon
        {
            Icon = SystemIcons.Application,
            Text = "Remote Desk Host",
            ContextMenuStrip = menu,
            Visible = true,
        };

        _tray.ShowBalloonTip(3000, "Remote Desk Host", "Running in the system tray.", ToolTipIcon.Info);
    }

    private static bool IsStartWithWindowsOn()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKeyPath, writable: false);
        return key?.GetValue(RunValueName) is string;
    }

    private static void SetStartWithWindows(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKeyPath, writable: true);
        if (on && Environment.ProcessPath is { } exe)
            key.SetValue(RunValueName, $"\"{exe}\"");
        else
            key.DeleteValue(RunValueName, throwOnMissingValue: false);
    }

    protected override void ExitThreadCore()
    {
        _tray.Visible = false;
        _tray.Dispose();
        base.ExitThreadCore();
    }
}
