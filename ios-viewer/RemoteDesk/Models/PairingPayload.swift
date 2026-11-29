import Foundation

/// What the host's pairing QR code contains:
/// remotedesk://pair?v=1&id=…&name=…&kind=windows&fp=…&code=123456&addr=192.168.1.20:47800
struct PairingPayload {
    let hostId: String
    let hostName: String
    let kind: RemoteHost.Kind
    let fingerprint: String
    let code: String
    let address: String

    init?(string: String) {
        guard let comps = URLComponents(string: string),
              comps.scheme == "remotedesk", comps.host == "pair" else { return nil }

        var q: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            q[item.name] = item.value
        }

        guard let id = q["id"], !id.isEmpty,
              let fp = q["fp"], fp.count == 64,
              let code = q["code"], code.count == 6,
              let addr = q["addr"], addr.contains(":") else { return nil }

        hostId = id
        hostName = q["name"] ?? "PC"
        kind = RemoteHost.Kind(rawValue: q["kind"] ?? "windows") ?? .windows
        fingerprint = fp.lowercased()
        self.code = code
        address = addr
    }
}
