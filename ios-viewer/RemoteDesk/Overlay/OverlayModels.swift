import Foundation
import SwiftUI

/// A saved overlay keyboard: a set of buttons placed on the screen.
struct OverlayTemplate: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var buttons: [OverlayButton] = []
}

/// One on-screen button. Position and size are fractions (0…1) of the screen.
struct OverlayButton: Identifiable, Codable, Hashable {
    enum Behaviour: String, Codable, CaseIterable, Identifiable {
        case tap        // press and release straight away
        case hold       // held down while your finger is on it
        case toggle     // first tap holds it down, second tap releases
        var id: String { rawValue }
        var label: String {
            switch self {
            case .tap: return "Tap"
            case .hold: return "Hold"
            case .toggle: return "Toggle"
            }
        }
    }

    enum Action: Codable, Hashable {
        /// Keys pressed together, e.g. [Ctrl, Shift, 1]. Released in reverse order.
        case keys([UInt16])
        /// Keys pressed one after another (a simple macro).
        case sequence([UInt16])
        /// A mouse button.
        case mouse(UInt8)
        /// Joystick-style pad sending up/left/down/right keys (e.g. W A S D).
        case dpad(up: UInt16, left: UInt16, down: UInt16, right: UInt16)

        var kindLabel: String {
            switch self {
            case .keys: return "Keys"
            case .sequence: return "Sequence"
            case .mouse: return "Mouse"
            case .dpad: return "D-pad"
            }
        }
    }

    var id = UUID()
    var label: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var action: Action
    var behaviour: Behaviour = .hold
    var colorHex: String = "38BDF8"
    var opacity: Double = 0.45

    var color: Color { Color(hex: colorHex) }

    /// What the button does, in words (for the editor).
    var summary: String {
        switch action {
        case let .keys(k): return k.map(KeyCatalog.name(for:)).joined(separator: " + ")
        case let .sequence(k): return k.map(KeyCatalog.name(for:)).joined(separator: " → ")
        case let .mouse(b): return ["Left click", "Right click", "Middle click"][Int(min(b, 2))]
        case let .dpad(u, l, d, r): return "Pad: " + [u, l, d, r].map(KeyCatalog.name(for:)).joined(separator: " ")
        }
    }
}

/// Named keys for the picker. Values are Windows virtual-key codes.
enum KeyCatalog {
    struct Key: Identifiable, Hashable {
        let name: String
        let vk: UInt16
        var id: UInt16 { vk }
    }

    struct Group: Identifiable {
        let name: String
        let keys: [Key]
        var id: String { name }
    }

    static let groups: [Group] = [
        Group(name: "Modifiers", keys: [
            Key(name: "Ctrl", vk: 0xA2), Key(name: "Shift", vk: 0xA0), Key(name: "Alt", vk: 0xA4), Key(name: "Win", vk: 0x5B),
            Key(name: "Right Ctrl", vk: 0xA3), Key(name: "Right Shift", vk: 0xA1), Key(name: "Right Alt", vk: 0xA5),
        ]),
        Group(name: "TV remote", keys: [
            Key(name: "OK / Select", vk: 0x29), Key(name: "Back", vk: 0xA6), Key(name: "Home", vk: 0xAC),
            Key(name: "Up", vk: 0x26), Key(name: "Down", vk: 0x28), Key(name: "Left", vk: 0x25), Key(name: "Right", vk: 0x27),
        ]),
        Group(name: "Common", keys: [
            Key(name: "Space", vk: 0x20), Key(name: "Enter", vk: 0x0D), Key(name: "Esc", vk: 0x1B), Key(name: "Tab", vk: 0x09),
            Key(name: "Backspace", vk: 0x08), Key(name: "Delete", vk: 0x2E), Key(name: "Insert", vk: 0x2D),
            Key(name: "Home", vk: 0x24), Key(name: "End", vk: 0x23), Key(name: "Page Up", vk: 0x21), Key(name: "Page Down", vk: 0x22),
            Key(name: "Caps Lock", vk: 0x14), Key(name: "Print Screen", vk: 0x2C), Key(name: "Menu", vk: 0x5D),
        ]),
        Group(name: "Arrows", keys: [
            Key(name: "Up", vk: 0x26), Key(name: "Down", vk: 0x28), Key(name: "Left", vk: 0x25), Key(name: "Right", vk: 0x27),
        ]),
        Group(name: "Letters", keys: (0..<26).map { i in
            Key(name: String(UnicodeScalar(UInt8(65 + i))), vk: UInt16(0x41 + i))
        }),
        Group(name: "Numbers", keys: (0..<10).map { i in
            Key(name: "\(i)", vk: UInt16(0x30 + i))
        }),
        Group(name: "Function keys", keys: (1...12).map { i in
            Key(name: "F\(i)", vk: UInt16(0x6F + i))
        }),
        Group(name: "Symbols", keys: [
            Key(name: "-", vk: 0xBD), Key(name: "=", vk: 0xBB), Key(name: "[", vk: 0xDB), Key(name: "]", vk: 0xDD),
            Key(name: ";", vk: 0xBA), Key(name: "'", vk: 0xC0), Key(name: "#", vk: 0xDE), Key(name: ",", vk: 0xBC),
            Key(name: ".", vk: 0xBE), Key(name: "/", vk: 0xBF), Key(name: "\\", vk: 0xE2), Key(name: "`", vk: 0xDF),
        ]),
        Group(name: "Numpad", keys: (0..<10).map { i in Key(name: "Num \(i)", vk: UInt16(0x60 + i)) } + [
            Key(name: "Num +", vk: 0x6B), Key(name: "Num -", vk: 0x6D), Key(name: "Num *", vk: 0x6A), Key(name: "Num /", vk: 0x6F),
        ]),
        Group(name: "Media", keys: [
            Key(name: "Play/Pause", vk: 0xB3), Key(name: "Next track", vk: 0xB0), Key(name: "Previous track", vk: 0xB1),
            Key(name: "Volume up", vk: 0xAF), Key(name: "Volume down", vk: 0xAE), Key(name: "Mute", vk: 0xAD),
        ]),
    ]

    private static let names: [UInt16: String] = {
        var d: [UInt16: String] = [:]
        for g in groups { for k in g.keys where d[k.vk] == nil { d[k.vk] = k.name } }
        return d
    }()

    static func name(for vk: UInt16) -> String {
        names[vk] ?? String(format: "0x%02X", vk)
    }
}

// MARK: - Starter templates

extension OverlayTemplate {
    static var starters: [OverlayTemplate] {
        [wow, media, desktop, tvRemote]
    }

    private static func key(_ label: String, _ vks: [UInt16], x: Double, y: Double, w: Double = 0.09, h: Double = 0.14,
                            behaviour: OverlayButton.Behaviour = .hold, color: String = "38BDF8") -> OverlayButton {
        OverlayButton(label: label, x: x, y: y, w: w, h: h, action: .keys(vks), behaviour: behaviour, colorHex: color)
    }

    static var wow: OverlayTemplate {
        var t = OverlayTemplate(name: "WoW")
        t.buttons = [
            OverlayButton(label: "Move", x: 0.03, y: 0.52, w: 0.22, h: 0.40,
                          action: .dpad(up: 0x57, left: 0x41, down: 0x53, right: 0x44), behaviour: .hold, colorHex: "94A3B8", opacity: 0.35),
            key("1", [0x31], x: 0.52, y: 0.80),
            key("2", [0x32], x: 0.62, y: 0.80),
            key("3", [0x33], x: 0.72, y: 0.80),
            key("4", [0x34], x: 0.82, y: 0.80),
            key("5", [0x35], x: 0.62, y: 0.63),
            key("6", [0x36], x: 0.72, y: 0.63),
            key("Tab", [0x09], x: 0.82, y: 0.63, color: "F59E0B"),
            key("Jump", [0x20], x: 0.90, y: 0.46, w: 0.08, h: 0.30, color: "2DD4BF"),
            key("Mount", [0xA0, 0x4D], x: 0.52, y: 0.63, behaviour: .tap, color: "A78BFA"),
        ]
        return t
    }

    static var media: OverlayTemplate {
        var t = OverlayTemplate(name: "Media")
        t.buttons = [
            key("⏯", [0x20], x: 0.44, y: 0.80, w: 0.12, behaviour: .tap, color: "2DD4BF"),
            key("⏪", [0x25], x: 0.30, y: 0.80, w: 0.12, behaviour: .tap),
            key("⏩", [0x27], x: 0.58, y: 0.80, w: 0.12, behaviour: .tap),
            key("Vol +", [0xAF], x: 0.88, y: 0.30, behaviour: .tap, color: "94A3B8"),
            key("Vol −", [0xAE], x: 0.88, y: 0.48, behaviour: .tap, color: "94A3B8"),
            key("Mute", [0x4D], x: 0.88, y: 0.66, behaviour: .tap, color: "94A3B8"),
            key("Full", [0x46], x: 0.03, y: 0.80, behaviour: .tap, color: "F59E0B"),
        ]
        return t
    }

    /// For the Android box: D-pad, OK, Back, Home, Play/Pause.
    static var tvRemote: OverlayTemplate {
        var t = OverlayTemplate(name: "TV Remote")
        let w = 0.09, h = 0.15
        t.buttons = [
            key("▲", [0x26], x: 0.78, y: 0.38, w: w, h: h, behaviour: .tap),
            key("◀", [0x25], x: 0.68, y: 0.55, w: w, h: h, behaviour: .tap),
            key("OK", [0x29], x: 0.78, y: 0.55, w: w, h: h, behaviour: .tap, color: "2DD4BF"),
            key("▶", [0x27], x: 0.88, y: 0.55, w: w, h: h, behaviour: .tap),
            key("▼", [0x28], x: 0.78, y: 0.72, w: w, h: h, behaviour: .tap),
            key("Back", [0xA6], x: 0.03, y: 0.55, w: w, h: h, behaviour: .tap, color: "F59E0B"),
            key("Home", [0xAC], x: 0.03, y: 0.72, w: w, h: h, behaviour: .tap, color: "A78BFA"),
            key("⏯", [0xB3], x: 0.13, y: 0.72, w: w, h: h, behaviour: .tap, color: "94A3B8"),
        ]
        return t
    }

    static var desktop: OverlayTemplate {
        var t = OverlayTemplate(name: "Desktop")
        t.buttons = [
            key("Esc", [0x1B], x: 0.02, y: 0.80, behaviour: .tap, color: "F87171"),
            key("Alt+Tab", [0xA4, 0x09], x: 0.12, y: 0.80, w: 0.12, behaviour: .tap),
            key("Win", [0x5B], x: 0.26, y: 0.80, behaviour: .tap),
            key("Copy", [0xA2, 0x43], x: 0.62, y: 0.80, behaviour: .tap, color: "2DD4BF"),
            key("Paste", [0xA2, 0x56], x: 0.72, y: 0.80, behaviour: .tap, color: "2DD4BF"),
            key("Undo", [0xA2, 0x5A], x: 0.82, y: 0.80, behaviour: .tap, color: "94A3B8"),
            key("Enter", [0x0D], x: 0.90, y: 0.62, w: 0.08, behaviour: .tap, color: "A78BFA"),
        ]
        return t
    }
}

// MARK: - Colours

extension Color {
    init(hex: String) {
        let v = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x38BDF8
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

enum OverlayPalette {
    static let colors: [(name: String, hex: String)] = [
        ("Blue", "38BDF8"), ("Teal", "2DD4BF"), ("Purple", "A78BFA"), ("Amber", "F59E0B"),
        ("Red", "F87171"), ("Green", "4ADE80"), ("Grey", "94A3B8"), ("White", "F1F5F9"),
    ]
}
