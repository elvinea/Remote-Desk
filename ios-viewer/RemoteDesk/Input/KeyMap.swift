import UIKit

/// Windows virtual-key codes: the common key language between the phone and hosts.
enum VK {
    static let backspace: UInt16 = 0x08
    static let tab: UInt16 = 0x09
    static let enter: UInt16 = 0x0D
    static let escape: UInt16 = 0x1B
    static let left: UInt16 = 0x25
    static let up: UInt16 = 0x26
    static let right: UInt16 = 0x27
    static let down: UInt16 = 0x28
    static let leftWin: UInt16 = 0x5B
    static let leftCtrl: UInt16 = 0xA2
    static let leftAlt: UInt16 = 0xA4
    static let delete: UInt16 = 0x2E
}

/// Maps Bluetooth/USB keyboard keys (HID usage codes, as iOS reports them) to Windows virtual-key codes.
enum KeyMap {
    static func vk(for keyCode: UIKeyboardHIDUsage) -> UInt16? {
        table[keyCode.rawValue]
    }

    private static let table: [Int: UInt16] = {
        var t: [Int: UInt16] = [:]
        // Letters a–z (HID 0x04–0x1D) → 'A'–'Z'
        for i in 0..<26 { t[0x04 + i] = UInt16(0x41 + i) }
        // Digits 1–9 (0x1E–0x26) → '1'–'9', 0 (0x27) → '0'
        for i in 0..<9 { t[0x1E + i] = UInt16(0x31 + i) }
        t[0x27] = 0x30
        // F1–F12 (0x3A–0x45) → 0x70–0x7B
        for i in 0..<12 { t[0x3A + i] = UInt16(0x70 + i) }
        // Keypad 1–9 (0x59–0x61) → 0x61–0x69, keypad 0 (0x62) → 0x60
        for i in 0..<9 { t[0x59 + i] = UInt16(0x61 + i) }
        t[0x62] = 0x60

        let rest: [(Int, UInt16)] = [
            (0x28, 0x0D), // Enter
            (0x29, 0x1B), // Escape
            (0x2A, 0x08), // Backspace
            (0x2B, 0x09), // Tab
            (0x2C, 0x20), // Space
            (0x2D, 0xBD), // -
            (0x2E, 0xBB), // =
            (0x2F, 0xDB), // [
            (0x30, 0xDD), // ]
            (0x31, 0xDC), // \
            (0x32, 0xDE), // # (non-US) — UK keyboards
            (0x33, 0xBA), // ;
            (0x34, 0xC0), // ' — on UK layout Windows calls this VK_OEM_3
            (0x35, 0xDF), // ` — UK layout VK_OEM_8
            (0x36, 0xBC), // ,
            (0x37, 0xBE), // .
            (0x38, 0xBF), // /
            (0x39, 0x14), // Caps Lock
            (0x46, 0x2C), // Print Screen
            (0x47, 0x91), // Scroll Lock
            (0x48, 0x13), // Pause
            (0x49, 0x2D), // Insert
            (0x4A, 0x24), // Home
            (0x4B, 0x21), // Page Up
            (0x4C, 0x2E), // Delete
            (0x4D, 0x23), // End
            (0x4E, 0x22), // Page Down
            (0x4F, 0x27), // Right
            (0x50, 0x25), // Left
            (0x51, 0x28), // Down
            (0x52, 0x26), // Up
            (0x53, 0x90), // Num Lock
            (0x54, 0x6F), // Keypad /
            (0x55, 0x6A), // Keypad *
            (0x56, 0x6D), // Keypad -
            (0x57, 0x6B), // Keypad +
            (0x58, 0x0D), // Keypad Enter
            (0x63, 0x6E), // Keypad .
            (0x64, 0xE2), // \ | (non-US, left of Z on UK keyboards)
            (0x65, 0x5D), // Menu
            (0xE0, 0xA2), // Left Ctrl
            (0xE1, 0xA0), // Left Shift
            (0xE2, 0xA4), // Left Alt
            (0xE3, 0x5B), // Left Cmd/Win
            (0xE4, 0xA3), // Right Ctrl
            (0xE5, 0xA1), // Right Shift
            (0xE6, 0xA5), // Right Alt
            (0xE7, 0x5C), // Right Cmd/Win
        ]
        for (hid, vk) in rest { t[hid] = vk }
        return t
    }()
}
