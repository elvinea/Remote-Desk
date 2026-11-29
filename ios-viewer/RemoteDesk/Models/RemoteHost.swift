import Foundation

/// A paired host (Windows PC or Android box).
struct RemoteHost: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case windows
        case android
    }

    var id: String          // host ID from pairing (hash of its public key)
    var name: String        // friendly name, e.g. "James-PC"
    var kind: Kind
    var certFingerprint: String  // pinned at pairing
    var lastAddress: String?     // last known "ip:port"

    var symbolName: String {
        switch kind {
        case .windows: return "desktopcomputer"
        case .android: return "tv"
        }
    }
}

/// Stores paired hosts on the phone.
@MainActor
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

    func remove(at offsets: IndexSet) {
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
