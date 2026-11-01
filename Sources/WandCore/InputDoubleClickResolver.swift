import Foundation

/// Single- vs double-click resolution for buttons that have a double-click mapping (NEW-07).
///
/// A first press is parked for `interval`; a second press of the same button inside it fires
/// the double binding, otherwise the single binding fires when the timer runs. Rules:
///
/// - Both bindings are snapshotted at the first press, so the parked click can only ever run
///   the action *and* data it was made with.
/// - `cancelAll` drops parked clicks without running them. The App calls it whenever the
///   mapping configuration changes (edit / reset) and when the frontmost app changes, so a
///   parked click never runs against a different mapping or a different focus (取消而非按旧动作执行).
/// - Decisions use event time, not callback order: a second press stamped `interval` or more
///   after the first is a new first press even if the timer has not run yet (main thread busy),
///   in which case the overdue single fires first.
/// - Buttons are independent; a third press after a double starts a new cycle.
/// - Remotes are independent (NFR-07): a press on one remote never pairs with a press of the
///   same button on another into a double click.
public final class InputDoubleClickResolver {
    private struct Key: Hashable {
        let device: DeviceID
        let button: String

        var holdID: InputHoldID { InputHoldID(device: device, button: button) }
    }

    private final class Pending {
        let single: InputBinding
        let double: InputBinding
        let time: TimeInterval
        var task: InputScheduledTask?

        init(single: InputBinding, double: InputBinding, time: TimeInterval) {
            self.single = single
            self.double = double
            self.time = time
        }
    }

    public let interval: TimeInterval
    private let clock: MonotonicClock
    private let scheduler: InputScheduler
    private var pending: [Key: Pending] = [:]

    /// A binding fires, for this press of this button on this remote (FEAT-01: a hold binding
    /// fired while the button is still down is held until its release).
    public var onFire: ((InputBinding, InputHoldID) -> Void)?
    /// A parked single click was dropped (binding, reason) — for logging.
    public var onDrop: ((InputBinding, String) -> Void)?

    public init(interval: TimeInterval = InputTuning.doubleClickInterval,
                clock: MonotonicClock,
                scheduler: InputScheduler) {
        self.interval = interval
        self.clock = clock
        self.scheduler = scheduler
    }

    public var hasPending: Bool { !pending.isEmpty }

    /// A logical press. `double == nil` means the button has no double-click mapping: fire now.
    public func press(button: String, device: DeviceID = .unspecified,
                      single: InputBinding, double: InputBinding?, at time: TimeInterval) {
        let key = Key(device: device, button: button)
        if let parked = pending.removeValue(forKey: key) {
            parked.task?.cancel()
            if time - parked.time < interval {
                onFire?(parked.double, key.holdID)
                return
            }
            // Overdue timer (main thread was busy): the first press was a single click.
            onFire?(parked.single, key.holdID)
        }
        guard let double else {
            onFire?(single, key.holdID)
            return
        }
        let parked = Pending(single: single, double: double, time: time)
        let delay = max(0, time + interval - clock.now)
        parked.task = scheduler.schedule(after: delay) { [weak self, weak parked] in
            guard let self, let parked, self.pending[key] === parked else { return }
            self.pending[key] = nil
            self.onFire?(parked.single, key.holdID)
        }
        pending[key] = parked
    }

    public func cancelAll(reason: String) {
        drop(Array(pending.keys), reason: reason)
    }

    /// Drop only the clicks parked by one remote (that remote went away).
    public func cancel(device: DeviceID, reason: String) {
        drop(pending.keys.filter { $0.device == device }, reason: reason)
    }

    private func drop(_ keys: [Key], reason: String) {
        let dropped = keys.sorted { ($0.device, $0.button) < ($1.device, $1.button) }.compactMap { pending.removeValue(forKey: $0) }
        for parked in dropped {
            parked.task?.cancel()
            onDrop?(parked.single, reason)
        }
    }
}
