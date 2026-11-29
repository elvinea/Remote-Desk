namespace RemoteDesk.Host;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // Only one copy of the host may run at a time.
        using var mutex = new Mutex(initiallyOwned: true, @"Local\RemoteDesk.Host", out bool isFirst);
        if (!isFirst)
        {
            MessageBox.Show("Remote Desk Host is already running (check the system tray).",
                "Remote Desk", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }

        ApplicationConfiguration.Initialize();
        Application.Run(new TrayContext());
    }
}
