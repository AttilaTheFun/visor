// The Mac's voice shortcut (docs/voice-input.md): a key and its modifiers,
// as Carbon's hot keys take them; ⌥Space unless the person chose another
// (Settings › General › Voice), or none. Kept in UserDefaults.

import Carbon.HIToolbox
import Foundation

struct VoiceShortcutKey: Equatable, Codable {
    /// The virtual key code (kVK_…).
    var keyCode: UInt32
    /// Carbon's modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    var modifiers: UInt32

    static let standard = VoiceShortcutKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

    static let defaultsKey = "VisorVoiceShortcut"
    static let offKey = "VisorVoiceShortcutOff"

    /// The person's, ⌥Space if they chose none; nil when turned off.
    static var current: VoiceShortcutKey? {
        get {
            if UserDefaults.standard.bool(forKey: offKey) { return nil }
            guard let data = UserDefaults.standard.data(forKey: defaultsKey),
                  let kept = try? JSONDecoder().decode(VoiceShortcutKey.self, from: data) else { return standard }
            return kept
        }
        set {
            UserDefaults.standard.set(newValue == nil, forKey: offKey)
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: defaultsKey)
            }
        }
    }

    /// As the menu and Settings show it: ⌃⌥⇧⌘ then the key.
    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        default:
            if let number = functionKeys.firstIndex(of: Int(code)) { return "F\(number + 1)" }
            if let letter = Self.letters[Int(code)] { return letter }
            return "Key \(code)"
        }
    }

    /// F1 to F20, in order (their key codes aren't).
    static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                               kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    private static let letters: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
    ]

    /// From an NSEvent's modifier flags (a key recorded in Settings).
    static func carbonModifiers(command: Bool, option: Bool, control: Bool, shift: Bool) -> UInt32 {
        (command ? UInt32(cmdKey) : 0) | (option ? UInt32(optionKey) : 0) | (control ? UInt32(controlKey) : 0) | (shift ? UInt32(shiftKey) : 0)
    }
}
