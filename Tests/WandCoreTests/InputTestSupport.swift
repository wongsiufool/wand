import XCTest
import WandCore

/// Virtual `InputScheduler` driven off a `ManualClock`: nothing runs until the test advances
/// time, and tasks run in due order (ties in scheduling order) with the clock set to their due time.
final class InputManualScheduler: InputScheduler {
    private final class Task: InputScheduledTask {
        let due: TimeInterval
        let seq: Int
        var action: (() -> Void)?

        init(due: TimeInterval, seq: Int, action: @escaping () -> Void) {
            self.due = due
            self.seq = seq
            self.action = action
        }

        func cancel() { action = nil }
    }

    let clock: ManualClock
    private var tasks: [Task] = []
    private var seq = 0

    init(clock: ManualClock) { self.clock = clock }

    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> InputScheduledTask {
        seq += 1
        let task = Task(due: clock.now + max(0, delay), seq: seq, action: action)
        tasks.append(task)
        return task
    }

    var pendingCount: Int { tasks.filter { $0.action != nil }.count }

    /// Run every task due at or before `time`, then leave the clock at exactly `time`.
    func advance(to time: TimeInterval) {
        while let next = tasks
            .filter({ $0.action != nil && $0.due <= time + 1e-9 })
            .min(by: { ($0.due, $0.seq) < ($1.due, $1.seq) }) {
            tasks.removeAll { $0 === next }
            if next.due > clock.now { clock.now = next.due }
            let action = next.action
            next.action = nil
            action?()
        }
        tasks.removeAll { $0.action == nil }
        clock.now = time
    }
}

/// A pipeline wired to recorders. Times are absolute seconds on the virtual clock; `at(_:)`
/// moves time forward running due timers, `stall(to:)` moves it without running them (a busy
/// main thread).
final class InputHarness {
    let clock = ManualClock()
    let scheduler: InputManualScheduler
    let pipeline: InputPipeline

    var singles: [String: RemoteAction] = MappingResolver.defaultButtonMappings
    var doubles: [String: RemoteAction] = [:]
    /// Trigger modes by storage key ("siri", "double:siri").
    var modes: [String: TriggerMode] = [:]
    /// FEAT-02: when set, bindings come from this configuration for the `frontmost` app.
    var configuration: MappingConfiguration?
    var frontmost: String?
    /// The items performed (their snapshot data).
    private(set) var performedItems: [MappingItem] = []
    /// Hold output: "begin:siri=rightCmd", "end:unspecified/siri".
    private(set) var holdLog: [String] = []

    /// Actions performed, as "storageKey=action".
    private(set) var performed: [String] = []
    /// Mouse / click-state output, in order.
    private(set) var mouse: [String] = []
    /// Media resolutions, in order.
    private(set) var resolutions: [(ticket: Int, resolution: InputMediaKeyArbiter.Resolution)] = []
    private(set) var probes: [String] = []
    /// Volume-guard output (`onVolumeKey`), as "up=held" / "up=released".
    private(set) var volume: [String] = []

    init(configuration: InputPipeline.Configuration = InputPipeline.Configuration()) {
        let clock = self.clock
        let scheduler = InputManualScheduler(clock: clock)
        self.scheduler = scheduler
        pipeline = InputPipeline(configuration: configuration, clock: clock, scheduler: scheduler)
        pipeline.bindingLookup = { [unowned self] button, _ in
            // FEAT-02: with a configuration, bindings resolve for `frontmost` like the App's.
            if let config = self.configuration {
                return config.bindings(for: button, app: ActiveProfile.bundleID(frontmost: self.frontmost, own: "com.wand.app",
                                                                                 profiles: config.apps))
            }
            let single = InputBinding(action: self.singles[button] ?? .none, storageKey: button,
                                      mode: self.modes[button] ?? .tap)
            let doubleAction = self.doubles[button] ?? .none
            let double = doubleAction == .none
                ? nil
                : InputBinding(action: doubleAction, storageKey: MappingTarget.doubleClick(button).storageKey,
                               mode: self.modes[MappingTarget.doubleClick(button).storageKey] ?? .tap)
            return (single, double)
        }
        pipeline.onPerform = { [unowned self] in
            self.performed.append("\($0.storageKey)=\($0.action.rawValue)")
            self.performedItems.append($0.item)
        }
        pipeline.onHoldBegin = { [unowned self] b, _ in self.holdLog.append("begin:\(b.storageKey)=\(b.action.rawValue)") }
        pipeline.onHoldEnd = { [unowned self] h in self.holdLog.append("end:\(h)") }
        pipeline.onSelectDown = { [unowned self] in self.mouse.append("down") }
        pipeline.onSelectUp = { [unowned self] in self.mouse.append("up") }
        pipeline.onClickActiveChanged = { [unowned self] in self.mouse.append("active=\($0)") }
        pipeline.onVolumeKey = { [unowned self] in self.volume.append("\($0)=\($1 ? "held" : "released")") }
        pipeline.onMediaResolved = { [unowned self] in self.resolutions.append(($0, $1)) }
        pipeline.onProbe = { [unowned self] in self.probes.append($0) }
    }

    /// Connected remote with the NEW-04 swallow out of the way (tests of other rules).
    static func connected(configuration: InputPipeline.Configuration = InputPipeline.Configuration()) -> InputHarness {
        var config = configuration
        config.connectSwallow = .disabled
        let harness = InputHarness(configuration: config)
        harness.pipeline.connectionStarted()
        return harness
    }

    func at(_ time: TimeInterval) { scheduler.advance(to: time) }
    func stall(to time: TimeInterval) { clock.now = time }

    /// HID report from interface `iface` (one mirror = one interface).
    @discardableResult
    func hid(_ button: String, _ phase: InputPhase, iface: UInt64 = 1, usage: UInt32 = 0) -> InputDeduplicator.Disposition {
        pipeline.handleHID(source: .hid(interface: iface, usagePage: 0x0C, usage: usage), button: button, phase: phase)
    }

    /// A full press reported on each of `ifaces`, nested: all downs, then all ups `hold` later.
    func press(_ button: String, at time: TimeInterval, hold: TimeInterval = 0.08, ifaces: [UInt64] = [1, 2, 3]) {
        at(time)
        ifaces.forEach { hid(button, .down, iface: $0) }
        at(time + hold)
        ifaces.forEach { hid(button, .up, iface: $0) }
    }

    func media(_ button: String, _ phase: InputPhase, repeat isRepeat: Bool = false) -> InputMediaKeyArbiter.Verdict {
        pipeline.handleMediaKey(button: button, phase: phase, isRepeat: isRepeat)
    }

    func resolution(of verdict: InputMediaKeyArbiter.Verdict) -> InputMediaKeyArbiter.Resolution? {
        guard case .hold(let ticket) = verdict else { return nil }
        return resolutions.first { $0.ticket == ticket }?.resolution
    }

    /// Final fate of a media event: "pass"/"consume" immediately, or its resolution once held,
    /// or "held" while still undecided.
    func fate(_ verdict: InputMediaKeyArbiter.Verdict) -> String {
        switch verdict {
        case .pass: return "pass"
        case .consume: return "consume"
        case .hold:
            switch resolution(of: verdict) {
            case .consume?: return "consume"
            case .reinject?: return "reinject"
            case nil: return "held"
            }
        }
    }
}
