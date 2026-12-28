import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

extension ModifierFlags {
    /// Extracts relevant shortcut modifiers from AppKit `NSEvent.ModifierFlags`.
    nonisolated init(nsFlags: NSEvent.ModifierFlags) {
        var result: ModifierFlags = []
        if nsFlags.contains(.control) { result.insert(.control) }
        if nsFlags.contains(.option) { result.insert(.option) }
        if nsFlags.contains(.shift) { result.insert(.shift) }
        if nsFlags.contains(.command) { result.insert(.command) }
        self = result
    }
}

/// Translates physical virtual macOS `CGKeyCode` values live according to the active
/// keyboard layout (including German QWERTZ) into readable keycap labels such as `⌘Ö`,
/// `⌘Ä`, `R`, `T`, `⌃←`, or `F5`.
///
/// Physical `CGKeyCode` values stay unchanged in configuration so bindings remain stable
/// while the UI always  reflects the currently active input source.
///
/// `@MainActor` is required because Carbon HIToolbox (`TISCopyCurrentKeyboardInputSource`,
/// `UCKeyTranslate`, and `LMGetKbdType`) requires main-thread affinity.
@MainActor
enum KeyCodeFormatter {
    static func format(keyCode: UInt16, modifiers: ModifierFlags) -> String {
        modifiers.displaySymbols + keyLabel(for: keyCode)
    }

    static func format(combo: KeyCombo) -> String {
        format(keyCode: combo.keyCode, modifiers: combo.modifiers)
    }

    /// Returns layout-appropriate default key codes for Safari/Finder back/forward shortcuts:
    /// `⌘Ö` / `⌘Ä` on German QWERTZ layouts, otherwise `⌘[` / `⌘]`.
    static func safariFinderBackForwardPresetKeyCodes() -> (back: UInt16, forward: UInt16) {
        if keyLabel(for: UInt16(kVK_ANSI_Semicolon)).caseInsensitiveCompare("Ö") == .orderedSame {
            return (UInt16(kVK_ANSI_Semicolon), UInt16(kVK_ANSI_Quote))
        }
        return (UInt16(kVK_ANSI_LeftBracket), UInt16(kVK_ANSI_RightBracket))
    }

    static func keyLabel(for keyCode: UInt16) -> String {
        if let special = specialKeyLabels[Int(keyCode)] {
            return special
        }
        if let translated = translateWithCurrentLayout(keyCode: keyCode), !translated.isEmpty {
            return translated.uppercased()
        }
        return "Key \(keyCode)"
    }

    private static func translateWithCurrentLayout(keyCode: UInt16) -> String? {
        guard let inputSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let rawLayoutData = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData)
        else {
            return nil
        }

        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayoutData).takeUnretainedValue()
        guard let bytePtr = CFDataGetBytePtr(layoutData) else {
            return nil
        }

        var deadKeyState: UInt32 = 0
        var actualLength: Int = 0
        var unicodeBuffer = [UniChar](repeating: 0, count: 4)

        let status = bytePtr.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layoutPtr in
            UCKeyTranslate(
                layoutPtr,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                unicodeBuffer.count,
                &actualLength,
                &unicodeBuffer
            )
        }

        guard status == noErr, actualLength > 0 else {
            return nil
        }

        let text = String(utf16CodeUnits: unicodeBuffer, count: actualLength)
            .trimmingCharacters(in: .controlCharacters)
        return text.isEmpty ? nil : text
    }

    private static let specialKeyLabels: [Int: String] = [
        kVK_Return: "↩",
        kVK_Tab: "⇥",
        kVK_Space: "Space",
        kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋",
        kVK_LeftArrow: "←",
        kVK_RightArrow: "→",
        kVK_UpArrow: "↑",
        kVK_DownArrow: "↓",
        kVK_Home: "↖",
        kVK_End: "↘",
        kVK_PageUp: "⇞",
        kVK_PageDown: "⇟",
        kVK_Help: "Help",
        kVK_CapsLock: "⇪",
        kVK_ANSI_KeypadEnter: "⌤",
        kVK_ANSI_KeypadClear: "Clear",
        kVK_ANSI_KeypadEquals: "Num =",
        kVK_ANSI_KeypadDivide: "Num /",
        kVK_ANSI_KeypadMultiply: "Num *",
        kVK_ANSI_KeypadMinus: "Num -",
        kVK_ANSI_KeypadPlus: "Num +",
        kVK_ANSI_KeypadDecimal: "Num ,",
        kVK_ANSI_Keypad0: "Num 0",
        kVK_ANSI_Keypad1: "Num 1",
        kVK_ANSI_Keypad2: "Num 2",
        kVK_ANSI_Keypad3: "Num 3",
        kVK_ANSI_Keypad4: "Num 4",
        kVK_ANSI_Keypad5: "Num 5",
        kVK_ANSI_Keypad6: "Num 6",
        kVK_ANSI_Keypad7: "Num 7",
        kVK_ANSI_Keypad8: "Num 8",
        kVK_ANSI_Keypad9: "Num 9",
        kVK_F1: "F1",
        kVK_F2: "F2",
        kVK_F3: "F3",
        kVK_F4: "F4",
        kVK_F5: "F5",
        kVK_F6: "F6",
        kVK_F7: "F7",
        kVK_F8: "F8",
        kVK_F9: "F9",
        kVK_F10: "F10",
        kVK_F11: "F11",
        kVK_F12: "F12",
        kVK_F13: "F13",
        kVK_F14: "F14",
        kVK_F15: "F15",
        kVK_F16: "F16",
        kVK_F17: "F17",
        kVK_F18: "F18",
        kVK_F19: "F19",
        kVK_F20: "F20",
    ]
}

@MainActor
extension ButtonAction {
    /// Live summary formatted for the currently active keyboard layout.
    var liveSummary: String {
        switch self {
        case .passthrough:
            return String(localized: "Standard (Maus)")
        case .disabled:
            return String(localized: "Deaktiviert")
        case let .keyCombo(combo, mode):
            let formatted = KeyCodeFormatter.format(combo: combo)
            if mode == .hold {
                return String(localized: "\(formatted) (halten)")
            }
            return formatted
        }
    }

    /// Live short label formatted for diagram status chips using the active keyboard layout.
    var liveShortSummary: String {
        switch self {
        case .passthrough: String(localized: "Standard")
        case .disabled: String(localized: "Aus")
        case let .keyCombo(combo, _): KeyCodeFormatter.format(combo: combo)
        }
    }
}
