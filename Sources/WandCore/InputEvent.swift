import Foundation

// 统一输入事件模型（NEW-05 / NEW-06 / ARCH-06）。
// The App turns IOHIDValue callbacks and NX_SYSDEFINED media-key events into these values and
// hands them to `InputPipeline`; everything downstream (dedup, source attribution, the
// connect filter, double-click, select click/drag) is pure and runs on an injected clock.

/// Press edge of a button report. Auto-repeat is a flag on `.down`, not a separate phase.
public enum InputPhase: String, Equatable {
    case down, up
}

/// Where a raw report came from. HID reports keep their interface *and* element identity: the
/// Siri Remote mirrors one physical button across several interfaces (and sometimes several
/// usages on one interface), and dedup needs to tell those mirrors apart from a re-press.
public enum InputSource: Hashable, CustomStringConvertible {
    /// One element on one opened HID interface. `interface` is any id that is stable while the
    /// interface is open (the App uses the IORegistry entry ID).
    case hid(interface: UInt64, usagePage: UInt32, usage: UInt32)
    /// The cghidEventTap media-key path. Carries no device identity — that is BUG-01.
    case mediaKeyTap

    /// The HID interface this source is an element of (nil for the media-key tap).
    public var interfaceID: UInt64? {
        if case let .hid(interface, _, _) = self { return interface }
        return nil
    }

    public var description: String {
        switch self {
        case let .hid(interface, page, usage):
            return String(format: "hid(if=0x%llX %X/%X)", interface, page, usage)
        case .mediaKeyTap:
            return "mediaKeyTap"
        }
    }
}

/// One raw report, as delivered. `time` is on the pipeline's `MonotonicClock`.
public struct InputEvent: Equatable {
    public var source: InputSource
    public var button: String
    public var phase: InputPhase
    /// Auto-repeat (media-key tap only — HID buttons report level changes, not repeats).
    public var isRepeat: Bool
    public var time: TimeInterval
    /// The physical remote the report came from (NEW-01 / NFR-07): presses are tracked per
    /// device + button, so two remotes pressing the same button are two presses.
    public var device: DeviceID

    public init(source: InputSource, button: String, phase: InputPhase, isRepeat: Bool = false,
                time: TimeInterval, device: DeviceID = .unspecified) {
        self.source = source
        self.button = button
        self.phase = phase
        self.isRepeat = isRepeat
        self.time = time
        self.device = device
    }
}

/// One edge of one *physical* press, after mirrors are collapsed: every press yields exactly
/// one `.down` and one `.up`, however many interfaces / paths reported it.
public struct InputLogicalEvent: Equatable {
    public enum Cause: Equatable {
        /// A real report from the remote.
        case physical
        /// Synthesized because the remote went away mid-press (断连规则：按住中的键一律补发 up).
        case disconnected
    }

    public var button: String
    public var phase: InputPhase
    public var time: TimeInterval
    public var cause: Cause
    /// The physical remote whose press this is.
    public var device: DeviceID

    public init(button: String, phase: InputPhase, time: TimeInterval, cause: Cause = .physical,
                device: DeviceID = .unspecified) {
        self.button = button
        self.phase = phase
        self.time = time
        self.cause = cause
        self.device = device
    }
}

/// What a press resolves to: the action plus the `MappingTarget.storageKey` that resolves its
/// side-table data (learned shortcut / text / app). Captured when the press is *made*, so a
/// press parked for double-click resolution never mixes old and new mappings (NEW-07).
public struct InputBinding: Equatable {
    public var action: RemoteAction
    public var storageKey: String
    /// FEAT-01: tap, or hold (held / repeated while the remote key is down).
    public var mode: TriggerMode
    /// FEAT-02: the whole item as resolved when the press was made (action, mode and data, from
    /// the profile in effect then): executing it never looks the mapping up again.
    public var item: MappingItem

    public init(item: MappingItem, storageKey: String) {
        self.item = item
        self.action = item.action
        self.storageKey = storageKey
        self.mode = item.effectiveMode
    }

    public init(action: RemoteAction, storageKey: String, mode: TriggerMode = .tap) {
        self.init(item: MappingItem(action: action, mode: mode), storageKey: storageKey)
    }
}

/// Timing parameters of the input pipeline. Values marked 待真机 are educated guesses that the
/// `🔬 probe` log lines exist to pin down (grep '🔬 probe' ~/Library/Logs/Wand/wand.log).
public enum InputTuning {
    /// NEW-06: how long after a press ends a *different* source's down is still taken as a late
    /// mirror of that press (sequential delivery A↓A↑B↓B↑). A source that already reported the
    /// press is never a mirror, so a fast genuine re-press does not depend on this. 待真机（probe: NEW-06 mirror spread）
    public static let mirrorWindow: TimeInterval = 0.05
    /// BUG-01, HID first: a media-key event within this long after the same button's HID edge
    /// is attributed to the remote. Costs no latency. Device log: mirrors arrive 0.3–13 ms after
    /// HID; 50 ms keeps the window in which a keyboard press of the same key can be mistaken
    /// for the remote's small (CX-01; it was 0.2 s). 待真机（probe: BUG-01 Δ）
    public static let mediaEvidenceWindow: TimeInterval = 0.05
    /// BUG-01, media key first (W): how long a media-key event is held waiting for the same
    /// button's HID edge before being re-injected to the system. Adds this much latency to
    /// keyboard media keys, and only while a remote is connected. 待真机（probe: BUG-01 Δ）
    public static let mediaHoldWindow: TimeInterval = 0.08
    /// Double-click window (unchanged from the old RemoteInputHandler).
    public static let doubleClickInterval: TimeInterval = 0.32
    /// NEW-15: `isClickActive` stays set this long after select is released, so the trackpad
    /// does not turn the end of a physical click into an extra tap (unchanged value).
    public static let clickActiveHold: TimeInterval = 0.1
    /// NEW-04: the "first press after connect" is swallowed only within this long after the
    /// first interface attaches. 待真机（probe: NEW-04）
    public static let connectSwallowWindow: TimeInterval = 2.0
}

// MARK: - Scheduling

/// A scheduled one-shot callback that can be cancelled.
public protocol InputScheduledTask: AnyObject {
    func cancel()
}

/// Delayed execution for the input state machines. Production runs on the main queue (same
/// thread as the HID and event-tap callbacks); tests drive a virtual scheduler off a `ManualClock`.
public protocol InputScheduler: AnyObject {
    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> InputScheduledTask
}

extension DispatchWorkItem: InputScheduledTask {}

/// Production scheduler: `DispatchQueue.main.asyncAfter`.
public final class InputMainQueueScheduler: InputScheduler {
    public init() {}

    public func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> InputScheduledTask {
        let work = DispatchWorkItem(block: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay), execute: work)
        return work
    }
}
