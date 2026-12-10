import CryptoKit
import Foundation
import Network

/// A TLS connection to a host that only trusts the certificate pinned at pairing.
/// Frames are 4-byte big-endian length, 1-byte kind, payload (see docs/protocol.md).
/// Kind 0 = JSON control message, kind 1 = video frame, kind 2 = audio.
/// All events are delivered on the main queue.
final class FramedConnection {
    enum Event {
        case ready
        case message([String: Any])
        case video(Data, isKey: Bool)
        case audio(Data)
        /// Reply to a TV request: request id, HTTP-style status, content type, body.
        case tv(rid: UInt32, status: Int, contentType: String, body: Data)
        case closed(FailureReason?)
    }

    enum FailureReason {
        case securityCheckFailed   // certificate didn't match the paired one
        case unreachable           // refused, timed out, no route
        case dropped               // connection lost after it was up
        case badData
    }

    var onEvent: ((Event) -> Void)?

    private let connection: NWConnection
    private let queue: DispatchQueue
    private var wasReady = false
    private var finished = false
    private static let maxFrameBytes = 16 * 1024 * 1024

    init(endpoint: NWEndpoint, pinnedFingerprint: String) {
        let queue = DispatchQueue(label: "remotedesk.connection")
        self.queue = queue

        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)

        let expected = pinnedFingerprint.lowercased()
        let pinResult = PinResult()
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let leaf = chain.first else {
                pinResult.failed = true
                complete(false)
                return
            }
            let der = SecCertificateCopyData(leaf) as Data
            let actual = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
            let ok = actual == expected
            if !ok { pinResult.failed = true }
            complete(ok)
        }, queue)
        self.pinResult = pinResult

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8

        let params = NWParameters(tls: tls, tcp: tcp)
        // IPv4 only: home hosts are reached over IPv4, and Tailscale only routes the
        // home IPv4 subnet, so the address we remember must be IPv4 to work away from home.
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        connection = NWConnection(to: endpoint, using: params)
    }

    private let pinResult: PinResult
    private final class PinResult { var failed = false }

    /// "ip:port" of the far end once connected (used to remember the host's address).
    var remoteAddress: String? {
        guard case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case let .ipv4(addr):
            // Drop any "%en0"-style interface scope, so the address works over mobile data too.
            let ip = "\(addr)".split(separator: "%").first.map(String.init) ?? "\(addr)"
            return "\(ip):\(port.rawValue)"
        case .ipv6:
            // Never remember IPv6: it isn't routed over Tailscale, so away from home it fails.
            return nil
        default:
            return nil
        }
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.wasReady = true
                self.emit(.ready)
                self.receiveHeader()
            case .waiting:
                // Can't reach it right now (refused / no route). Treat as a failure rather than waiting forever.
                self.finish(self.failureReason())
            case .failed:
                self.finish(self.failureReason())
            case .cancelled:
                self.finish(nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func send(_ message: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: message) else { return }
        var length = UInt32(body.count + 1).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(0) // kind: JSON
        frame.append(body)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.finish(.dropped) }
        })
    }

    /// Sends a binary frame of the given kind (e.g. 3 = input).
    func sendFrame(kind: UInt8, payload: Data) {
        var length = UInt32(payload.count + 1).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(kind)
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.finish(.dropped) }
        })
    }

    func close() {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.connection.cancel()
            self.emit(.closed(nil))
        }
    }

    // MARK: - Receiving

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == 5 else {
                self.finish(isComplete ? nil : .dropped)
                return
            }
            let bytes = [UInt8](data)
            let length = bytes[0..<4].reduce(0) { ($0 << 8) | Int($1) }
            guard length >= 1, length <= Self.maxFrameBytes else {
                self.finish(.badData)
                return
            }
            self.receiveBody(kind: bytes[4], length: length - 1)
        }
    }

    private func receiveBody(kind: UInt8, length: Int) {
        guard length > 0 else {
            receiveHeader()
            return
        }
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == length else {
                self.finish(error == nil && isComplete ? nil : .dropped)
                return
            }
            switch kind {
            case 0:
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.finish(.badData)
                    return
                }
                self.emit(.message(obj))
            case 1:
                // [flags][H.264 access unit]
                let isKey = (data.first ?? 0) & 1 == 1
                self.emit(.video(data.dropFirst(), isKey: isKey))
            case 2:
                // [format][PCM]; format 1 = s16le stereo 48 kHz
                if data.first == 1 { self.emit(.audio(data.dropFirst())) }
            case 4:
                // [u32 rid][u16 status][u8 type length][type][body]
                let b = [UInt8](data.prefix(7))
                guard b.count == 7 else { self.finish(.badData); return }
                let rid = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
                let status = Int(b[4]) << 8 | Int(b[5])
                let typeLen = Int(b[6])
                guard data.count >= 7 + typeLen else { self.finish(.badData); return }
                let start = data.startIndex
                let type = String(decoding: data[(start + 7)..<(start + 7 + typeLen)], as: UTF8.self)
                self.emit(.tv(rid: rid, status: status, contentType: type, body: Data(data[(start + 7 + typeLen)...])))
            default:
                break // unknown kinds from newer hosts are ignored
            }
            self.receiveHeader()
        }
    }

    // MARK: - Helpers

    private func failureReason() -> FailureReason {
        if pinResult.failed { return .securityCheckFailed }
        return wasReady ? .dropped : .unreachable
    }

    private func finish(_ reason: FailureReason?) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        emit(.closed(reason))
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }
}

private extension IPv6Address {
    var isLinkLocal: Bool {
        let b = rawValue
        return b.count == 16 && b[0] == 0xfe && (b[1] & 0xc0) == 0x80
    }
}
