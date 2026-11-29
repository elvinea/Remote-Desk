import Foundation
import Network

/// Finds a paired host on the home network via Bonjour, matching its host ID.
enum HostLocator {
    static let serviceType = "_remotedesk._tcp"

    /// Calls back on the main queue with the host's endpoint, or nil after `timeout`.
    static func find(hostId: String, timeout: TimeInterval, completion: @escaping (NWEndpoint?) -> Void) {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: serviceType, domain: nil), using: .tcp)
        var done = false

        let finish: (NWEndpoint?) -> Void = { endpoint in
            DispatchQueue.main.async {
                guard !done else { return }
                done = true
                browser.cancel()
                completion(endpoint)
            }
        }

        browser.browseResultsChangedHandler = { results, _ in
            for result in results {
                if case let .bonjour(txt) = result.metadata, txt["id"] == hostId {
                    finish(result.endpoint)
                    return
                }
            }
        }
        browser.stateUpdateHandler = { state in
            if case .failed = state { finish(nil) }
        }

        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }

    /// "192.168.1.20:47800" or "[fd00::1]:47800" → endpoint.
    static func endpoint(from address: String) -> NWEndpoint? {
        guard let colon = address.lastIndex(of: ":"),
              let portNum = UInt16(address[address.index(after: colon)...]),
              let port = NWEndpoint.Port(rawValue: portNum) else { return nil }
        var host = String(address[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }
}
