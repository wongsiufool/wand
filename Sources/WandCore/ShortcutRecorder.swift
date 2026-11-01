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

/// What the panel's shortcut recording field shows (design v2 ⑩): waiting, holding modifiers,
/// saved, cancelled. Fed the same events as `ShortcutRecorder` plus its outcome.
public struct ShortcutLearnField: Equatable {
    public enum Phase: Equatable {
        /// Not recording and nothing to report: the field is hidden.
        case hidden
        case waiting
        /// Modifier keys are down and nothing else yet; `heldKeys` are their key codes.
        case holding
        case saved
        case cancelled
    }

    public private(set) var phase: Phase = .hidden
    /// Modifier key codes currently held, in press order (left / right kept apart).
    public private(set) var heldKeys: [UInt16] = []

    public init() {}

    public var isRecording: Bool { phase == .waiting || phase == .holding }

    public mutating func start() {
        phase = .waiting
        heldKeys = []
    }

    public mutating func flagsChanged(keyCode: UInt16, modifiers: ShortcutModifiers) {
        guard isRecording else { return }
        if let modifier = ShortcutKeyCode.modifier(of: keyCode) {
            if modifiers.contains(modifier) {
                if !heldKeys.contains(keyCode) { heldKeys.append(keyCode) }
            } else {
                heldKeys.removeAll { $0 == keyCode }
            }
        }
        // A key whose modifier is no longer reported at all was released without its own event.
        heldKeys.removeAll { key in ShortcutKeyCode.modifier(of: key).map { !modifiers.contains($0) } ?? true }
        phase = heldKeys.isEmpty ? .waiting : .holding
    }

    public mutating func finish(_ outcome: ShortcutRecorder.Outcome) {
        switch outcome {
        case .pending: return
        case .recorded: phase = .saved
        case .cancelled: phase = .cancelled
        }
        heldKeys = []
    }

    /// Another key was selected: forget the field.
    public mutating func reset() {
        phase = .hidden
        heldKeys = []
    }

    /// The mapping of the selected input is now `action` (U2). A result ("Saved: ⌘K", or
    /// "not saved, still ⌘K") only describes a learned shortcut in effect, so it disappears once
    /// the mapping is anything else. A recording in progress is left alone; the learned
    /// shortcut itself stays stored for when the user switches back.
    public mutating func mappingChanged(to action: RemoteAction) {
        guard !isRecording, phase != .hidden, action != .learnedShortcut else { return }
        reset()
    }
}
