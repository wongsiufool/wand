import Foundation

// 动作执行（ARCH-05 / ARCH-01）。
// What a mapped action turns into, as plain data: the App's ActionExecutor posts these as
// CGEvents, in order, on one serial queue. Expanding an action here keeps the key-down / key-up
// pairing and ordering testable without CoreGraphics.

/// Modifier flags. Raw values equal `CGEventFlags` so the App converts with `rawValue`.
public struct ActionModifiers: OptionSet, Hashable {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let shift = ActionModifiers(rawValue: 0x0002_0000)
    public static let control = ActionModifiers(rawValue: 0x0004_0000)
    public static let option = ActionModifiers(rawValue: 0x0008_0000)
    public static let command = ActionModifiers(rawValue: 0x0010_0000)
    public static let function = ActionModifiers(rawValue: 0x0080_0000)
}

public enum ActionMouseButton: Equatable {
    case left, right
}

/// One synthetic input event, or a pause between events.
public enum ActionEvent: Equatable {
    case key(code: UInt16, down: Bool, modifiers: ActionModifiers)
    /// A modifier-only state change (Fn / Globe has no key down / up).
    case flagsChanged(code: UInt16, modifiers: ActionModifiers)
    /// A key event carrying text instead of a key code (`keyboardSetUnicodeString`).
    case text(utf16: [UInt16], down: Bool)
    /// A mouse button at the cursor position the executor is given; `clickCount` is the
    /// `mouseEventClickState` (BUG-07).
    case mouse(button: ActionMouseButton, down: Bool, clickCount: Int)
    /// Wait on the executor queue before the next event (never on the main thread).
    case pause(TimeInterval)
}

/// Mac virtual key codes used by the action table (Carbon `kVK_*`; WandCore has no Carbon).
public enum ActionKeyCode {
    public static let returnKey: UInt16 = 0x24
    public static let tab: UInt16 = 0x30
    public static let space: UInt16 = 0x31
    public static let delete: UInt16 = 0x33
    public static let escape: UInt16 = 0x35
    public static let command: UInt16 = 0x37
    public static let shift: UInt16 = 0x38
    public static let option: UInt16 = 0x3A
    public static let control: UInt16 = 0x3B
    public static let rightCommand: UInt16 = 0x36
    public static let rightShift: UInt16 = 0x3C
    public static let rightOption: UInt16 = 0x3D
    public static let rightControl: UInt16 = 0x3E
    public static let function: UInt16 = 0x3F
    public static let forwardDelete: UInt16 = 0x75
    public static let pageUp: UInt16 = 0x74
    public static let pageDown: UInt16 = 0x79
    public static let leftArrow: UInt16 = 0x7B
    public static let rightArrow: UInt16 = 0x7C
    public static let downArrow: UInt16 = 0x7D
    public static let upArrow: UInt16 = 0x7E
    /// The flag a modifier key sets (left and right alike); nil for other keys. Fn is not here:
    /// it needs flagsChanged events (`ActionSequence.functionTap`).
    public static func modifierFlag(of code: UInt16) -> ActionModifiers? {
        switch code {
        case command, rightCommand: return .command
        case shift, rightShift: return .shift
        case option, rightOption: return .option
        case control, rightControl: return .control
        default: return nil
        }
    }

    /// F1…F12 (not contiguous).
    public static let functionKeys: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]

    /// ANSI (US QWERTY) position of each letter: the fallback when no layout lookup is possible.
    public static let ansiLetters: [Character: UInt16] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "k": 0x28,
        "n": 0x2D, "m": 0x2E,
    ]

    /// Keypad keys, never chosen for a character (they type digits / operators, not letters).
    public static let keypad: Set<UInt16> = [0x41, 0x43, 0x45, 0x47, 0x4B, 0x4C, 0x4E, 0x51, 0x52, 0x53,
                                              0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C]
}

/// Event sequences for the primitive actions. Every down has its up in the same sequence, so
/// posting one sequence as a unit on a serial queue keeps them paired and ordered.
public enum ActionSequence {
    /// Hold between the down and the up of a synthetic press (was a main-thread usleep).
    public static let pressHold: TimeInterval = 0.010
    /// Hold for a text chunk's key events.
    public static let textHold: TimeInterval = 0.005

    public static func keyTap(_ code: UInt16, modifiers: ActionModifiers = []) -> [ActionEvent] {
        [.key(code: code, down: true, modifiers: modifiers), .pause(pressHold),
         .key(code: code, down: false, modifiers: modifiers)]
    }

    /// A modifier key pressed and released alone (e.g. Right Command for push-to-talk). The
    /// release carries no flags, so nothing is left held.
    public static func modifierTap(_ code: UInt16, modifier: ActionModifiers) -> [ActionEvent] {
        [.key(code: code, down: true, modifiers: modifier), .pause(pressHold),
         .key(code: code, down: false, modifiers: [])]
    }

    /// Fn / Globe: macOS treats it as a modifier, so it is a pair of flagsChanged events.
    public static func functionTap() -> [ActionEvent] {
        [.flagsChanged(code: ActionKeyCode.function, modifiers: .function), .pause(pressHold),
         .flagsChanged(code: ActionKeyCode.function, modifiers: [])]
    }

    public static func click(_ button: ActionMouseButton, count: Int) -> [ActionEvent] {
        [.mouse(button: button, down: true, clickCount: count), .pause(pressHold),
         .mouse(button: button, down: false, clickCount: count)]
    }

    /// Shift pressed, Return tapped with Shift held, Shift released: a line break in apps where
    /// Return sends (FEAT-11). Shift is released in the same sequence, never left down.
    public static func shiftReturn() -> [ActionEvent] {
        [.key(code: ActionKeyCode.shift, down: true, modifiers: .shift)]
            + keyTap(ActionKeyCode.returnKey, modifiers: .shift)
            + [.key(code: ActionKeyCode.shift, down: false, modifiers: [])]
    }

    /// Custom text (BUG-08): each chunk is one text key down / up; newlines are Return taps, or
    /// Shift+Return (FEAT-11); the suffix key, if any, comes after the last chunk and is never
    /// affected by the newline mode.
    public static func text(_ segments: [ActionTextSegment], suffix: UInt16? = nil,
                            newline: TextNewlineMode = .return) -> [ActionEvent] {
        var events: [ActionEvent] = []
        for segment in segments {
            switch segment {
            case .chunk(let utf16):
                events += [.text(utf16: utf16, down: true), .pause(textHold), .text(utf16: utf16, down: false)]
            case .newline:
                events += newline == .shiftReturn ? shiftReturn() : keyTap(ActionKeyCode.returnKey)
            }
        }
        if let suffix = suffix { events += keyTap(suffix) }
        return events
    }
}
