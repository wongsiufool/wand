import Foundation

// FEAT-01: press-and-hold. A mapping is "tap" (one press of the target on the remote's press)
// or "hold" (target down while the remote key is down — push-to-talk); direction and paging
// actions hold as "repeat" (repeated at the system key-repeat rate). Audit constraints 1–5:
// hold and double-click exclude each other; a ledger releases what a press pressed (not the
// current mapping) and everything on disconnect / sleep / quit / permission change; two
// remote keys on one modifier never release it early; repeats are scheduled explicitly.

/// How a mapping fires. Only `.hold` is stored; a missing entry is `.tap`.
public enum TriggerMode: String, Equatable {
    case tap, hold
}

/// Which remote key is holding something: one physical press of one button on one remote.
public struct InputHoldID: Hashable, CustomStringConvertible {
    public let device: DeviceID
    public let button: String

    public init(device: DeviceID, button: String) {
        self.device = device
        self.button = button
    }

    public var description: String { "\(device)/\(button)" }
}

/// One key (or mouse button) the ledger can hold down.
public enum HoldKey: Hashable {
    case key(UInt16)
    case modifier(UInt16, ActionModifiers)
    case function
    case mouse(ActionMouseButton)
}

public enum ActionHold {
    public enum Capability: Equatable {
        /// Held down while the remote key is down.
        case hold
        /// Repeated while the remote key is down (shown as "Repeat").
        case repeating
        /// Text and app actions cannot be held.
        case none
    }

    public static func capability(_ action: RemoteAction) -> Capability {
        switch action {
        case .customText, .openApp, .none: return .none
        case .up, .down, .left, .right, .pageUp, .pageDown,
             .cursorUp, .cursorDown, .cursorLeft, .cursorRight: return .repeating
        default: return .hold
        }
    }

    /// The mode a stored mode really means for an action (hold is ignored where unavailable).
    public static func effectiveMode(_ mode: TriggerMode, for action: RemoteAction) -> TriggerMode {
        capability(action) == .none ? .tap : mode
    }

    /// What the panel tags a binding with: "Hold" / "Repeat", nothing for a tap.
    public enum Tag: Hashable { case hold, repeating }

    public static func tag(_ mode: TriggerMode, for action: RemoteAction) -> Tag? {
        guard effectiveMode(mode, for: action) == .hold else { return nil }
        return capability(action) == .repeating ? .repeating : .hold
    }

    /// Constraint 1: a held click fires on press, so the key's double click cannot be waited
    /// for — the inspector disables it and the pipeline skips double-click resolution.
    public static func blocksDoubleClick(singleMode: TriggerMode, singleAction: RemoteAction) -> Bool {
        effectiveMode(singleMode, for: singleAction) == .hold
    }

    /// A learned lone modifier saved as a tap (push-to-talk dictation wants it held): the
    /// inspector suggests switching to hold.
    public static func suggestsHold(learnedKeyCode keyCode: UInt16?, mode: TriggerMode) -> Bool {
        guard mode == .tap, let keyCode = keyCode else { return false }
        return keyCode == ActionKeyCode.function || ActionKeyCode.modifierFlag(of: keyCode) != nil
    }

    /// Words of a search for voice input (design ② "搜到语音类动作时默认切到「按住」").
    public static let voiceQueryWords = ["语音", "听写", "voice", "dictation", "dictate"]

    /// The action picker's search is for voice input: it contains a voice word, or is the start
    /// of one (at least two characters, or one CJK character).
    public static func isVoiceQuery(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return false }
        let longEnough = q.count >= 2 || q.unicodeScalars.contains { $0.value > 0x2E80 }
        return voiceQueryWords.contains { q.contains($0) || (longEnough && $0.hasPrefix(q)) }
    }

    /// The keys to hold for a tap command (derived from it, so keyboard-layout resolution and
    /// learned key codes are shared): its modifiers first (as left modifier keys), then the key
    /// itself; a lone modifier holds that physical modifier; Fn holds the function flag; a
    /// click holds the mouse button. nil for commands that cannot be held.
    public static func keys(for command: ActionCommand) -> [HoldKey]? {
        switch command {
        case .click(let button):
            return [.mouse(button)]
        case .events(let events):
            guard let first = events.first else { return nil }
            switch first {
            case let .key(code, true, modifiers):
                if let own = ActionKeyCode.modifierFlag(of: code) {
                    return modifierKeys(modifiers.subtracting(own)) + [.modifier(code, own)]
                }
                return modifierKeys(modifiers) + [.key(code)]
            case .flagsChanged(ActionKeyCode.function, _):
                return [.function]
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private static func modifierKeys(_ modifiers: ActionModifiers) -> [HoldKey] {
        var keys: [HoldKey] = []
        if modifiers.contains(.control) { keys.append(.modifier(ActionKeyCode.control, .control)) }
        if modifiers.contains(.option) { keys.append(.modifier(ActionKeyCode.option, .option)) }
        if modifiers.contains(.shift) { keys.append(.modifier(ActionKeyCode.shift, .shift)) }
        if modifiers.contains(.command) { keys.append(.modifier(ActionKeyCode.command, .command)) }
        if modifiers.contains(.function) { keys.append(.function) }
        return keys
    }
}

/// The "already pressed" ledger (audit constraint 2). Each holder's keys are recorded at its
/// press and released at its release — whatever the mapping says by then. Keys are counted, so
/// two remote keys held on the same modifier send one down and one up: the first release does
/// not let go while the other is still held. Not thread-safe: drive it from one queue.
public final class HoldLedger {
    private var counts: [HoldKey: Int] = [:]
    private var holders: [InputHoldID: [HoldKey]] = [:]

    public init() {}

    public var isEmpty: Bool { holders.isEmpty }
    public func isHolding(_ holder: InputHoldID) -> Bool { holders[holder] != nil }

    /// The modifier flags of everything held right now.
    public var flags: ActionModifiers {
        var flags: ActionModifiers = []
        for (key, count) in counts where count > 0 {
            switch key {
            case .modifier(_, let flag): flags.formUnion(flag)
            case .function: flags.insert(.function)
            default: break
            }
        }
        return flags
    }

    /// `holder` presses `keys`: the downs to post (keys already held by another holder send none).
    public func press(_ holder: InputHoldID, keys: [HoldKey]) -> [ActionEvent] {
        guard holders[holder] == nil else { return [] }
        holders[holder] = keys
        var events: [ActionEvent] = []
        for key in keys {
            counts[key, default: 0] += 1
            if counts[key] == 1 { events.append(event(for: key, down: true)) }
        }
        return events
    }

    /// `holder` lets go: the ups for what it pressed, in reverse, skipping keys someone else
    /// still holds.
    public func release(_ holder: InputHoldID) -> [ActionEvent] {
        guard let keys = holders.removeValue(forKey: holder) else { return [] }
        var events: [ActionEvent] = []
        for key in keys.reversed() {
            let left = (counts[key] ?? 1) - 1
            counts[key] = left > 0 ? left : nil
            if left <= 0 { events.append(event(for: key, down: false)) }
        }
        return events
    }

    /// Disconnect, sleep, quit, permission change: let go of everything.
    public func releaseAll() -> [ActionEvent] {
        let all = holders.keys.sorted { $0.description < $1.description }
        return all.flatMap(release)
    }

    /// The event for a key edge, carrying the flags as they are after the edge.
    private func event(for key: HoldKey, down: Bool) -> ActionEvent {
        switch key {
        case .key(let code): return .key(code: code, down: down, modifiers: flags)
        case .modifier(let code, _): return .key(code: code, down: down, modifiers: flags)
        case .function: return .flagsChanged(code: ActionKeyCode.function, modifiers: flags)
        case .mouse(let button): return .mouse(button: button, down: down, clickCount: 1)
        }
    }
}

/// Repeats while held (audit constraint 3: a synthetic key-down does not auto-repeat): fires
/// on press, again after `initialDelay`, then every `interval`, until released. Delay and
/// interval come from the system keyboard settings (NSEvent.keyRepeatDelay / keyRepeatInterval).
public final class HoldRepeater {
    private let scheduler: InputScheduler
    private var tasks: [InputHoldID: InputScheduledTask] = [:]
    private var generation: [InputHoldID: Int] = [:]

    public init(scheduler: InputScheduler) {
        self.scheduler = scheduler
    }

    public var isEmpty: Bool { tasks.isEmpty }

    public func begin(_ holder: InputHoldID, initialDelay: TimeInterval, interval: TimeInterval, fire: @escaping () -> Void) {
        end(holder)
        let g = (generation[holder] ?? 0) + 1
        generation[holder] = g
        fire()
        schedule(holder, after: initialDelay, interval: max(interval, 0.01), generation: g, fire: fire)
    }

    private func schedule(_ holder: InputHoldID, after delay: TimeInterval, interval: TimeInterval, generation g: Int,
                          fire: @escaping () -> Void) {
        tasks[holder] = scheduler.schedule(after: delay) { [weak self] in
            guard let self = self, self.generation[holder] == g, self.tasks[holder] != nil else { return }
            fire()
            self.schedule(holder, after: interval, interval: interval, generation: g, fire: fire)
        }
    }

    public func end(_ holder: InputHoldID) {
        tasks.removeValue(forKey: holder)?.cancel()
    }

    public func endAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }
}

/// The action picker's trigger-mode footer (FEAT-01 D1, design QA F3). It starts at the
/// target's mode (the inspector's value) and is only a pending value: a voice search switches
/// it to Hold until the search changes again (unless the user chose a mode meanwhile), and it
/// is written only together with a picked action — closing the picker (esc, click outside)
/// leaves the target's mode as it was.
public struct PickerTriggerMode: Equatable {
    public private(set) var mode: TriggerMode
    /// The "voice input usually uses Hold … switched for you" tip is showing.
    public private(set) var showsVoiceTip = false
    private let initial: TriggerMode
    private var autoSwitched = false

    public init(initial: TriggerMode) {
        self.initial = initial
        mode = initial
    }

    public mutating func searchChanged(_ query: String) {
        let voice = ActionHold.isVoiceQuery(query)
        if voice, mode == .tap, !autoSwitched {
            mode = .hold
            autoSwitched = true
        } else if !voice, autoSwitched {
            mode = initial
            autoSwitched = false
        }
        showsVoiceTip = voice && autoSwitched
    }

    /// The user clicked a segment: their choice stands, the tip goes.
    public mutating func choose(_ mode: TriggerMode) {
        self.mode = mode
        autoSwitched = false
        showsVoiceTip = false
    }

    /// The mode to write when the picker closes: with a picked action, the pending mode if it
    /// differs from the target's; nil (leave it) when nothing was picked or "Not set" was.
    public func modeToWrite(picked: RemoteAction?) -> TriggerMode? {
        guard let picked = picked, picked != .none, mode != initial else { return nil }
        return mode
    }
}
