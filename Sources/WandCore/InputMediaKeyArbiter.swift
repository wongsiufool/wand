import Foundation

/// Decides, for every NX_SYSDEFINED media-key event the tap sees, whether it came from the
/// remote (consume it) or from a keyboard / anything else (let the system have it) — BUG-01.
///
/// The tap carries no device identity, and seizing the remote's interfaces does not stop its
/// media mirror (device log: every seized press still produced one, 0.3–13 ms after HID, with
/// the same stateID / pid / flags as a keyboard). Attribution therefore needs *evidence*: a
/// logical HID edge of the same button and phase from the remote. Rules (CX-01):
///
/// - Remote not connected → pass everything.
/// - **Counting**: one HID edge vouches for at most one media event, within `evidenceWindow`
///   (HID first) or `holdWindow` (media first: the event is held, the App keeps a copy and
///   returns nil, and it is re-injected unchanged when no edge comes). Any media event beyond
///   the remote's edges goes to the system. Two identical events of one key (keyboard and the
///   remote's mirror) thus always come out as "one consumed, one passed", whichever is which.
/// - **Ownership per press**: the remote and the system can hold the same key at once. A repeat
///   follows the one holder; with both holding it passes (a keyboard repeat is never eaten, at
///   the cost of letting a remote repeat through). A release with one holder follows it; with
///   both, it needs the remote's HID up edge to be consumed and otherwise goes to the system.
/// - While a held press is undecided, later events of that key queue behind it and resolve with it.
///
/// Known limit: when the remote produces a HID edge but no mirror (or a mirror later than the
/// window) and a keyboard press of the same key lands inside `evidenceWindow`, that keyboard
/// press is consumed. Without a device-identifying event field this cannot be told apart.
///
/// Media events never trigger mappings: the HID path is the only source of logical presses, so
/// "media first" or "HID first" can no longer fire an action twice (NEW-05), and the media path
/// can no longer bypass double-click. Cost: a remote press that reaches *only* the media path
/// (no HID callback at all, e.g. during the seize stagger right after connect) goes to the
/// system instead of the mapping.
public final class InputMediaKeyArbiter {
    public enum Verdict: Equatable {
        case pass
        case consume
        /// Decision deferred; the resolution arrives later through `onResolve` with this ticket.
        case hold(ticket: Int)
    }

    public enum Resolution: Equatable {
        /// Attributed to the remote: drop the held copy.
        case consume
        /// Not the remote's: post the held copy back to the system.
        case reinject
    }

    private struct EdgeKey: Hashable {
        let button: String
        let phase: InputPhase
    }

    /// Who is holding a key down, as far as the media path is concerned.
    private struct Holders {
        var remote = false
        var system = false
        var isEmpty: Bool { !remote && !system }
    }

    private final class HeldPress {
        let button: String
        let phase: InputPhase      // phase of the event that opened the hold
        let time: TimeInterval
        var tickets: [Int]
        var ended: Bool
        var task: InputScheduledTask?

        init(button: String, phase: InputPhase, time: TimeInterval, ticket: Int) {
            self.button = button
            self.phase = phase
            self.time = time
            self.tickets = [ticket]
            self.ended = phase == .up
        }
    }

    public let evidenceWindow: TimeInterval
    public let holdWindow: TimeInterval
    private let clock: MonotonicClock
    private let scheduler: InputScheduler

    public private(set) var isRemoteConnected = false
    public var onResolve: ((Int, Resolution) -> Void)?
    public var onProbe: ((String) -> Void)?

    /// Unclaimed HID edges (their times), oldest first.
    private var edges: [EdgeKey: [TimeInterval]] = [:]
    private var holders: [String: Holders] = [:]
    /// Remote releases consumed before their HID up edge arrived: that edge is absorbed, so it
    /// cannot vouch for a keyboard release afterwards.
    private var consumedUpsAwaitingEdge: [String: Int] = [:]
    private var held: [HeldPress] = []
    private var nextTicket = 1

    public init(evidenceWindow: TimeInterval = InputTuning.mediaEvidenceWindow,
                holdWindow: TimeInterval = InputTuning.mediaHoldWindow,
                clock: MonotonicClock,
                scheduler: InputScheduler) {
        self.evidenceWindow = evidenceWindow
        self.holdWindow = holdWindow
        self.clock = clock
        self.scheduler = scheduler
    }

    /// Number of media events currently held (test / diagnostics).
    public var heldCount: Int { held.reduce(0) { $0 + $1.tickets.count } }

    public func remoteConnected() {
        isRemoteConnected = true
    }

    /// Remote gone: nothing can vouch for held events any more, so hand them all back.
    public func remoteDisconnected() {
        isRemoteConnected = false
        let presses = held
        held.removeAll()
        holders.removeAll()
        edges.removeAll()
        consumedUpsAwaitingEdge.removeAll()
        for press in presses {
            press.task?.cancel()
            press.tickets.forEach { onResolve?($0, .reinject) }
        }
    }

    /// Record a logical HID edge from the remote; resolves a held media press it matches.
    public func noteHID(_ event: InputLogicalEvent) {
        guard event.cause == .physical else { return }
        if let index = held.firstIndex(where: { $0.button == event.button && $0.phase == event.phase }) {
            let press = held.remove(at: index)
            press.task?.cancel()
            if press.phase == .down && !press.ended { holders[press.button, default: Holders()].remote = true }
            if press.phase == .up { holders[press.button]?.remote = false }
            onProbe?(String(format: "BUG-01 media %@ %@ matched by HID %.1fms later (media first) → consume",
                            press.button, press.phase.rawValue, (event.time - press.time) * 1000))
            press.tickets.forEach { onResolve?($0, .consume) }
            return
        }
        if event.phase == .up, let waiting = consumedUpsAwaitingEdge[event.button] {
            consumedUpsAwaitingEdge[event.button] = waiting > 1 ? waiting - 1 : nil
            return
        }
        let key = EdgeKey(button: event.button, phase: event.phase)
        edges[key, default: []].append(event.time)
    }

    /// `time`: when the event happened (CX-10); nil means now. The hold timeout still runs from
    /// the moment of the call.
    public func handleMediaKey(button: String, phase: InputPhase, isRepeat: Bool, time: TimeInterval? = nil) -> Verdict {
        let now = time ?? clock.now
        guard isRemoteConnected else { return .pass }

        let continuing = isRepeat || phase == .up
        if continuing, let press = held.last(where: { $0.button == button && !$0.ended }) {
            let ticket = issueTicket()
            press.tickets.append(ticket)
            if phase == .up { press.ended = true }
            return .hold(ticket: ticket)
        }

        let current = holders[button] ?? Holders()
        if continuing && !current.isEmpty {
            if isRepeat && phase == .down {
                // One holder: follow it. Both: never eat the keyboard's repeat.
                return current.system ? .pass : .consume
            }
            // A release.
            if !current.system {
                holders[button] = nil
                if claimEdge(button: button, phase: .up, now: now) == nil {
                    consumedUpsAwaitingEdge[button, default: 0] += 1
                }
                return .consume
            }
            if !current.remote {
                holders[button] = nil
                return .pass
            }
            // Both hold it: the remote's release must show its HID up edge.
            if claimEdge(button: button, phase: .up, now: now) != nil {
                holders[button]?.remote = false
                onProbe?("BUG-01 media \(button) up with both holding: remote's HID up → consume")
                return .consume
            }
            return hold(button: button, phase: phase, isRepeat: false, now: now, note: "both holding, no remote HID up yet")
        }

        // A new press (or an orphan repeat / release): look for the remote's HID edge first.
        if let edgeTime = claimEdge(button: button, phase: phase, now: now) {
            if phase == .down { holders[button, default: Holders()].remote = true }
            onProbe?(String(format: "BUG-01 media %@ %@%@ %.1fms after HID (HID first) → consume",
                            button, phase.rawValue, isRepeat ? " repeat" : "", (now - edgeTime) * 1000))
            return .consume
        }
        return hold(button: button, phase: phase, isRepeat: isRepeat, now: now, note: nil)
    }

    /// Take the oldest unclaimed HID edge of `button` / `phase` still inside the evidence window.
    private func claimEdge(button: String, phase: InputPhase, now: TimeInterval) -> TimeInterval? {
        let key = EdgeKey(button: button, phase: phase)
        var list = (edges[key] ?? []).filter { now - $0 <= evidenceWindow }
        let claimed = list.isEmpty ? nil : list.removeFirst()
        edges[key] = list.isEmpty ? nil : list
        return claimed
    }

    private func hold(button: String, phase: InputPhase, isRepeat: Bool, now: TimeInterval, note: String?) -> Verdict {
        let ticket = issueTicket()
        let press = HeldPress(button: button, phase: phase, time: now, ticket: ticket)
        press.task = scheduler.schedule(after: holdWindow) { [weak self, weak press] in
            guard let self, let press else { return }
            self.timeout(press)
        }
        held.append(press)
        onProbe?("BUG-01 media \(button) \(phase.rawValue)\(isRepeat ? " repeat" : "") with no HID evidence (\(note ?? "no unclaimed edge in \(Int(evidenceWindow * 1000))ms")) → hold")
        return .hold(ticket: ticket)
    }

    private func timeout(_ press: HeldPress) {
        guard let index = held.firstIndex(where: { $0 === press }) else { return }
        held.remove(at: index)
        if press.phase == .down && !press.ended {
            holders[press.button, default: Holders()].system = true
        } else if press.phase == .up {
            holders[press.button]?.system = false
            if holders[press.button]?.isEmpty == true { holders[press.button] = nil }
        }
        onProbe?(String(format: "BUG-01 media %@ %@ no HID within %.0fms → reinject (%d event(s))",
                        press.button, press.phase.rawValue, holdWindow * 1000, press.tickets.count))
        press.tickets.forEach { onResolve?($0, .reinject) }
    }

    private func issueTicket() -> Int {
        defer { nextTicket += 1 }
        return nextTicket
    }
}
