import Foundation
import Network
import UIKit

/// Talks to one host at a time: pairing, connecting, keep-alive pings.
final class HostClient: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting(String)
        case connected(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var latencyMs: Int?

    private var connection: FramedConnection?
    private var pingTimer: Timer?
    private var currentHostId: String?
    private weak var store: HostStore?
    private let started = Date()

    // MARK: - Connect to a paired host

    func connect(to host: RemoteHost, store: HostStore) {
        guard let token = Keychain.token(for: host.id) else {
            state = .failed("This iPhone isn't paired with \(host.name) any more. Remove it and pair again.")
            return
        }
        self.store = store
        disconnect()
        currentHostId = host.id
        state = .connecting(host.name)

        HostLocator.find(hostId: host.id, timeout: 2.5) { [weak self] found in
            guard let self, self.currentHostId == host.id, case .connecting = self.state else { return }
            guard let endpoint = found ?? host.lastAddress.flatMap(HostLocator.endpoint(from:)) else {
                self.state = .failed("Couldn't find \(host.name). Is Remote Desk running on it, and is your iPhone on the same Wi-Fi?")
                return
            }

            let hello: [String: Any] = [
                "type": "hello",
                "v": 1,
                "deviceId": DeviceIdentity.id,
                "token": token,
            ]

            self.open(endpoint, fingerprint: host.certFingerprint, hostName: host.name, first: hello) { reply in
                switch reply["type"] as? String {
                case "welcome":
                    self.becomeConnected(hostId: host.id, name: (reply["hostName"] as? String) ?? host.name)
                    return nil
                case "error":
                    return Self.describe(reply["reason"] as? String, hostName: host.name)
                default:
                    return "Unexpected reply from \(host.name)."
                }
            }
        }
    }

    // MARK: - Pair with a new host (from its QR code)

    func pair(_ payload: PairingPayload, store: HostStore, completion: @escaping (Result<RemoteHost, PairingError>) -> Void) {
        guard let endpoint = HostLocator.endpoint(from: payload.address) else {
            completion(.failure(PairingError("That QR code has a bad address.")))
            return
        }
        self.store = store
        disconnect()
        currentHostId = payload.hostId
        state = .connecting(payload.hostName)

        let token = DeviceIdentity.newToken()
        let request: [String: Any] = [
            "type": "pair",
            "v": 1,
            "code": payload.code,
            "deviceId": DeviceIdentity.id,
            "deviceName": UIDevice.current.name,
            "token": token,
        ]

        var reported = false
        let report: (Result<RemoteHost, PairingError>) -> Void = { result in
            guard !reported else { return }
            reported = true
            completion(result)
        }

        open(endpoint, fingerprint: payload.fingerprint, hostName: payload.hostName, first: request, onFailure: { message in
            report(.failure(PairingError(message)))
        }) { reply in
            switch reply["type"] as? String {
            case "pairOk":
                guard (reply["hostId"] as? String) == payload.hostId else {
                    let message = "Security check failed: host ID didn't match the QR code."
                    report(.failure(PairingError(message)))
                    return message
                }
                Keychain.saveToken(token, for: payload.hostId)
                let host = RemoteHost(
                    id: payload.hostId,
                    name: (reply["hostName"] as? String) ?? payload.hostName,
                    kind: RemoteHost.Kind(rawValue: (reply["hostKind"] as? String) ?? "") ?? payload.kind,
                    certFingerprint: payload.fingerprint,
                    lastAddress: payload.address)
                store.add(host)
                self.becomeConnected(hostId: host.id, name: host.name)
                report(.success(host))
                return nil
            case "error":
                let message = Self.describe(reply["reason"] as? String, hostName: payload.hostName)
                report(.failure(PairingError(message)))
                return message
            default:
                let message = "Unexpected reply from \(payload.hostName)."
                report(.failure(PairingError(message)))
                return message
            }
        }
    }

    // MARK: - Disconnect

    func disconnect() {
        pingTimer?.invalidate()
        pingTimer = nil
        if connection != nil {
            connection?.send(["type": "bye"])
            connection?.close()
            connection = nil
        }
        latencyMs = nil
        state = .idle
    }

    // MARK: - Internals

    /// Opens the connection, sends `first`, and hands the first reply to `onFirstReply`.
    /// `onFirstReply` returns nil when all is well, or an error message to show (and the connection is closed).
    private func open(_ endpoint: NWEndpoint,
                      fingerprint: String,
                      hostName: String,
                      first: [String: Any],
                      onFailure: ((String) -> Void)? = nil,
                      onFirstReply: @escaping ([String: Any]) -> String?) {
        let conn = FramedConnection(endpoint: endpoint, pinnedFingerprint: fingerprint)
        var gotReply = false

        conn.onEvent = { [weak self, weak conn] event in
            guard let self, let conn, self.connection === conn else { return }
            switch event {
            case .ready:
                conn.send(first)

            case let .message(msg):
                if !gotReply {
                    gotReply = true
                    if let error = onFirstReply(msg) {
                        self.fail(error)
                    }
                } else {
                    self.handle(msg)
                }

            case let .closed(reason):
                let message: String
                switch reason {
                case .securityCheckFailed?:
                    message = "Security check failed: this isn't the \(hostName) you paired with. Not connecting."
                case .unreachable?:
                    message = "Couldn't reach \(hostName). Is Remote Desk running on it, and is your iPhone on the same Wi-Fi?"
                case .dropped?, .badData?:
                    message = "Connection to \(hostName) was lost."
                case nil:
                    message = gotReply ? "\(hostName) closed the connection." : "\(hostName) refused the connection."
                }
                if case .failed = self.state {} else { self.fail(message) }
                onFailure?(message)
            }
        }

        connection = conn
        conn.start()
    }

    private func becomeConnected(hostId: String, name: String) {
        state = .connected(name)
        if let addr = connection?.remoteAddress {
            store?.updateAddress(hostId: hostId, address: addr)
        }
        pingTimer?.invalidate()
        sendPing()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.sendPing()
        }
    }

    private func handle(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "pong":
            if let t = msg["t"] as? Double {
                latencyMs = max(0, Int(nowMs() - t))
            }
        default:
            break // Phase 2b+: video/session messages
        }
    }

    private func sendPing() {
        connection?.send(["type": "ping", "t": nowMs()])
    }

    private func nowMs() -> Double {
        Date().timeIntervalSince(started) * 1000
    }

    private func fail(_ message: String) {
        pingTimer?.invalidate()
        pingTimer = nil
        connection?.close()
        connection = nil
        latencyMs = nil
        state = .failed(message)
    }

    private static func describe(_ reason: String?, hostName: String) -> String {
        switch reason {
        case "wrong-code": return "\(hostName) rejected the pairing code. Show a new code and scan again."
        case "pairing-closed": return "Pairing isn't open on \(hostName). Choose \"Pair new device…\" there and scan the new code."
        case "not-paired": return "\(hostName) doesn't recognise this iPhone any more. Remove it here and pair again."
        default: return "\(hostName) refused the connection (\(reason ?? "unknown"))."
        }
    }
}

struct PairingError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
