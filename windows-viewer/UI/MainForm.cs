using System.Text.Json.Nodes;
using RemoteDesk.Viewer.Core;

namespace RemoteDesk.Viewer.UI;

/// <summary>Lists paired hosts and hosts found on the network; pair, connect, remove.</summary>
internal sealed class MainForm : Form
{
    private readonly HostStore _store = new();
    private readonly Discovery _discovery = new();
    private readonly ListView _list = new()
    {
        Dock = DockStyle.Fill,
        View = View.Details,
        FullRowSelect = true,
        MultiSelect = false,
        HideSelection = false,
    };
    private readonly Button _connect = new() { Text = "Connect", Width = 110, Height = 34 };
    private readonly Button _pair = new() { Text = "Pair…", Width = 110, Height = 34 };
    private readonly Button _remove = new() { Text = "Remove", Width = 110, Height = 34 };
    private readonly Label _hint = new()
    {
        Dock = DockStyle.Bottom,
        Height = 40,
        TextAlign = ContentAlignment.MiddleLeft,
        Padding = new Padding(8, 0, 0, 0),
        Text = "To pair: on the PC or box choose \"Pair new device\", then select it here and click Pair.",
    };

    public MainForm()
    {
        Text = "Remote Desk Viewer";
        Icon = Program.AppIcon;
        ClientSize = new Size(640, 380);
        StartPosition = FormStartPosition.CenterScreen;

        _list.Columns.Add("Host", 220);
        _list.Columns.Add("Type", 110);
        _list.Columns.Add("Status", 130);
        _list.Columns.Add("Address", 150);

        var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(6), FlowDirection = FlowDirection.LeftToRight };
        buttons.Controls.AddRange(new Control[] { _connect, _pair, _remove });

        Controls.Add(_list);
        Controls.Add(buttons);
        Controls.Add(_hint);

        _connect.Click += async (_, _) => await ConnectSelected();
        _pair.Click += async (_, _) => await PairSelected();
        _remove.Click += (_, _) => RemoveSelected();
        _list.DoubleClick += async (_, _) =>
        {
            if (Selected() is { } s && _store.Get(s.Id) is not null) await ConnectSelected();
            else await PairSelected();
        };
        _list.SelectedIndexChanged += (_, _) => UpdateButtons();

        _discovery.Changed += () => { if (IsHandleCreated) BeginInvoke(new Action(Reload)); };
        _discovery.Start();
        var refresh = new System.Windows.Forms.Timer { Interval = 5000 };
        refresh.Tick += (_, _) => Reload();
        refresh.Start();
        Reload();
    }

    private sealed record Row(string Id, string Name, string Kind, bool Paired, FoundHost? Found);

    private Row? Selected() => _list.SelectedItems.Count == 0 ? null : (Row)_list.SelectedItems[0].Tag!;

    private void Reload()
    {
        var selectedId = Selected()?.Id;
        var found = _discovery.Hosts.ToDictionary(h => h.Id);
        var rows = new List<Row>();
        foreach (var h in _store.All)
            rows.Add(new Row(h.Id, h.Name, h.Kind, true, found.GetValueOrDefault(h.Id)));
        foreach (var f in found.Values.Where(f => _store.Get(f.Id) is null))
            rows.Add(new Row(f.Id, f.Name, f.Kind, false, f));

        _list.BeginUpdate();
        _list.Items.Clear();
        foreach (var r in rows.OrderByDescending(r => r.Paired).ThenBy(r => r.Name))
        {
            var status = r.Paired ? (r.Found is null ? "Paired (not seen)" : "Paired · online") : "Found · not paired";
            var addr = r.Found is not null ? $"{r.Found.Address}:{r.Found.Port}" : (_store.Get(r.Id)?.LastAddress ?? "");
            var item = new ListViewItem(new[] { r.Name, r.Kind == "android" ? "Android box" : "Windows PC", status, addr }) { Tag = r };
            _list.Items.Add(item);
            if (r.Id == selectedId) item.Selected = true;
        }
        _list.EndUpdate();
        UpdateButtons();
    }

    private void UpdateButtons()
    {
        var s = Selected();
        _connect.Enabled = s is { Paired: true };
        _pair.Enabled = s is { Found: not null };
        _remove.Enabled = s is { Paired: true };
    }

    private async Task PairSelected()
    {
        if (Selected() is not { Found: { } f } row) return;
        using var dialog = new PairDialog(row.Name);
        if (dialog.ShowDialog(this) != DialogResult.OK) return;

        SetBusy(true);
        var conn = new HostConnection();
        try
        {
            await conn.ConnectAsync(f.Address, f.Port, null, f.Id, CancellationToken.None);
            var token = DeviceIdentity.NewToken();
            var reply = await conn.HandshakeAsync(new JsonObject
            {
                ["type"] = "pair",
                ["v"] = 2,
                ["code"] = dialog.Code,
                ["deviceId"] = DeviceIdentity.Id,
                ["deviceName"] = $"{Environment.MachineName} (PC viewer)",
                ["token"] = token,
            }, CancellationToken.None);

            if ((string?)reply["type"] != "pairOk" || (string?)reply["hostId"] != f.Id)
                throw new InvalidOperationException(HostConnection.DescribeError((string?)reply["reason"], row.Name));

            var host = new SavedHost(f.Id, (string?)reply["hostName"] ?? row.Name, (string?)reply["hostKind"] ?? f.Kind,
                conn.Fingerprint!, $"{f.Address}:{f.Port}", SavedHost.Protect(token));
            _store.Save(host);
            Reload();
            OpenSession(host, conn);
        }
        catch (Exception ex)
        {
            conn.Dispose();
            MessageBox.Show(this, ex.Message, "Pairing failed", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private async Task ConnectSelected()
    {
        if (Selected() is not { Paired: true } row || _store.Get(row.Id) is not { } host) return;

        var address = row.Found is not null ? $"{row.Found.Address}:{row.Found.Port}" : host.LastAddress;
        var colon = address?.LastIndexOf(':') ?? -1;
        if (address is null || colon < 0)
        {
            MessageBox.Show(this, $"Can't find {host.Name} on the network. Is Remote Desk running on it?", "Not found");
            return;
        }

        SetBusy(true);
        var conn = new HostConnection();
        try
        {
            await conn.ConnectAsync(address[..colon], int.Parse(address[(colon + 1)..]), host.Fingerprint, null, CancellationToken.None);
            var reply = await conn.HandshakeAsync(new JsonObject
            {
                ["type"] = "hello",
                ["v"] = 2,
                ["deviceId"] = DeviceIdentity.Id,
                ["token"] = host.Token,
            }, CancellationToken.None);
            if ((string?)reply["type"] != "welcome")
                throw new InvalidOperationException(HostConnection.DescribeError((string?)reply["reason"], host.Name));

            _store.UpdateAddress(host.Id, address);
            OpenSession(host, conn);
        }
        catch (Exception ex)
        {
            conn.Dispose();
            var msg = ex is System.Net.Sockets.SocketException or OperationCanceledException
                ? $"Couldn't reach {host.Name}. Is Remote Desk running on it, and are you on the same network?"
                : ex.Message;
            MessageBox.Show(this, msg, "Couldn't connect", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private void OpenSession(SavedHost host, HostConnection conn)
    {
        var session = new SessionForm(host, conn);
        session.Show();
    }

    private void RemoveSelected()
    {
        if (Selected() is not { Paired: true } row) return;
        if (MessageBox.Show(this, $"Remove {row.Name}? You'll need to pair again to connect.", "Remove host",
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
        _store.Remove(row.Id);
        Reload();
    }

    private void SetBusy(bool busy)
    {
        UseWaitCursor = busy;
        _connect.Enabled = _pair.Enabled = _remove.Enabled = !busy;
        if (!busy) UpdateButtons();
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        _discovery.Dispose();
        base.OnFormClosed(e);
    }
}

/// <summary>Asks for the 6-digit code shown on the host.</summary>
internal sealed class PairDialog : Form
{
    private readonly TextBox _code = new() { Width = 160, Font = new Font("Segoe UI", 18f), MaxLength = 7, TextAlign = HorizontalAlignment.Center };
    public string Code => new(_code.Text.Where(char.IsDigit).ToArray());

    public PairDialog(string hostName)
    {
        Text = "Pair with " + hostName;
        Icon = Program.AppIcon;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = MinimizeBox = false;
        StartPosition = FormStartPosition.CenterParent;
        ClientSize = new Size(360, 170);

        var label = new Label
        {
            Text = $"Enter the 6-digit code shown on {hostName}\n(under \"Pair new device\").",
            AutoSize = false, Width = 340, Height = 44, Left = 10, Top = 10,
        };
        _code.Left = 100; _code.Top = 60;
        var ok = new Button { Text = "Pair", DialogResult = DialogResult.OK, Left = 160, Top = 120, Width = 90, Height = 32 };
        var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, Left = 258, Top = 120, Width = 90, Height = 32 };
        Controls.AddRange(new Control[] { label, _code, ok, cancel });
        AcceptButton = ok;
        CancelButton = cancel;
        ok.Click += (_, _) =>
        {
            if (Code.Length != 6)
            {
                MessageBox.Show(this, "The code has 6 digits.", "Pair");
                DialogResult = DialogResult.None;
            }
        };
    }
}
