using RemoteDesk.Host.Core;

namespace RemoteDesk.Host.UI;

/// <summary>Lists paired devices; removing one revokes it and drops any live connection.</summary>
internal sealed class DevicesForm : Form
{
    private readonly DeviceStore _devices;
    private readonly HostServer _server;
    private readonly ListView _list = new()
    {
        Dock = DockStyle.Fill,
        View = View.Details,
        FullRowSelect = true,
        MultiSelect = false,
    };

    public DevicesForm(DeviceStore devices, HostServer server)
    {
        _devices = devices;
        _server = server;

        Text = "Paired devices — Remote Desk";
        Icon = TrayContext.LoadAppIcon();
        ClientSize = new Size(520, 300);
        StartPosition = FormStartPosition.CenterScreen;
        MinimizeBox = false;

        _list.Columns.Add("Device", 200);
        _list.Columns.Add("Paired", 140);
        _list.Columns.Add("Last connected", 160);

        var remove = new Button { Text = "Remove selected", Dock = DockStyle.Bottom, Height = 36 };
        remove.Click += (_, _) => RemoveSelected();

        Controls.Add(_list);
        Controls.Add(remove);

        _devices.Changed += OnChanged;
        Reload();
    }

    private void OnChanged()
    {
        if (IsHandleCreated) BeginInvoke(new Action(Reload));
    }

    private void Reload()
    {
        _list.Items.Clear();
        foreach (var d in _devices.All.OrderBy(d => d.Name))
        {
            var item = new ListViewItem(d.Name) { Tag = d.DeviceId };
            item.SubItems.Add(d.PairedAt.ToString("g"));
            item.SubItems.Add(d.LastSeen?.ToString("g") ?? "never");
            _list.Items.Add(item);
        }
    }

    private void RemoveSelected()
    {
        if (_list.SelectedItems.Count == 0) return;
        var item = _list.SelectedItems[0];
        var id = (string)item.Tag!;

        if (MessageBox.Show($"Remove \"{item.Text}\"? It will need to pair again to connect.",
                "Remove device", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

        _server.Disconnect(id);
        _devices.Remove(id);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        _devices.Changed -= OnChanged;
        base.OnFormClosed(e);
    }
}
