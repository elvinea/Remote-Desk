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
    @Published private(set) var videoSize: CGSize?
    @Published private(set) var fps: Int = 0
    @Published private(set) var encoder: String?
    @Published private(set) var videoError: String?
    @Published private(set) var screens: [ScreenInfo] = []
    @Published private(set) var currentScreen = 0
    @Published var muted = UserDefaults.standard.bool(forKey: "muted") {
        didSet {
            UserDefaults.standard.set(muted, forKey: "muted")
            applyAudio()
        }
    }

    struct ScreenInfo: Equatable {
        let index: Int
        let name: String
        let width: Int
        let height: Int
        let primary: Bool
    }

    private let audio = AudioPlayer()
    private let gamepad = GamepadBridge()
    @Published private(set) var controllerName: String?
    @Published var controllerError: String?
    /// General message from the host (e.g. "turn on control on the box").
    @Published var notice: String?

    /// Shows the host's screen; SessionView puts its layer on screen.
    let renderer = VideoRenderer()
    private var framesThisSecond = 0
    private var fpsTimer: Timer?
    private var lastKeyframeRequest = Date.distantPast

    private var connection: FramedConnection?
    private var pingTimer: Timer?
    private var currentHostId: String?
    private weak var store: HostStore?
    private let started = Date()

    init() {
        renderer.onSizeChange = { [weak self] size in self?.videoSize = size }
        renderer.onNeedKeyframe = { [weak self] in self?.requestKeyframe() }
        gamepad.send = { [weak self] bytes in self?.sendInput(bytes) }
        gamepad.onChange = { [weak self] name in self?.controllerName = name }
    }

    // MARK: - Video

    /// Asks the host to (re)start the stream; a restart always begins with a keyframe.
    func startVideo() {
        guard case .connected = state else { return }
        renderer.reset()
        videoError = nil
        connection?.send([
            "type": "startVideo",
            "maxHeight": 1080,
            "fps": 60,
            "bitrateKbps": 15000,
            "screen": currentScreen,
        ])
        applyAudio()
    }

    // MARK: - Input (frame kind 3, little-endian)

    func sendKey(_ vk: UInt16, down: Bool) {
        var b: [UInt8] = [0x01]
        b += le16(vk)
        b.append(down ? 1 : 0)
        sendInput(b)
    }

    /// Press and release.
    func tapKey(_ vk: UInt16) {
        sendKey(vk, down: true)
        sendKey(vk, down: false)
    }

    func sendMouseMove(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        var b: [UInt8] = [0x02]
        b += le16(UInt16(bitPattern: Int16(clamping: dx)))
        b += le16(UInt16(bitPattern: Int16(clamping: dy)))
        sendInput(b)
    }

    /// x, y: 0…1 across the streamed screen.
    func sendMouseAbsolute(x: CGFloat, y: CGFloat) {
        let nx = UInt16(max(0, min(1, x)) * 65535)
        let ny = UInt16(max(0, min(1, y)) * 65535)
        var b: [UInt8] = [0x03]
        b += le16(nx)
        b += le16(ny)
        sendInput(b)
    }

    enum MouseButton: UInt8 { case left = 0, right = 1, middle = 2 }

    func sendButton(_ button: MouseButton, down: Bool) {
        let b: [UInt8] = [0x04, button.rawValue, down ? 1 : 0]
        sendInput(b)
    }

    func click(_ button: MouseButton = .left) {
        sendButton(button, down: true)
        sendButton(button, down: false)
    }

    /// 120 = one wheel notch. Positive dy scrolls up.
    func sendScroll(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        var b: [UInt8] = [0x05]
        b += le16(UInt16(bitPattern: Int16(clamping: dx)))
        b += le16(UInt16(bitPattern: Int16(clamping: dy)))
        sendInput(b)
    }

    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        var b: [UInt8] = [0x06]
        b += Array(text.utf8)
        sendInput(b)
    }

    private func sendInput(_ bytes: [UInt8]) {
        guard case .connected = state else { return }
        connection?.sendFrame(kind: 3, payload: Data(bytes))
    }

    private func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8(v >> 8)]
    }

    /// Steps to the next monitor on the host.
    func nextScreen() {
        guard screens.count > 1 else { return }
        currentScreen = (currentScreen + 1) % screens.count
        startVideo()
    }

    /// Starts or stops the host's sound to match the mute setting.
    private func applyAudio() {
        guard case .connected = state else { return }
        if muted {
            connection?.send(["type": "stopAudio"])
            audio.stop()
        } else {
            audio.start()
            connection?.send(["type": "startAudio"])
        }
    }

    private func requestKeyframe() {
        // At most once a second.
        guard Date().timeIntervalSince(lastKeyframeRequest) > 1 else { return }
        lastKeyframeRequest = Date()
        startVideo()
    }

    // MARK: - Connect to a paired host

    func connect(to host: RemoteHost, store: HostStore) {
        guard let token = Keychain.token(for: host.id) else {
            state = .failed("This iPhone isn't paired with \(host.name) any more. Remove it and pair again.")
            return
        }
        self.store = store
        disconnect()
        if currentHostId != host.id {
            currentScreen = 0
            screens = []
        }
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
                "v": 2,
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
            "v": 2,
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
        clearVideoState()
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

            case let .video(au, isKey):
                self.framesThisSecond += 1
                self.renderer.enqueue(au, isKey: isKey)

            case let .audio(pcm):
                self.audio.enqueue(pcm16: pcm)

            case let .message(msg):
                if !gotReply {
                    gotReply = true
                    if let error = onFirstReply(msg) {
                        self.fail(error)
                    }
                } else {
                    self.handle(msg)
                }

            case .tv:
                break // TV replies use their own connection (TvClient)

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
        gamepad.start()
        fpsTimer?.invalidate()
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.fps = self.framesThisSecond
            self.framesThisSecond = 0
        }
    }

    private func clearVideoState() {
        fpsTimer?.invalidate()
        fpsTimer = nil
        fps = 0
        framesThisSecond = 0
        encoder = nil
        videoSize = nil
        renderer.reset()
        audio.stop()
        gamepad.stop()
        controllerName = nil
        controllerError = nil
        notice = nil
    }

    private func handle(_ msg: [String: Any]) {
        switch msg["type"] as? String {
        case "pong":
            if let t = msg["t"] as? Double {
                latencyMs = max(0, Int(nowMs() - t))
            }
        case "videoStarted":
            encoder = msg["encoder"] as? String
            videoError = nil
            if let list = msg["screens"] as? [[String: Any]] {
                screens = list.compactMap { d in
                    guard let i = d["index"] as? Int else { return nil }
                    return ScreenInfo(index: i,
                                      name: (d["name"] as? String) ?? "Screen \(i + 1)",
                                      width: (d["width"] as? Int) ?? 0,
                                      height: (d["height"] as? Int) ?? 0,
                                      primary: (d["primary"] as? Bool) ?? false)
                }
            }
            if let current = msg["screen"] as? Int { currentScreen = current }
        case "controllerError":
            controllerError = msg["reason"] as? String
        case "notice":
            notice = msg["reason"] as? String
        case "audioError":
            break // sound is optional; the picture carries on
        case "videoError":
            videoError = (msg["reason"] as? String) ?? "Screen capture failed on the host."
        default:
            break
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
        clearVideoState()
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
