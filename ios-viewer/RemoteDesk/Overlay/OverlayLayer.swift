import SwiftUI

/// Draws a template's buttons over the live screen and sends their keys.
/// Each button tracks its own finger, so several can be held at once.
struct OverlayLayer: View {
    let template: OverlayTemplate
    let client: HostClient

    var body: some View {
        GeometryReader { geo in
            ForEach(template.buttons) { button in
                OverlayButtonView(button: button, client: client)
                    .frame(width: button.w * geo.size.width, height: button.h * geo.size.height)
                    .position(x: (button.x + button.w / 2) * geo.size.width,
                              y: (button.y + button.h / 2) * geo.size.height)
            }
        }
    }
}

/// Sends a button's action. Shared by the live overlay.
enum OverlayActions {
    static func down(_ action: OverlayButton.Action, _ client: HostClient) {
        switch action {
        case let .keys(keys):
            keys.forEach { client.sendKey($0, down: true) }
        case let .mouse(b):
            client.sendButton(HostClient.MouseButton(rawValue: b) ?? .left, down: true)
        case let .sequence(keys):
            play(keys, client)
        case .dpad:
            break
        }
    }

    static func up(_ action: OverlayButton.Action, _ client: HostClient) {
        switch action {
        case let .keys(keys):
            keys.reversed().forEach { client.sendKey($0, down: false) }
        case let .mouse(b):
            client.sendButton(HostClient.MouseButton(rawValue: b) ?? .left, down: false)
        case .sequence, .dpad:
            break
        }
    }

    static func tap(_ action: OverlayButton.Action, _ client: HostClient) {
        switch action {
        case .keys, .mouse:
            down(action, client)
            up(action, client)
        case let .sequence(keys):
            play(keys, client)
        case .dpad:
            break
        }
    }

    /// Presses keys one after another, 40 ms apart.
    private static func play(_ keys: [UInt16], _ client: HostClient) {
        for (i, vk) in keys.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.04) {
                client.tapKey(vk)
            }
        }
    }
}

struct OverlayButtonView: View {
    let button: OverlayButton
    let client: HostClient

    @State private var pressed = false
    @State private var latched = false   // toggle buttons that are currently "on"

    var body: some View {
        if case let .dpad(up, left, down, right) = button.action {
            DPadView(button: button, keys: (up, left, down, right), client: client)
        } else {
            let active = pressed || latched
            RoundedRectangle(cornerRadius: 12)
                .fill(button.color.opacity(active ? min(1, button.opacity + 0.35) : button.opacity))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(active ? 0.9 : 0.5), lineWidth: active ? 2 : 1))
                .overlay(
                    Text(button.label)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .minimumScaleFactor(0.4)
                        .lineLimit(2)
                        .padding(4)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !pressed else { return }
                            pressed = true
                            press()
                        }
                        .onEnded { _ in
                            pressed = false
                            release()
                        }
                )
                .onDisappear {
                    // Never leave a key stuck down when the overlay changes.
                    if (pressed && button.behaviour == .hold) || latched {
                        OverlayActions.up(button.action, client)
                    }
                    pressed = false
                    latched = false
                }
        }
    }

    private func press() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch button.behaviour {
        case .hold:
            OverlayActions.down(button.action, client)
        case .tap:
            OverlayActions.tap(button.action, client)
        case .toggle:
            if latched {
                OverlayActions.up(button.action, client)
                latched = false
            } else {
                OverlayActions.down(button.action, client)
                latched = true
            }
        }
    }

    private func release() {
        if button.behaviour == .hold {
            OverlayActions.up(button.action, client)
        }
    }
}

/// Joystick-style pad: holds the key(s) for the direction your finger points (8 directions).
struct DPadView: View {
    let button: OverlayButton
    let keys: (up: UInt16, left: UInt16, down: UInt16, right: UInt16)
    let client: HostClient

    @State private var held = Set<UInt16>()
    @State private var knob = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            let radius = min(geo.size.width, geo.size.height) / 2
            ZStack {
                Circle()
                    .fill(button.color.opacity(button.opacity))
                    .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
                Circle()
                    .fill(Color.white.opacity(held.isEmpty ? 0.35 : 0.75))
                    .frame(width: radius * 0.8, height: radius * 0.8)
                    .offset(knob)
                Text(button.label)
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.8))
                    .offset(y: radius * 0.75)
            }
            .frame(width: radius * 2, height: radius * 2)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                        update(dx: g.location.x - center.x, dy: g.location.y - center.y, radius: radius)
                    }
                    .onEnded { _ in setHeld([]) ; knob = .zero }
            )
            .onDisappear { setHeld([]) }
        }
    }

    private func update(dx: CGFloat, dy: CGFloat, radius: CGFloat) {
        let mag = hypot(dx, dy)
        let limit = radius * 0.6
        knob = mag > limit ? CGSize(width: dx / mag * limit, height: dy / mag * limit) : CGSize(width: dx, height: dy)

        guard mag > radius * 0.2 else {
            setHeld([]) // dead zone in the middle
            return
        }
        // A component counts if it's more than ~22.5° off the other axis: gives 8 directions.
        let threshold = mag * 0.38
        var want = Set<UInt16>()
        if dy < -threshold { want.insert(keys.up) }
        if dy > threshold { want.insert(keys.down) }
        if dx < -threshold { want.insert(keys.left) }
        if dx > threshold { want.insert(keys.right) }
        setHeld(want)
    }

    private func setHeld(_ want: Set<UInt16>) {
        for vk in held.subtracting(want) { client.sendKey(vk, down: false) }
        for vk in want.subtracting(held) { client.sendKey(vk, down: true) }
        held = want
    }
}
