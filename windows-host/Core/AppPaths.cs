namespace RemoteDesk.Host.Core;

internal static class AppPaths
{
    /// <summary>%AppData%\RemoteDesk — host identity and paired devices live here.</summary>
    public static string DataDir { get; } = CreateDataDir();

    public static string IdentityFile => Path.Combine(DataDir, "host-identity.bin");
    public static string DevicesFile => Path.Combine(DataDir, "devices.json");
    public static string LogFile => Path.Combine(DataDir, "host.log");

    private static string CreateDataDir()
    {
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "RemoteDesk");
        Directory.CreateDirectory(dir);
        return dir;
    }
}

internal static class Log
{
    private static readonly object Gate = new();

    public static void Info(string message) => Write("INFO", message);
    public static void Warn(string message) => Write("WARN", message);
    public static void Error(string message, Exception? ex = null) =>
        Write("ERROR", ex is null ? message : $"{message}: {ex.GetType().Name}: {ex.Message}");

    private static void Write(string level, string message)
    {
        try
        {
            lock (Gate)
            {
                // Keep the log small: start over past 1 MB.
                var file = new FileInfo(AppPaths.LogFile);
                if (file.Exists && file.Length > 1_000_000) file.Delete();
                File.AppendAllText(AppPaths.LogFile, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {level} {message}{Environment.NewLine}");
            }
        }
        catch
        {
            // Logging must never crash the host.
        }
    }
}
