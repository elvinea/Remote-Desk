using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using Makaretu.Dns;

namespace RemoteDesk.Host.Core;

/// <summary>Advertises the host on the home network so the iPhone can find it (Bonjour / mDNS).</summary>
internal sealed class Discovery : IDisposable
{
    private ServiceDiscovery? _sd;
    private ServiceProfile? _profile;

    public void Start(HostIdentity identity, int port)
    {
        try
        {
            _sd = new ServiceDiscovery();
            _profile = new ServiceProfile(SafeInstanceName(identity.HostName), Protocol.BonjourType, (ushort)port);
            _profile.AddProperty("id", identity.HostId);
            _profile.AddProperty("name", identity.HostName);
            _profile.AddProperty("kind", "windows");
            _profile.AddProperty("v", Protocol.Version.ToString());
            _sd.Advertise(_profile);
            Log.Info("Bonjour advertising started");
        }
        catch (Exception ex)
        {
            // Not fatal: the iPhone falls back to the last known address.
            Log.Error("Bonjour advertising failed", ex);
        }
    }

    /// <summary>Best guess at the PC's home-network IPv4 address, for the pairing QR code.</summary>
    public static IPAddress? LanAddress()
    {
        var candidates = NetworkInterface.GetAllNetworkInterfaces()
            .Where(n => n.OperationalStatus == OperationalStatus.Up
                        && n.NetworkInterfaceType is not (NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel))
            .Select(n => n.GetIPProperties())
            .Where(p => p.GatewayAddresses.Any(g => g.Address.AddressFamily == AddressFamily.InterNetwork
                                                    && !g.Address.Equals(IPAddress.Any)))
            .SelectMany(p => p.UnicastAddresses)
            .Select(u => u.Address)
            .Where(a => a.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a))
            .ToList();

        return candidates.FirstOrDefault(IsPrivate) ?? candidates.FirstOrDefault();
    }

    private static bool IsPrivate(IPAddress a)
    {
        var b = a.GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168);
    }

    private static string SafeInstanceName(string name) =>
        new string(name.Where(c => char.IsLetterOrDigit(c) || c == '-').ToArray()) is { Length: > 0 } s ? s : "RemoteDesk";

    public void Dispose()
    {
        try
        {
            if (_sd is not null && _profile is not null) _sd.Unadvertise(_profile);
            _sd?.Dispose();
        }
        catch { }
    }
}
