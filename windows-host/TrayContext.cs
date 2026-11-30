using System.Net.Sockets;
using Microsoft.Win32;
using RemoteDesk.Host.Core;
using RemoteDesk.Host.UI;

namespace RemoteDesk.Host;

/// <summary>
/// The host lives in the system tray: pairing, paired devices, connection status.
/// </summary>
internal sealed class TrayContext : ApplicationContext
{
    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "RemoteDeskHost";

    private readonly NotifyIcon _tray;
    private readonly ToolStripMenuItem _status;
    private readonly ToolStripMenuItem _disconnect;
    private readonly ToolStripMenuItem _startWithWindows;
    private readonly SynchronizationContext _ui;
    private readonly string _version;

    private readonly HostIdentity _identity;
    private readonly DeviceStore _devices;
    private readonly HostServer _server;
    private readonly Discovery _discovery = new();

    private PairForm? _pairForm;
    private DevicesForm? _devicesForm;

    public TrayContext()
    {
        _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        _version = typeof(TrayContext).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";

        _identity = HostIdentity.LoadOrCreate();
        _devices = new DeviceStore();
        _server = new HostServer(_identity, _devices);

        _status = new ToolStripMenuItem { Enabled = false };
        var pair = new ToolStripMenuItem("Pair new device…");
        pair.Click += (_, _) => ShowPairForm();
        var devices = new ToolStripMenuItem("Paired devices…");
        devices.Click += (_, _) => ShowDevicesForm();
        _disconnect = new ToolStripMenuItem("Disconnect all");
        _disconnect.Click += (_, _) => _server.DisconnectAll();

        _startWithWindows = new ToolStripMenuItem("Start with Windows")
        {
            CheckOnClick = true,
            Checked = IsStartWithWindowsOn(),
        };
        _startWithWindows.CheckedChanged += (_, _) => SetStartWithWindows(_startWithWindows.Checked);

        var capture = new ToolStripMenuItem("Capture method");
        foreach (var (id, label) in RemoteDesk.Host.Video.CaptureSettings.Methods)
        {
            var item = new ToolStripMenuItem(label) { Checked = RemoteDesk.Host.Video.CaptureSettings.Current == id, Tag = id };
            item.Click += (_, _) =>
            {
                RemoteDesk.Host.Video.CaptureSettings.Current = id;
                foreach (ToolStripMenuItem other in capture.DropDownItems) other.Checked = (string)other.Tag! == id;
                _tray.ShowBalloonTip(3000, "Remote Desk", "Capture method changed. It takes effect when the iPhone next starts the screen (or tap the screen button).", ToolTipIcon.Info);
            };
            capture.DropDownItems.Add(item);
        }

        var openLog = new ToolStripMenuItem("Open log folder");
        openLog.Click += (_, _) => System.Diagnostics.Process.Start("explorer.exe", AppPaths.DataDir);

        var exit = new ToolStripMenuItem("Exit");
        exit.Click += (_, _) => ExitThread();

        var menu = new ContextMenuStrip();
        menu.Items.AddRange(new ToolStripItem[]
        {
            _status,
            new ToolStripSeparator(),
            pair,
            devices,
            _disconnect,
            new ToolStripSeparator(),
            _startWithWindows,
            capture,
            openLog,
            exit,
        });

        _tray = new NotifyIcon
        {
            Icon = LoadAppIcon(),
            Text = "Remote Desk Host",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _tray.DoubleClick += (_, _) => ShowPairForm();

        _server.SessionsChanged += () => _ui.Post(_ => UpdateStatus(), null);
        _server.DeviceConnected += name => _ui.Post(_ =>
            _tray.ShowBalloonTip(3000, "Remote Desk", $"{name} connected.", ToolTipIcon.Info), null);

        StartServer();
        UpdateStatus();
    }

    private void StartServer()
    {
        try
        {
            _server.Start();
            _discovery.Start(_identity, _server.Port);
            _tray.ShowBalloonTip(3000, "Remote Desk Host", "Running in the system tray.", ToolTipIcon.Info);
        }
        catch (SocketException ex)
        {
            Log.Error("Could not start server", ex);
            MessageBox.Show(
                $"Remote Desk couldn't start listening on port {Protocol.DefaultPort}.\n\n{ex.Message}\n\nIs another copy running?",
                "Remote Desk", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    private void UpdateStatus()
    {
        var connected = _server.ConnectedDeviceNames;
        _status.Text = connected.Count == 0
            ? $"Remote Desk {_version} — waiting for devices"
            : $"Connected: {string.Join(", ", connected)}";
        _disconnect.Enabled = connected.Count > 0;
        var tip = connected.Count == 0 ? "Remote Desk Host" : $"Remote Desk — {connected.Count} connected";
        _tray.Text = tip.Length > 63 ? tip[..63] : tip; // NotifyIcon text limit
    }

    private void ShowPairForm()
    {
        if (_pairForm is { IsDisposed: false })
        {
            _pairForm.Activate();
            return;
        }
        _pairForm = new PairForm(_server, _identity);
        _pairForm.Show();
    }

    private void ShowDevicesForm()
    {
        if (_devicesForm is { IsDisposed: false })
        {
            _devicesForm.Activate();
            return;
        }
        _devicesForm = new DevicesForm(_devices, _server);
        _devicesForm.Show();
    }

    internal static Icon LoadAppIcon()
    {
        using var stream = typeof(TrayContext).Assembly.GetManifestResourceStream("RemoteDesk.Host.app.ico");
        return stream is null ? SystemIcons.Application : new Icon(stream, SystemInformation.SmallIconSize);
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
        _pairForm?.Close();
        _devicesForm?.Close();
        _discovery.Dispose();
        _server.Dispose();
        _tray.Visible = false;
        _tray.Dispose();
        base.ExitThreadCore();
    }
}
