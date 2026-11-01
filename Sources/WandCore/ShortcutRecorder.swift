import Foundation

// "Learn shortcut" key capture (NEW-11), independent of AppKit: the panel feeds it keyDown /
// flagsChanged events and stores what it records in the existing LearnedShortcut format.
//
// Rules:
// - Holding modifiers records nothing; "modifiers + key" records the combination on the key's
//   keyDown (Cmd+K, Cmd+Shift+K).
// - One modifier pressed and released alone, with no other key or modifier in between, records
//   that modifier by its own key code, so left and right stay distinct (Right Command).
// - Two modifiers held together and released without a key records nothing (abandoned);
//   learning goes on.
// - Esc cancels, with or without modifiers, and is never recorded.
// - Key repeats are ignored. Caps Lock is not a modifier here and is ignored.

/// Modifier state of an event (device-independent).
public struct ShortcutModifiers: OptionSet, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control = ShortcutModifiers(rawValue: 1 << 0)
    public static let option = ShortcutModifiers(rawValue: 1 << 1)
    public static let shift = ShortcutModifiers(rawValue: 1 << 2)
    public static let command = ShortcutModifiers(rawValue: 1 << 3)
    public static let function = ShortcutModifiers(rawValue: 1 << 4)
}

/// Carbon virtual key codes the recorder needs (kVK_*), so WandCore stays free of Carbon.
public enum ShortcutKeyCode {
    public static let escape: UInt16 = 0x35
    public static let command: UInt16 = 0x37
    public static let shift: UInt16 = 0x38
    public static let capsLock: UInt16 = 0x39
    public static let option: UInt16 = 0x3A
    public static let control: UInt16 = 0x3B
    public static let rightShift: UInt16 = 0x3C
    public static let rightOption: UInt16 = 0x3D
    public static let rightControl: UInt16 = 0x3E
    public static let function: UInt16 = 0x3F
    public static let rightCommand: UInt16 = 0x36

    /// The modifier a modifier key sets, nil for any other key (Caps Lock included).
    public static func modifier(of keyCode: UInt16) -> ShortcutModifiers? {
        switch keyCode {
        case command, rightCommand: return .command
        case shift, rightShift: return .shift
        case option, rightOption: return .option
        case control, rightControl: return .control
        case function: return .function
        default: return nil
        }
    }
}

public final class ShortcutRecorder {
    public enum Event: Equatable {
        case keyDown(keyCode: UInt16, modifiers: ShortcutModifiers, isRepeat: Bool)
        /// A modifier key went down or up; `modifiers` is the state after the change.
        case flagsChanged(keyCode: UInt16, modifiers: ShortcutModifiers)
    }

    public struct Shortcut: Equatable {
        public var keyCode: UInt16
        public var modifiers: ShortcutModifiers
        /// The shortcut is a lone modifier key (`keyCode` says which, left or right).
        public var isModifierOnly: Bool

        public init(keyCode: UInt16, modifiers: ShortcutModifiers, isModifierOnly: Bool) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.isModifierOnly = isModifierOnly
        }
    }

    public enum Outcome: Equatable {
        /// Keep learning (and swallow the event).
        case pending
        case cancelled
        case recorded(Shortcut)
    }

    /// Modifier keys currently held (by key code), as seen since learning began.
    private var held: Set<UInt16> = []
    /// The only modifier pressed in the current hold, while nothing else has joined it.
    private var lone: UInt16?
    public private(set) var isFinished = false

    public init() {}

    public func handle(_ event: Event) -> Outcome {
        guard !isFinished else { return .pending }
        switch event {
        case let .keyDown(keyCode, modifiers, isRepeat):
            if keyCode == ShortcutKeyCode.escape { return finish(.cancelled) }
            guard !isRepeat else { return .pending }
            if ShortcutKeyCode.modifier(of: keyCode) != nil || keyCode == ShortcutKeyCode.capsLock { return .pending }
            return finish(.recorded(Shortcut(keyCode: keyCode, modifiers: modifiers, isModifierOnly: false)))

        case let .flagsChanged(keyCode, modifiers):
            guard let flag = ShortcutKeyCode.modifier(of: keyCode) else { return .pending }
            if held.contains(keyCode) {
                held.remove(keyCode)
                guard held.isEmpty else { return .pending }
                defer { lone = nil }
                if lone == keyCode {
                    return finish(.recorded(Shortcut(keyCode: keyCode, modifiers: flag, isModifierOnly: true)))
                }
                return .pending   // several modifiers held, then all released: abandoned
            }
            guard modifiers.contains(flag) else {
                // Release of a key held since before learning began.
                if held.isEmpty { lone = nil }
                return .pending
            }
            // Lone only if nothing else is down, including modifiers held since before learning.
            lone = held.isEmpty && modifiers.subtracting(flag).isEmpty ? keyCode : nil
            held.insert(keyCode)
            return .pending
        }
    }

    private func finish(_ outcome: Outcome) -> Outcome {
        isFinished = true
        return outcome
    }
}
