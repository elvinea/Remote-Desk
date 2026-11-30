namespace RemoteDesk.Viewer;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        ApplicationConfiguration.Initialize();
        Application.Run(new UI.MainForm());
    }

    public static Icon AppIcon
    {
        get
        {
            using var stream = typeof(Program).Assembly.GetManifestResourceStream("RemoteDesk.Viewer.app.ico");
            return stream is null ? SystemIcons.Application : new Icon(stream);
        }
    }
}
