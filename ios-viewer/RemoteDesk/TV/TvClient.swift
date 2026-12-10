import Foundation
import Network

struct TvCategory: Identifiable, Hashable {
    let id: String
    let name: String
}

struct TvChannel: Identifiable, Hashable {
    let id: Int
    let name: String
    let category: String
    let number: Int
    let icon: String?
}

/// Live TV relayed by the Android box. The box downloads from the provider (through its VPN)
/// and passes the stream on; this phone only ever talks to the box.
final class TvClient: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case ready
        case failed(String)
    }

    struct Response {
        let status: Int
        let contentType: String
        let body: Data
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var categories: [TvCategory] = []
    @Published private(set) var channels: [TvChannel] = []
    @Published private(set) var loadingList = false
    @Published private(set) var routeMessage: String?
    @Published private(set) var routeViaVpn = false
    @Published private(set) var listError: String?
    @Published private(set) var lastStreamError: String?
    @Published var favourites: Set<Int> = [] {
        didSet { UserDefaults.standard.set(Array(favourites), forKey: "tv.favourites") }
    }

    private(set) var hostId: String?
    private var host: RemoteHost?
    private var connection: FramedConnection?
    private var nextRid: UInt32 = 1
    private var pending: [UInt32: (Result<Response, Error>) -> Void] = [:]
    private var waitingForConnection: [() -> Void] = []
    private let server = LocalHLSServer()
    private var serverPort: UInt16?

    init() {
        favourites = Set(UserDefaults.standard.array(forKey: "tv.favourites") as? [Int] ?? [])
        server.handler = { [weak self] path, reply in
            DispatchQueue.main.async {
                guard let self else { reply(Response(status: 503, contentType: "text/plain", body: Data())); return }
                self.request(path) { result in
                    switch result {
                    case let .success(r):
                        if r.status != 200, !path.hasPrefix("icon") {
                            self.lastStreamError = String(decoding: r.body, as: UTF8.self)
                        }
                        reply(r)
                    case let .failure(e):
                        if !path.hasPrefix("icon") { self.lastStreamError = e.localizedDescription }
                        reply(Response(status: 502, contentType: "text/plain", body: Data(e.localizedDescription.utf8)))
                    }
                }
            }
        }
        server.start { [weak self] port in
            DispatchQueue.main.async { self?.serverPort = port }
        }
    }

    // MARK: - URLs for the player and logos (served by the phone's own local relay)

    func playURL(for channel: TvChannel) -> URL? {
        guard let port = serverPort else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/tv/live/\(channel.id)/index.m3u8")
    }

    func iconURL(for channel: TvChannel) -> URL? {
        guard let port = serverPort, let icon = channel.icon,
              let enc = icon.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/tv/icon?u=\(enc)")
    }

    // MARK: - Connection

    func connect(to host: RemoteHost) {
        if hostId == host.id, state == .ready || state == .connecting { return }
        disconnect()
        self.host = host
        hostId = host.id
        categories = []
        channels = []
        listError = nil
        open()
    }

    func reload() {
        guard let host else { return }
        hostId = nil
        connect(to: host)
    }

    func disconnect() {
        connection?.close()
        connection = nil
        failPending("Disconnected.")
        state = .idle
    }

    func stopChannel() {
        connection?.send(["type": "tvStop"])
        lastStreamError = nil
    }

    private func open() {
        guard let host else { return }
        guard let token = Keychain.token(for: host.id) else {
            state = .failed("This iPhone isn't paired with \(host.name) any more. Pair it again on the Hosts tab.")
            return
        }
        state = .connecting
        HostLocator.find(hostId: host.id, timeout: 2.5) { [weak self] found in
            guard let self, self.hostId == host.id else { return }
            guard let endpoint = found ?? host.lastAddress.flatMap(HostLocator.endpoint(from:)) else {
                self.state = .failed("Couldn't find \(host.name). Is Remote Desk Host running on it?")
                return
            }
            let conn = FramedConnection(endpoint: endpoint, pinnedFingerprint: host.certFingerprint)
            var welcomed = false
            conn.onEvent = { [weak self, weak conn] event in
                guard let self, let conn, self.connection === conn else { return }
                switch event {
                case .ready:
                    conn.send(["type": "hello", "v": 2, "deviceId": DeviceIdentity.id, "token": token])
                case let .message(msg):
                    if !welcomed {
                        welcomed = true
                        guard msg["type"] as? String == "welcome" else {
                            self.state = .failed("\(host.name) didn't accept this iPhone. Pair it again on the Hosts tab.")
                            conn.close()
                            return
                        }
                        self.state = .ready
                        conn.send(["type": "tvInfo"])
                        if self.channels.isEmpty { self.loadList() }
                        let waiting = self.waitingForConnection
                        self.waitingForConnection = []
                        waiting.forEach { $0() }
                    } else {
                        self.handle(msg)
                    }
                case let .tv(rid, status, type, body):
                    self.pending.removeValue(forKey: rid)?(.success(Response(status: status, contentType: type, body: body)))
                case let .closed(reason):
                    self.connection = nil
                    self.failPending("Lost the connection to \(host.name).")
                    if case .securityCheckFailed? = reason {
                        self.state = .failed("Security check failed: this isn't the \(host.name) you paired with.")
                    } else if self.state != .idle {
                        self.state = .failed(welcomed ? "Lost the connection to \(host.name)." : "Couldn't reach \(host.name). Is Remote Desk Host running on it?")
                    }
                default:
                    break
                }
            }
            self.connection = conn
            conn.start()
        }
    }

    private func loadList() {
        loadingList = true
        listError = nil
        connection?.send(["type": "tvList"])
    }

    private func handle(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "tvInfo":
            if msg["configured"] as? Bool == false {
                routeMessage = "No TV login on the box yet. On the box: Remote Desk Host → TV to iPhone."
            } else {
                routeMessage = msg["message"] as? String
                routeViaVpn = msg["viaVpn"] as? Bool ?? false
            }
        case "tvList":
            let cats = (msg["categories"] as? [[String: Any]] ?? []).compactMap { c -> TvCategory? in
                guard let id = c["id"] as? String else { return nil }
                return TvCategory(id: id, name: c["name"] as? String ?? id)
            }
            let chans = (msg["channels"] as? [[String: Any]] ?? []).compactMap { c -> TvChannel? in
                guard let id = c["id"] as? Int else { return nil }
                return TvChannel(id: id, name: c["name"] as? String ?? "Channel \(id)",
                                 category: c["cat"] as? String ?? "", number: c["num"] as? Int ?? 0,
                                 icon: c["icon"] as? String)
            }
            categories = cats
            channels = chans
            loadingList = false
        case "tvError":
            loadingList = false
            listError = msg["reason"] as? String ?? "The box couldn't get the channel list."
        default:
            break
        }
    }

    // MARK: - Requests from the player

    func request(_ path: String, completion: @escaping (Result<Response, Error>) -> Void) {
        let send = { [weak self] in
            guard let self, let conn = self.connection else {
                completion(.failure(TvError("Not connected to the box.")))
                return
            }
            let rid = self.nextRid
            self.nextRid &+= 1
            self.pending[rid] = completion
            conn.send(["type": "tvGet", "rid": Int(rid), "path": path])
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.pending.removeValue(forKey: rid)?(.failure(TvError("The box took too long to answer.")))
            }
        }
        if state == .ready, connection != nil {
            send()
        } else {
            waitingForConnection.append(send)
            if state != .connecting { open() }
        }
    }

    private func failPending(_ message: String) {
        let all = pending
        pending = [:]
        all.values.forEach { $0(.failure(TvError(message))) }
        let waiting = waitingForConnection
        waitingForConnection = []
        waiting.forEach { $0() } // each reports "Not connected"
    }
}

struct TvError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A tiny HTTP server on 127.0.0.1 that the iPhone's video player reads from.
/// Every request is forwarded to the box over the paired, encrypted connection.
final class LocalHLSServer {
    var handler: ((String, @escaping (TvClient.Response) -> Void) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "remotedesk.tv.http")

    func start(ready: @escaping (UInt16?) -> Void) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else { ready(nil); return }
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready(l.port?.rawValue)
            case .failed: ready(nil)
            default: break
            }
        }
        l.start(queue: queue)
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        readRequest(c, buffer: Data())
    }

    private func readRequest(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(c, head: String(decoding: buf[..<end.lowerBound], as: UTF8.self))
            } else if error != nil || done || buf.count > 64 * 1024 {
                c.cancel()
            } else {
                self.readRequest(c, buffer: buf)
            }
        }
    }

    private func answer(_ c: NWConnection, head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD", parts[1].hasPrefix("/tv/") else {
            send(c, status: 404, type: "text/plain", body: Data(), range: nil, headOnly: false)
            return
        }
        let path = String(parts[1].dropFirst(4))
        let headOnly = parts[0] == "HEAD"
        let range = lines.first { $0.lowercased().hasPrefix("range:") }.flatMap(Self.parseRange)
        guard let handler else { c.cancel(); return }
        handler(path) { [weak self] r in
            self?.queue.async { self?.send(c, status: r.status, type: r.contentType, body: r.body, range: range, headOnly: headOnly) }
        }
    }

    private func send(_ c: NWConnection, status: Int, type: String, body: Data, range: (Int, Int?)?, headOnly: Bool) {
        var status = status
        var payload = body
        var extra = ""
        if status == 200, let (start, endOpt) = range, start < body.count {
            let end = min(endOpt ?? body.count - 1, body.count - 1)
            payload = body.subdata(in: start..<(end + 1))
            extra = "Content-Range: bytes \(start)-\(end)/\(body.count)\r\n"
            status = 206
        }
        let reason = [200: "OK", 206: "Partial Content", 404: "Not Found", 415: "Unsupported Media Type", 503: "Service Unavailable"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(payload.count)\r\n"
        head += "Accept-Ranges: bytes\r\nCache-Control: no-cache\r\nConnection: close\r\n\(extra)\r\n"
        var out = Data(head.utf8)
        if !headOnly { out.append(payload) }
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private static func parseRange(_ line: String) -> (Int, Int?)? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let spec = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        let bits = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard bits.count == 2, let start = Int(bits[0]) else { return nil }
        return (start, Int(bits[1]))
    }
}
