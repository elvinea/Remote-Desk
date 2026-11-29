import Foundation

/// A paired host (Windows PC or Android box).
struct RemoteHost: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case windows
        case android
    }

    var id: String               // host ID from pairing (start of its certificate fingerprint)
    var name: String             // friendly name, e.g. "JAMES-PC"
    var kind: Kind
    var certFingerprint: String  // pinned at pairing; every connection checks it
    var lastAddress: String?     // last known "ip:port", used if Bonjour can't find it

    var symbolName: String {
        switch kind {
        case .windows: return "desktopcomputer"
        case .android: return "tv"
        }
    }

    var kindLabel: String {
        kind == .windows ? "Windows PC" : "Android box"
    }
}

/// Stores paired hosts on the phone. The secret token for each host lives in the Keychain.
final class HostStore: ObservableObject {
    @Published private(set) var hosts: [RemoteHost] = []

    private let storageKey = "pairedHosts.v1"

    init() {
        load()
    }

    func add(_ host: RemoteHost) {
        hosts.removeAll { $0.id == host.id }
        hosts.append(host)
        save()
    }

    func updateAddress(hostId: String, address: String) {
        guard let i = hosts.firstIndex(where: { $0.id == hostId }), hosts[i].lastAddress != address else { return }
        hosts[i].lastAddress = address
        save()
    }

    func remove(at offsets: IndexSet) {
        for i in offsets {
            Keychain.deleteToken(for: hosts[i].id)
        }
        hosts.remove(atOffsets: offsets)
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([RemoteHost].self, from: data) else { return }
        hosts = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
