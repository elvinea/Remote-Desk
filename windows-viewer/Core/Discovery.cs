using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using Makaretu.Dns;

namespace RemoteDesk.Viewer.Core;

/// <summary>A host seen on the network via Bonjour.</summary>
internal sealed record FoundHost(string Id, string Name, string Kind, string Address, int Port, DateTime Seen);

/// <summary>Finds Remote Desk hosts (PCs and boxes) advertising _remotedesk._tcp on the home network.</summary>
internal sealed class Discovery : IDisposable
{
    private const string ServiceType = "_remotedesk._tcp";
    private MulticastService? _mdns;
    private ServiceDiscovery? _sd;
    private System.Threading.Timer? _timer;

    // instance name → partial info
    private readonly ConcurrentDictionary<string, Partial> _partials = new(StringComparer.OrdinalIgnoreCase);
    // target host name → IPv4
    private readonly ConcurrentDictionary<string, IPAddress> _addresses = new(StringComparer.OrdinalIgnoreCase);
    private readonly ConcurrentDictionary<string, FoundHost> _found = new();

    public event Action? Changed;

    public IReadOnlyList<FoundHost> Hosts =>
        _found.Values.Where(h => DateTime.Now - h.Seen < TimeSpan.FromMinutes(2)).OrderBy(h => h.Name).ToList();

    private sealed class Partial
    {
        public string? Target;
        public int Port;
        public Dictionary<string, string> Txt = new(StringComparer.OrdinalIgnoreCase);
    }

    public void Start()
    {
        try
        {
            _mdns = new MulticastService();
            _sd = new ServiceDiscovery(_mdns);
            _mdns.AnswerReceived += OnAnswer;
            _sd.ServiceInstanceDiscovered += (_, e) =>
            {
                _mdns.SendQuery(e.ServiceInstanceName, type: DnsType.SRV);
                _mdns.SendQuery(e.ServiceInstanceName, type: DnsType.TXT);
            };
            _mdns.Start();
            Query();
            _timer = new System.Threading.Timer(_ => Query(), null, TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(10));
        }
        catch (Exception ex)
        {
            Log.Error("Discovery failed to start", ex);
        }
    }

    private void Query()
    {
        try { _sd?.QueryServiceInstances(ServiceType); } catch (Exception ex) { Log.Warn($"Query: {ex.Message}"); }
    }

    private void OnAnswer(object? sender, MessageEventArgs e)
    {
        try
        {
            foreach (var rr in e.Message.Answers.Concat(e.Message.AdditionalRecords))
            {
                switch (rr)
                {
                    case SRVRecord srv when IsOurs(srv.Name):
                    {
                        var p = _partials.GetOrAdd(srv.Name.ToString(), _ => new Partial());
                        p.Target = srv.Target.ToString();
                        p.Port = srv.Port;
                        if (!_addresses.ContainsKey(p.Target)) _mdns?.SendQuery(srv.Target, type: DnsType.A);
                        break;
                    }
                    case TXTRecord txt when IsOurs(txt.Name):
                    {
                        var p = _partials.GetOrAdd(txt.Name.ToString(), _ => new Partial());
                        foreach (var s in txt.Strings)
                        {
                            var eq = s.IndexOf('=');
                            if (eq > 0) p.Txt[s[..eq]] = s[(eq + 1)..];
                        }
                        break;
                    }
                    case ARecord a when a.Address.AddressFamily == AddressFamily.InterNetwork:
                        _addresses[a.Name.ToString()] = a.Address;
                        break;
                }
            }
            Assemble();
        }
        catch (Exception ex)
        {
            Log.Warn($"Discovery answer: {ex.Message}");
        }
    }

    private static bool IsOurs(DomainName name) =>
        name.ToString().Contains(ServiceType, StringComparison.OrdinalIgnoreCase);

    private void Assemble()
    {
        var changed = false;
        foreach (var (instance, p) in _partials)
        {
            if (p.Target is null || p.Port == 0 || !p.Txt.TryGetValue("id", out var id)) continue;
            if (!_addresses.TryGetValue(p.Target, out var ip)) continue;
            var name = p.Txt.TryGetValue("name", out var n) ? n : instance.Split('.')[0];
            var kind = p.Txt.TryGetValue("kind", out var k) ? k : "windows";
            var host = new FoundHost(id, name, kind, ip.ToString(), p.Port, DateTime.Now);
            var isNew = !_found.TryGetValue(id, out var old) || old.Address != host.Address || old.Name != host.Name;
            _found[id] = host;
            changed |= isNew;
        }
        if (changed) Changed?.Invoke();
    }

    public void Dispose()
    {
        _timer?.Dispose();
        try { _sd?.Dispose(); } catch { }
        try { _mdns?.Stop(); } catch { }
    }
}
