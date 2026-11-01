import Foundation

/// The remote's input path from raw reports to actions, as one injectable component (replaces
/// the `RemoteInputHandler.lastProcessedButton/Time` globals — ARCH-06). Single-threaded: the
/// App calls it from the main thread, which is also where its scheduler fires.
///
///     HID report ─▶ InputDeduplicator ─▶ logical down/up ─┬─▶ InputMediaKeyArbiter (evidence)
///                                                         ├─▶ InputConnectFilter (NEW-04)
///                                                         ├─▶ "select" → InputSelectClickState
///                                                         └─▶ others   → InputDoubleClickResolver → onPerform
///     media-key event ─▶ InputMediaKeyArbiter ─▶ pass / consume / hold → onMediaResolved
///
/// Disconnect rule (断连规则): every button still logically down gets a synthesized up
/// (cause `.disconnected`) — select releases the mouse immediately — and parked double-click
/// singles are dropped, not run. Held media events are handed back to the system.
///
/// Several remotes (D3 / NFR-07): presses, double clicks and the NEW-04 connect filter are per
/// `DeviceID`. Shared outputs (the select drag, each volume key's revert guard) are held per
/// `(DeviceID, button)` (`InputSharedHolds`): only the first press and the last release reach
/// `onSelectDown/Up` and `onVolumeKey`. `interfaceRemoved(_:device:)` ends the presses that
/// only the removed interface was holding (CX-04). `remoteDisconnected(device:)` applies the disconnect rule to that remote only;
/// when it was the last one connected, the whole pipeline resets as for `remoteDisconnected()`.
/// The single-remote API (`connectionStarted()`, `handleHID` without a device) uses
/// `DeviceID.unspecified`.
public final class InputPipeline {
    public struct Configuration: Equatable {
        public var mirrorWindow = InputTuning.mirrorWindow
        public var mediaEvidenceWindow = InputTuning.mediaEvidenceWindow
        public var mediaHoldWindow = InputTuning.mediaHoldWindow
        public var doubleClickInterval = InputTuning.doubleClickInterval
        public var clickActiveHold = InputTuning.clickActiveHold
        public var connectSwallow = InputConnectSwallowPolicy.default

        public init() {}
    }

    /// The button hard-wired to click / drag (its mapping is locked to leftClick).
    public static let selectButton = "select"

    public typealias BindingLookup = (_ button: String, _ device: DeviceID) -> (single: InputBinding, double: InputBinding?)

    /// Current bindings of a button on a remote, read once when a press is made: the snapshot
    /// the press (its tap, its parked click, its hold) runs with, whatever changes afterwards.
    public var bindingLookup: BindingLookup = { button, _ in (InputBinding(action: .none, storageKey: button), nil) }
    public var onPerform: ((InputBinding) -> Void)?
    /// FEAT-01: a hold binding went down for this press (held / repeated until `onHoldEnd`).
    public var onHoldBegin: ((InputBinding, InputHoldID) -> Void)?
    /// The press holding it ended: its release, a disconnect, or `releaseAllHolds()`.
    public var onHoldEnd: ((InputHoldID) -> Void)?
    public var onSelectDown: (() -> Void)?
    public var onSelectUp: (() -> Void)?
    public var onClickActiveChanged: ((Bool) -> Void)?
    /// A remote volume key is now held by some remote (true) / by none any more (false).
    public var onVolumeKey: ((VolumeDirection, Bool) -> Void)?
    /// A held media-key event (ticket from `handleMediaKey`) was resolved.
    public var onMediaResolved: ((Int, InputMediaKeyArbiter.Resolution) -> Void)?
    /// `🔬 probe` lines (hardware facts still to be confirmed) and ordinary debug lines.
    public var onProbe: ((String) -> Void)?
    public var onDebug: ((String) -> Void)?

    public let configuration: Configuration
    private let clock: MonotonicClock
    private let dedup: InputDeduplicator
    private let arbiter: InputMediaKeyArbiter
    private let resolver: InputDoubleClickResolver
    private let select: InputSelectClickState
    /// NEW-04 filter of each connected remote (armed when its first interface attaches).
    private var connectFilters: [DeviceID: InputConnectFilter] = [:]
    /// Presses the connect filter swallowed; their release is swallowed too.
    private var swallowed: Set<DeviceButton> = []
    /// Who holds the select drag and the volume keys.
    private var holds = InputSharedHolds()

    /// FEAT-10 (D8): the remote's volume keys adjust the Mac's volume instead of running their
    /// mappings — no binding, no revert guard, their media events go to the system. Decided per
    /// press, at its down:
    /// - a press made while this is on is the system's to its release (switching back does not
    ///   arm the guard mid-press, and its release triggers nothing);
    /// - turning it on while a mapped press is held releases that key's guard at once (the
    ///   press's later release does not release it twice); a hold binding of that press still
    ///   ends at its release, as any press's does.
    public var volumeKeysAdjustSystem = false {
        didSet { if volumeKeysAdjustSystem != oldValue { volumeKeyModeChanged() } }
    }
    /// Volume presses made while `volumeKeysAdjustSystem` was on, until their release.
    private var systemVolumePresses: Set<DeviceButton> = []
    /// Presses holding a hold binding (FEAT-01), until their release.
    private var activeHolds: [InputHoldID: InputBinding] = [:]
    /// Remotes between `connectionStarted(device:)` and `remoteDisconnected(device:)`.
    public private(set) var connectedDevices: Set<DeviceID> = []

    private struct DeviceButton: Hashable {
        let device: DeviceID
        let button: String
    }

    public init(configuration: Configuration = Configuration(), clock: MonotonicClock, scheduler: InputScheduler) {
        self.configuration = configuration
        self.clock = clock
        dedup = InputDeduplicator(mirrorWindow: configuration.mirrorWindow)
        arbiter = InputMediaKeyArbiter(evidenceWindow: configuration.mediaEvidenceWindow,
                                       holdWindow: configuration.mediaHoldWindow,
                                       clock: clock, scheduler: scheduler)
        resolver = InputDoubleClickResolver(interval: configuration.doubleClickInterval, clock: clock, scheduler: scheduler)
        select = InputSelectClickState(hold: configuration.clickActiveHold, scheduler: scheduler)

        resolver.onFire = { [weak self] binding, holder in self?.fire(binding, holder) }
        resolver.onDrop = { [weak self] binding, reason in
            self?.onDebug?("⏱ dropped pending single click \(binding.storageKey) → \(binding.action.rawValue) (\(reason))")
        }
        select.onMouseDown = { [weak self] in self?.onSelectDown?() }
        select.onMouseUp = { [weak self] in self?.onSelectUp?() }
        select.onClickActiveChanged = { [weak self] in self?.onClickActiveChanged?($0) }
        arbiter.onResolve = { [weak self] in self?.onMediaResolved?($0, $1) }
        arbiter.onProbe = { [weak self] in self?.onProbe?($0) }
    }

    /// A binding fires for a press: a hold binding while its button is still down starts a hold
    /// (a double click's second press, or a click bypassing the resolver); anything else taps.
    private func fire(_ binding: InputBinding, _ holder: InputHoldID) {
        if binding.mode == .hold, dedup.isDown(holder.button, device: holder.device), activeHolds[holder] == nil {
            activeHolds[holder] = binding
            onHoldBegin?(binding, holder)
        } else {
            onPerform?(binding)
        }
    }

    /// Presses holding something right now.
    public var heldCount: Int { activeHolds.count }

    /// Sleep, quit, a permission change: end every hold (the executor releases its ledger).
    public func releaseAllHolds() {
        let holders = activeHolds.keys.sorted { $0.description < $1.description }
        activeHolds.removeAll()
        holders.forEach { onHoldEnd?($0) }
    }

    public var isRemoteConnected: Bool { arbiter.isRemoteConnected }
    public var isSelectPressed: Bool { select.isPressed }
    public var isClickActive: Bool { select.isClickActive }

    // MARK: - Lifecycle

    /// The first interface of a remote's connection is attached.
    public func connectionStarted(device: DeviceID = .unspecified) {
        connectedDevices.insert(device)
        let filter = connectFilters[device] ?? InputConnectFilter(policy: configuration.connectSwallow)
        filter.arm(at: clock.now)
        connectFilters[device] = filter
        arbiter.remoteConnected()
    }

    /// Every remote is gone (idempotent). Returns the synthesized ups.
    @discardableResult
    public func remoteDisconnected() -> [InputLogicalEvent] {
        let ups = dedup.releaseAll(at: clock.now)
        for up in ups { deliver(up) }
        select.release(immediate: true)
        resolver.cancelAll(reason: "remote disconnected")
        arbiter.remoteDisconnected()
        connectFilters.removeAll()
        swallowed.removeAll()
        systemVolumePresses.removeAll()
        holds.removeAll()
        releaseAllHolds()
        connectedDevices.removeAll()
        return ups
    }

    /// One remote is gone (idempotent): its held buttons get their synthesized up and its parked
    /// single clicks are dropped; other remotes keep their presses. The last remote leaving
    /// resets everything (`remoteDisconnected()`). Returns the synthesized ups.
    @discardableResult
    public func remoteDisconnected(device: DeviceID) -> [InputLogicalEvent] {
        connectedDevices.remove(device)
        guard !connectedDevices.isEmpty else { return remoteDisconnected() }
        let ups = dedup.releaseAll(device: device, at: clock.now)
        for up in ups { deliver(up) }
        resolver.cancel(device: device, reason: "remote \(device) disconnected")
        connectFilters[device] = nil
        swallowed = swallowed.filter { $0.device != device }
        return ups
    }

    /// One HID interface of a remote that is still connected went away: presses only it was
    /// holding get their synthesized up (a mouse button held through it is released). Returns them.
    @discardableResult
    public func interfaceRemoved(_ interface: UInt64, device: DeviceID) -> [InputLogicalEvent] {
        let ups = dedup.removeInterface(interface, device: device, at: clock.now)
        for up in ups { deliver(up) }
        return ups
    }

    /// Mappings edited / reset, or the frontmost app changed: drop parked single clicks.
    public func configurationChanged(reason: String) {
        resolver.cancelAll(reason: reason)
    }

    // MARK: - Input

    /// A raw HID button report. `time` is when it happened (the report's own timestamp on this
    /// clock, CX-10); nil or later than now means now. The disposition is returned for logging.
    @discardableResult
    public func handleHID(source: InputSource, button: String, phase: InputPhase,
                          device: DeviceID = .unspecified, time: TimeInterval? = nil) -> InputDeduplicator.Disposition {
        let now = eventTime(time)
        let disposition = dedup.process(InputEvent(source: source, button: button, phase: phase, time: now, device: device))
        switch disposition {
        case .logicalDown:
            deliver(InputLogicalEvent(button: button, phase: .down, time: now, device: device), from: source)
        case .logicalUp:
            deliver(InputLogicalEvent(button: button, phase: .up, time: now, device: device), from: source)
        case .mirror(let spread):
            onProbe?(String(format: "NEW-06 mirror %@ %@ from %@ +%.1fms after the press edge",
                            button, phase.rawValue, source.description, spread * 1000))
        case .ignored:
            break
        }
        return disposition
    }

    /// A media-key event from the event tap (already mapped to a remote button name); `time`
    /// as for `handleHID`.
    public func handleMediaKey(button: String, phase: InputPhase, isRepeat: Bool,
                               time: TimeInterval? = nil) -> InputMediaKeyArbiter.Verdict {
        // FEAT-10: volume media events are never intercepted while the keys adjust the Mac.
        if volumeKeysAdjustSystem, Self.volumeDirection(button) != nil { return .pass }
        return arbiter.handleMediaKey(button: button, phase: phase, isRepeat: isRepeat, time: eventTime(time))
    }

    private func volumeKeyModeChanged() {
        onDebug?("FEAT-10 volume keys → \(volumeKeysAdjustSystem ? "Mac volume" : "mappings")")
        resolver.cancelAll(reason: "volume key mode changed")
        guard volumeKeysAdjustSystem else { return }
        for button in ["volumeUp", "volumeDown"] {
            guard let direction = Self.volumeDirection(button) else { continue }
            var released = false
            for device in holds.holders(of: button) where holds.release(button, device: device) { released = true }
            if released { onVolumeKey?(direction, false) }
        }
    }

    /// When an event happened: its own time, never later than now.
    private func eventTime(_ time: TimeInterval?) -> TimeInterval {
        let now = clock.now
        return time.map { min($0, now) } ?? now
    }

    // MARK: - Logical events

    /// `source`: the report that produced the edge (nil for synthesized ones), for probe lines.
    private func deliver(_ event: InputLogicalEvent, from source: InputSource? = nil) {
        arbiter.noteHID(event)
        let button = event.button
        let key = DeviceButton(device: event.device, button: button)
        switch event.phase {
        case .down:
            switch connectFilters[event.device]?.firstPress(at: event.time) ?? .notArmed {
            case .notArmed:
                break
            case .swallow(let since):
                onProbe?(String(format: "NEW-04 swallowed first press after connect: %@ from %@ (%.0fms after connect)",
                                button, source?.description ?? "?", since * 1000))
                swallowed.insert(key)
                return
            case .pass(let since):
                onProbe?(String(format: "NEW-04 first press after connect NOT swallowed (policy %@): %@ from %@ (%.0fms after connect)",
                                configuration.connectSwallow.isEnabled ? "on" : "off", button, source?.description ?? "?", since * 1000))
            }
            if volumeKeysAdjustSystem, Self.volumeDirection(button) != nil {
                systemVolumePresses.insert(key)
                return
            }
            if let direction = Self.volumeDirection(button), holds.press(button, device: event.device) {
                onVolumeKey?(direction, true)
            }
            if button == Self.selectButton {
                if holds.press(button, device: event.device) { select.press() }
            } else {
                let bindings = bindingLookup(button, event.device)
                if bindings.single.mode == .hold {
                    // Constraint 1: a held click acts on press — it cannot wait for a second
                    // press, so the double click is not consulted.
                    fire(bindings.single, InputHoldID(device: event.device, button: button))
                } else {
                    resolver.press(button: button, device: event.device,
                                   single: bindings.single, double: bindings.double, at: event.time)
                }
            }
        case .up:
            if swallowed.remove(key) != nil { return }
            if systemVolumePresses.remove(key) != nil { return }
            if let direction = Self.volumeDirection(button), holds.release(button, device: event.device) {
                onVolumeKey?(direction, false)
            }
            if button == Self.selectButton, holds.release(button, device: event.device) {
                select.release(immediate: event.cause == .disconnected)
            }
            let holder = InputHoldID(device: event.device, button: button)
            if activeHolds.removeValue(forKey: holder) != nil { onHoldEnd?(holder) }
            // Other buttons act on press only; their release matters once FEAT-01 (hold) lands.
        }
    }

    private static func volumeDirection(_ button: String) -> VolumeDirection? {
        switch button {
        case "volumeUp": return .up
        case "volumeDown": return .down
        default: return nil
        }
    }
}
