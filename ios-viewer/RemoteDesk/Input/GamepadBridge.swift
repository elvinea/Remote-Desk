import Foundation
import GameController

/// Reads a Bluetooth controller (Xbox, PlayStation, MFi…) paired with the iPhone
/// and sends its state to the host, which presents it as an Xbox controller.
final class GamepadBridge {
    /// Called on the main queue with the packed controller state (input message 0x07).
    var send: (([UInt8]) -> Void)?
    /// Called on the main queue when a controller connects or disconnects (name or nil).
    var onChange: ((String?) -> Void)?

    private var controller: GCController?
    private var observers: [NSObjectProtocol] = []
    private var lastSent: [UInt8] = []
    private var lastSendTime = Date.distantPast
    private var trailing: DispatchWorkItem?
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        observers = [
            NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
                self?.pickController()
            },
            NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                self?.pickController()
            },
        ]
        GCController.startWirelessControllerDiscovery {}
        pickController()
    }

    func stop() {
        guard running else { return }
        running = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        GCController.stopWirelessControllerDiscovery()
        controller?.extendedGamepad?.valueChangedHandler = nil
        // Let go of everything on the host.
        if controller != nil { send?(Self.pack(nil)) }
        controller = nil
        lastSent = []
    }

    private func pickController() {
        let next = GCController.controllers().first { $0.extendedGamepad != nil }
        guard next !== controller else { return }

        controller?.extendedGamepad?.valueChangedHandler = nil
        if controller != nil { send?(Self.pack(nil)) } // release the old one's buttons
        controller = next
        lastSent = []

        if let pad = next?.extendedGamepad {
            pad.valueChangedHandler = { [weak self] gamepad, _ in
                self?.stateChanged(gamepad)
            }
            stateChanged(pad)
        }
        onChange?(next?.vendorName ?? (next == nil ? nil : "Controller"))
    }

    private func stateChanged(_ pad: GCExtendedGamepad) {
        let packet = Self.pack(pad)
        guard packet != lastSent else { return }

        // At most ~125 updates a second; always send the final state.
        let now = Date()
        if now.timeIntervalSince(lastSendTime) >= 0.008 {
            flush(packet)
        } else {
            trailing?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let pad = self.controller?.extendedGamepad else { return }
                self.flush(Self.pack(pad))
            }
            trailing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008, execute: work)
        }
    }

    private func flush(_ packet: [UInt8]) {
        guard packet != lastSent else { return }
        lastSent = packet
        lastSendTime = Date()
        send?(packet)
    }

    /// 0x07, index, u16 buttons, i16 lx, ly, rx, ry, u8 lt, rt — little-endian, XInput layout.
    static func pack(_ pad: GCExtendedGamepad?) -> [UInt8] {
        var buttons: UInt16 = 0
        var lx: Int16 = 0, ly: Int16 = 0, rx: Int16 = 0, ry: Int16 = 0
        var lt: UInt8 = 0, rt: UInt8 = 0

        if let p = pad {
            func set(_ bit: UInt16, _ on: Bool?) { if on == true { buttons |= bit } }
            set(0x0001, p.dpad.up.isPressed)
            set(0x0002, p.dpad.down.isPressed)
            set(0x0004, p.dpad.left.isPressed)
            set(0x0008, p.dpad.right.isPressed)
            set(0x0010, p.buttonMenu.isPressed)
            set(0x0020, p.buttonOptions?.isPressed)
            set(0x0040, p.leftThumbstickButton?.isPressed)
            set(0x0080, p.rightThumbstickButton?.isPressed)
            set(0x0100, p.leftShoulder.isPressed)
            set(0x0200, p.rightShoulder.isPressed)
            set(0x0400, p.buttonHome?.isPressed)
            set(0x1000, p.buttonA.isPressed)
            set(0x2000, p.buttonB.isPressed)
            set(0x4000, p.buttonX.isPressed)
            set(0x8000, p.buttonY.isPressed)

            lx = axis(p.leftThumbstick.xAxis.value)
            ly = axis(p.leftThumbstick.yAxis.value)
            rx = axis(p.rightThumbstick.xAxis.value)
            ry = axis(p.rightThumbstick.yAxis.value)
            lt = UInt8(max(0, min(1, p.leftTrigger.value)) * 255)
            rt = UInt8(max(0, min(1, p.rightTrigger.value)) * 255)
        }

        var b: [UInt8] = [0x07, 0]
        b.append(UInt8(buttons & 0xFF))
        b.append(UInt8(buttons >> 8))
        for v in [lx, ly, rx, ry] {
            let u = UInt16(bitPattern: v)
            b.append(UInt8(u & 0xFF))
            b.append(UInt8(u >> 8))
        }
        b.append(lt)
        b.append(rt)
        return b
    }

    private static func axis(_ v: Float) -> Int16 {
        Int16(max(-1, min(1, v)) * 32767)
    }
}
