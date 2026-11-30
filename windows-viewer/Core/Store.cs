using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace RemoteDesk.Viewer.Core;

internal static class Paths
{
    public static string DataDir { get; } = Create();
    private static string Create()
    {
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "RemoteDeskViewer");
        Directory.CreateDirectory(dir);
        return dir;
    }
    public static string HostsFile => Path.Combine(DataDir, "hosts.json");
    public static string DeviceFile => Path.Combine(DataDir, "device-id.txt");
    public static string LogFile => Path.Combine(DataDir, "viewer.log");
}

internal static class Log
{
    private static readonly object Gate = new();
    public static void Info(string m) => Write("INFO", m);
    public static void Warn(string m) => Write("WARN", m);
    public static void Error(string m, Exception? ex = null) => Write("ERROR", ex is null ? m : $"{m}: {ex.GetType().Name}: {ex.Message}");
    private static void Write(string level, string m)
    {
        try
        {
            lock (Gate)
            {
                var f = new FileInfo(Paths.LogFile);
                if (f.Exists && f.Length > 1_000_000) f.Delete();
                File.AppendAllText(Paths.LogFile, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {level} {m}{Environment.NewLine}");
            }
        }
        catch { }
    }
}

/// <summary>A host this PC has paired with. The secret token is DPAPI-encrypted to your Windows account.</summary>
internal sealed record SavedHost(string Id, string Name, string Kind, string Fingerprint, string? LastAddress, string ProtectedToken)
{
    public string Token => Encoding.UTF8.GetString(
        ProtectedData.Unprotect(Convert.FromBase64String(ProtectedToken), null, DataProtectionScope.CurrentUser));

    public static string Protect(string token) => Convert.ToBase64String(
        ProtectedData.Protect(Encoding.UTF8.GetBytes(token), null, DataProtectionScope.CurrentUser));
}

internal sealed class HostStore
{
    private readonly object _gate = new();
    private List<SavedHost> _hosts = new();

    public HostStore()
    {
        try
        {
            if (File.Exists(Paths.HostsFile))
                _hosts = JsonSerializer.Deserialize<List<SavedHost>>(File.ReadAllText(Paths.HostsFile)) ?? new();
        }
        catch (Exception ex) { Log.Error("Reading hosts.json", ex); }
    }

    public IReadOnlyList<SavedHost> All { get { lock (_gate) return _hosts.ToList(); } }

    public SavedHost? Get(string id) { lock (_gate) return _hosts.FirstOrDefault(h => h.Id == id); }

    public void Save(SavedHost host)
    {
        lock (_gate)
        {
            _hosts.RemoveAll(h => h.Id == host.Id);
            _hosts.Add(host);
            Write();
        }
    }

    public void UpdateAddress(string id, string address)
    {
        lock (_gate)
        {
            var i = _hosts.FindIndex(h => h.Id == id);
            if (i < 0 || _hosts[i].LastAddress == address) return;
            _hosts[i] = _hosts[i] with { LastAddress = address };
            Write();
        }
    }

    public void Remove(string id)
    {
        lock (_gate)
        {
            _hosts.RemoveAll(h => h.Id == id);
            Write();
        }
    }

    private void Write()
    {
        try { File.WriteAllText(Paths.HostsFile, JsonSerializer.Serialize(_hosts, new JsonSerializerOptions { WriteIndented = true })); }
        catch (Exception ex) { Log.Error("Writing hosts.json", ex); }
    }
}

internal static class DeviceIdentity
{
    public static string Id
    {
        get
        {
            if (File.Exists(Paths.DeviceFile)) return File.ReadAllText(Paths.DeviceFile).Trim();
            var id = Guid.NewGuid().ToString().ToUpperInvariant();
            File.WriteAllText(Paths.DeviceFile, id);
            return id;
        }
    }

    /// <summary>32 random bytes, base64url.</summary>
    public static string NewToken() =>
        Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)).Replace('+', '-').Replace('/', '_').TrimEnd('=');
}
