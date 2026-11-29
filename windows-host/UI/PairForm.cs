using QRCoder;
using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.UI;

/// <summary>Shows the pairing QR code with a countdown. Closing it cancels pairing.</summary>
internal sealed class PairForm : Form
{
    private readonly HostServer _server;
    private readonly HostIdentity _identity;
    private readonly PictureBox _qr = new() { SizeMode = PictureBoxSizeMode.Zoom, Dock = DockStyle.Fill };
    private readonly Label _code = new() { Dock = DockStyle.Top, Height = 44, TextAlign = ContentAlignment.MiddleCenter, Font = new Font("Segoe UI", 20f, FontStyle.Bold) };
    private readonly Label _status = new() { Dock = DockStyle.Bottom, Height = 56, TextAlign = ContentAlignment.MiddleCenter, Font = new Font("Segoe UI", 10f) };
    private readonly Button _newCode = new() { Text = "New code", Dock = DockStyle.Bottom, Height = 36, Visible = false };
    private readonly System.Windows.Forms.Timer _timer = new() { Interval = 500 };
    private PairingSession? _session;
    private string? _pairedName;

    public PairForm(HostServer server, HostIdentity identity)
    {
        _server = server;
        _identity = identity;

        Text = "Pair a device — Remote Desk";
        Icon = TrayContext.LoadAppIcon();
        ClientSize = new Size(380, 500);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        TopMost = true;
        BackColor = Color.White;

        var hint = new Label
        {
            Text = "On your iPhone: Remote Desk → Hosts → scan button",
            Dock = DockStyle.Top,
            Height = 36,
            TextAlign = ContentAlignment.MiddleCenter,
            Font = new Font("Segoe UI", 10f),
        };

        Controls.Add(_qr);
        Controls.Add(_code);
        Controls.Add(hint);
        Controls.Add(_newCode);
        Controls.Add(_status);

        _newCode.Click += (_, _) => StartSession();
        _server.DevicePaired += OnDevicePaired;
        _timer.Tick += (_, _) => UpdateStatus();

        StartSession();
        _timer.Start();
    }

    private void StartSession()
    {
        _session?.Cancel();
        _session = new PairingSession();
        _server.Pairing = _session;
        _pairedName = null;

        var addr = Discovery.LanAddress();
        if (addr is null)
        {
            _status.Text = "Couldn't find this PC's network address.\nIs it connected to your home network?";
            _qr.Image = null;
            _code.Text = "";
            return;
        }

        var url = "remotedesk://pair"
                  + "?v=" + Protocol.Version
                  + "&id=" + _identity.HostId
                  + "&name=" + Uri.EscapeDataString(_identity.HostName)
                  + "&kind=windows"
                  + "&fp=" + _identity.Fingerprint
                  + "&code=" + _session.Code
                  + "&addr=" + addr + ":" + _server.Port;

        using var generator = new QRCodeGenerator();
        using var data = generator.CreateQrCode(url, QRCodeGenerator.ECCLevel.M);
        var png = new PngByteQRCode(data).GetGraphic(10);
        _qr.Image?.Dispose();
        _qr.Image = Image.FromStream(new MemoryStream(png));

        _code.Text = $"{_session.Code[..3]} {_session.Code[3..]}";
        _newCode.Visible = false;
        UpdateStatus();
    }

    private void OnDevicePaired(string name)
    {
        // Raised on a network thread.
        if (IsHandleCreated) BeginInvoke(new Action(() => _pairedName = name));
    }

    private void UpdateStatus()
    {
        if (_session is null) return;

        if (_pairedName is not null)
        {
            _status.Text = $"Paired with {_pairedName}. You can close this window.";
            _status.ForeColor = Color.ForestGreen;
            _timer.Stop();
            return;
        }

        if (_session.IsActive)
        {
            var left = _session.ExpiresAt - DateTime.Now;
            _status.Text = $"Waiting for your iPhone… code expires in {left.Minutes}:{left.Seconds:D2}";
            _status.ForeColor = Color.Black;
        }
        else
        {
            _status.Text = _session.IsCancelled && DateTime.Now < _session.ExpiresAt
                ? "Too many wrong attempts — pairing stopped."
                : "Code expired.";
            _status.ForeColor = Color.Firebrick;
            _qr.Image?.Dispose();
            _qr.Image = null;
            _code.Text = "";
            _newCode.Visible = true;
        }
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        _timer.Stop();
        _server.DevicePaired -= OnDevicePaired;
        _session?.Cancel();
        if (ReferenceEquals(_server.Pairing, _session)) _server.Pairing = null;
        _qr.Image?.Dispose();
        base.OnFormClosed(e);
    }
}
