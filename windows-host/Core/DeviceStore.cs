using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace RemoteDesk.Host.Core;

internal sealed record PairedDevice(string DeviceId, string Name, string TokenHash, DateTime PairedAt, DateTime? LastSeen);

/// <summary>
/// Paired devices. Only a hash of each device's secret token is stored,
/// so reading this file doesn't let anyone connect.
/// </summary>
internal sealed class DeviceStore
{
    private readonly object _gate = new();
    private List<PairedDevice> _devices = new();

    public event Action? Changed;

    public DeviceStore()
    {
        try
        {
            if (File.Exists(AppPaths.DevicesFile))
                _devices = JsonSerializer.Deserialize<List<PairedDevice>>(File.ReadAllText(AppPaths.DevicesFile)) ?? new();
        }
        catch (Exception ex)
        {
            Log.Error("Could not read devices.json", ex);
        }
    }

    public IReadOnlyList<PairedDevice> All
    {
        get { lock (_gate) return _devices.ToList(); }
    }

    public void Add(string deviceId, string name, string token)
    {
        lock (_gate)
        {
            _devices.RemoveAll(d => d.DeviceId == deviceId);
            _devices.Add(new PairedDevice(deviceId, name, Hash(token), DateTime.Now, null));
            Save();
        }
        Changed?.Invoke();
    }

    public void Remove(string deviceId)
    {
        lock (_gate)
        {
            _devices.RemoveAll(d => d.DeviceId == deviceId);
            Save();
        }
        Changed?.Invoke();
    }

    /// <summary>Checks a device's token in constant time. Returns the device if valid.</summary>
    public PairedDevice? Verify(string deviceId, string token)
    {
        lock (_gate)
        {
            var device = _devices.FirstOrDefault(d => d.DeviceId == deviceId);
            if (device is null) return null;

            var expected = Convert.FromHexString(device.TokenHash);
            var actual = Convert.FromHexString(Hash(token));
            if (!CryptographicOperations.FixedTimeEquals(expected, actual)) return null;

            var updated = device with { LastSeen = DateTime.Now };
            _devices[_devices.IndexOf(device)] = updated;
            Save();
            return updated;
        }
    }

    private static string Hash(string token) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token)));

    private void Save()
    {
        try
        {
            File.WriteAllText(AppPaths.DevicesFile,
                JsonSerializer.Serialize(_devices, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch (Exception ex)
        {
            Log.Error("Could not save devices.json", ex);
        }
    }
}
