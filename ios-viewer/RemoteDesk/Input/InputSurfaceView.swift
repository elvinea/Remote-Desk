import AVFoundation
import SwiftUI
import UIKit

enum MouseMode: String {
    case trackpad   // drag moves the cursor, tap clicks where the cursor is
    case touch      // tap/drag exactly where your finger is
}

/// Transparent layer over the video that turns touches and key presses into PC input.
///
/// Trackpad mode: 1 finger drag = move · tap = left click · double-tap-and-hold = drag
///                2-finger tap = right click · 2-finger drag = scroll
/// Touch mode:    1 finger = click/drag at that spot · 2-finger tap = right click · 2-finger drag = scroll
final class InputSurfaceView: UIView, UIKeyInput {
    weak var client: HostClient?
    var mode: MouseMode = .trackpad
    var videoSize: CGSize?
    var onHideKeyboard: (() -> Void)?

    /// Show the iPhone's on-screen keyboard (a Bluetooth keyboard works either way).
    var softKeyboardVisible = false {
        didSet {
            guard oldValue != softKeyboardVisible else { return }
            reloadInputViews()
        }
    }

    // Tuning
    private let pointerSpeed: CGFloat = 1.6
    private let scrollSpeed: CGFloat = 6        // wheel units per point of finger travel
    private let tapMaxDuration: TimeInterval = 0.25
    private let tapMaxMovement: CGFloat = 10
    private let doubleTapWindow: TimeInterval = 0.3

    // Gesture state
    private var touches = Set<UITouch>()
    private var gestureStart = Date()
    private var startPoint = CGPoint.zero
    private var lastPoint = CGPoint.zero
    private var lastCentroid = CGPoint.zero
    private var maxFingers = 0
    private var moved = false
    private var leftHeld = false
    private var lastTapTime = Date.distantPast
    private var lastTapPoint = CGPoint.zero
    private var remainder = CGPoint.zero        // sub-pixel pointer movement carried over
    private var scrollRemainder = CGPoint.zero

    private let noKeyboard = UIView(frame: .zero)
    private lazy var accessoryBar: UIView = makeAccessoryBar()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Touches

    override func touchesBegan(_ newTouches: Set<UITouch>, with event: UIEvent?) {
        let wasEmpty = touches.isEmpty
        touches.formUnion(newTouches)
        maxFingers = max(maxFingers, touches.count)

        if wasEmpty {
            let p = newTouches.first!.location(in: self)
            gestureStart = Date()
            startPoint = p
            lastPoint = p
            moved = false
            maxFingers = touches.count
            remainder = .zero

            switch mode {
            case .trackpad:
                // Second tap held down straight after a tap: start a drag.
                if Date().timeIntervalSince(lastTapTime) < doubleTapWindow, distance(p, lastTapPoint) < 40 {
                    client?.sendButton(.left, down: true)
                    leftHeld = true
                }
            case .touch:
                if touches.count == 1, let n = normalized(p) {
                    client?.sendMouseAbsolute(x: n.x, y: n.y)
                    client?.sendButton(.left, down: true)
                    leftHeld = true
                }
            }
        }

        if touches.count >= 2 {
            lastCentroid = centroid()
            scrollRemainder = .zero
            // A second finger in touch mode means scroll/right-click, not a drag.
            if mode == .touch, leftHeld, !moved {
                client?.sendButton(.left, down: false)
                leftHeld = false
            }
        }
    }

    override func touchesMoved(_ movedTouches: Set<UITouch>, with event: UIEvent?) {
        if touches.count >= 2 {
            let c = centroid()
            let d = CGPoint(x: c.x - lastCentroid.x, y: c.y - lastCentroid.y)
            lastCentroid = c
            if distance(c, startPoint) > tapMaxMovement { moved = true }

            // Natural scrolling: content follows your fingers.
            scrollRemainder.x += -d.x * scrollSpeed
            scrollRemainder.y += d.y * scrollSpeed
            let sx = Int(scrollRemainder.x), sy = Int(scrollRemainder.y)
            if sx != 0 || sy != 0 {
                client?.sendScroll(dx: sx, dy: sy)
                scrollRemainder.x -= CGFloat(sx)
                scrollRemainder.y -= CGFloat(sy)
            }
            return
        }

        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if distance(p, startPoint) > tapMaxMovement { moved = true }

        switch mode {
        case .trackpad:
            let dx = p.x - lastPoint.x, dy = p.y - lastPoint.y
            // Faster swipes travel further (simple acceleration).
            let speed = hypot(dx, dy)
            let gain = pointerSpeed * (1 + min(speed / 12, 2.5)) * (window?.screen.scale ?? 3)
            remainder.x += dx * gain
            remainder.y += dy * gain
            let mx = Int(remainder.x), my = Int(remainder.y)
            client?.sendMouseMove(dx: mx, dy: my)
            remainder.x -= CGFloat(mx)
            remainder.y -= CGFloat(my)
        case .touch:
            if let n = normalized(p) { client?.sendMouseAbsolute(x: n.x, y: n.y) }
        }
        lastPoint = p
    }

    override func touchesEnded(_ ended: Set<UITouch>, with event: UIEvent?) {
        touches.subtract(ended)
        guard touches.isEmpty else {
            if touches.count == 1, let t = touches.first { lastPoint = t.location(in: self) }
            return
        }
        finishGesture()
    }

    override func touchesCancelled(_ cancelled: Set<UITouch>, with event: UIEvent?) {
        touches.subtract(cancelled)
        if touches.isEmpty { finishGesture() }
    }

    private func finishGesture() {
        let quick = Date().timeIntervalSince(gestureStart) < tapMaxDuration && !moved

        if leftHeld {
            client?.sendButton(.left, down: false)
            leftHeld = false
            return
        }

        guard quick else { return }
        if maxFingers >= 2 {
            client?.click(.right)
        } else if mode == .trackpad {
            client?.click(.left)
            lastTapTime = Date()
            lastTapPoint = startPoint
        }
    }

    // MARK: - Geometry

    private func centroid() -> CGPoint {
        let pts = touches.map { $0.location(in: self) }
        guard !pts.isEmpty else { return .zero }
        return CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count),
                       y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
    }

    /// Finger position → 0…1 across the picture (which is letterboxed inside this view).
    private func normalized(_ p: CGPoint) -> CGPoint? {
        guard let size = videoSize, size.width > 0, size.height > 0 else { return nil }
        let rect = AVMakeRect(aspectRatio: size, insideRect: bounds)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return CGPoint(x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // MARK: - Hardware keyboard (real key down/up, works in games)

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let key = press.key, let vk = KeyMap.vk(for: key.keyCode) {
                client?.sendKey(vk, down: true)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys(presses, event: event, cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        releaseKeys(presses, event: event, cancelled: true)
    }

    private func releaseKeys(_ presses: Set<UIPress>, event: UIPressesEvent?, cancelled: Bool) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let key = press.key, let vk = KeyMap.vk(for: key.keyCode) {
                client?.sendKey(vk, down: false)
            } else {
                unhandled.insert(press)
            }
        }
        guard !unhandled.isEmpty else { return }
        if cancelled { super.pressesCancelled(unhandled, with: event) } else { super.pressesEnded(unhandled, with: event) }
    }

    // MARK: - On-screen keyboard (typed text)

    override var inputView: UIView? { softKeyboardVisible ? nil : noKeyboard }
    override var inputAccessoryView: UIView? { softKeyboardVisible ? accessoryBar : nil }

    var hasText: Bool { true }

    func insertText(_ text: String) {
        if text == "\n" {
            client?.tapKey(VK.enter)
        } else {
            client?.sendText(text)
        }
    }

    func deleteBackward() {
        client?.tapKey(VK.backspace)
    }

    // No autocorrect or smart punctuation: send exactly what's typed.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark

    private func makeAccessoryBar() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 46), inputViewStyle: .keyboard)
        bar.autoresizingMask = .flexibleWidth

        let keys: [(String, UInt16)] = [
            ("Esc", VK.escape), ("Tab", VK.tab), ("Win", VK.leftWin), ("Del", VK.delete),
            ("←", VK.left), ("↑", VK.up), ("↓", VK.down), ("→", VK.right),
        ]
        var buttons: [UIView] = keys.map { (title, vk) -> UIView in
            let b = UIButton(type: .system)
            b.setTitle(title, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
            b.addAction(UIAction { [weak self] _ in self?.client?.tapKey(vk) }, for: .touchUpInside)
            return b
        }

        let hide = UIButton(type: .system)
        hide.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hide.addAction(UIAction { [weak self] _ in
            self?.softKeyboardVisible = false
            self?.onHideKeyboard?()
        }, for: .touchUpInside)
        buttons.append(hide)

        let stack = UIStackView(arrangedSubviews: buttons)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        return bar
    }
}

/// SwiftUI wrapper.
struct InputSurface: UIViewRepresentable {
    let client: HostClient
    let mode: MouseMode
    let videoSize: CGSize?
    @Binding var keyboardVisible: Bool

    func makeUIView(context: Context) -> InputSurfaceView {
        let view = InputSurfaceView()
        view.client = client
        view.onHideKeyboard = { keyboardVisible = false }
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: InputSurfaceView, context: Context) {
        view.mode = mode
        view.videoSize = videoSize
        view.softKeyboardVisible = keyboardVisible
        view.onHideKeyboard = { keyboardVisible = false }
        if !view.isFirstResponder {
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
    }
}
