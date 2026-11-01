import Foundation

/// Decides, for every NX_SYSDEFINED media-key event the tap sees, whether it came from the
/// remote (consume it) or from a keyboard / anything else (let the system have it) — BUG-01.
///
/// The tap carries no device identity, so attribution needs *evidence*: a logical HID edge of
/// the same button and phase from the remote. A time window can only correlate, so the rule is
/// kept narrow — remote connected, same button, same phase, and one HID edge vouches for at
/// most one media event:
///
/// - Remote not connected → pass everything.
/// - HID first: a matching unclaimed HID edge within `evidenceWindow` → consume.
/// - Media first: hold the event (the App keeps a copy and returns nil to the system) for up to
///   `holdWindow`. A matching HID edge in time → consume; otherwise → re-inject it unchanged.
/// - Repeats and the release follow the verdict of their press: a keyboard key that was handed
///   back keeps passing, a remote key keeps being consumed. While a press is still held, its
///   later events queue behind it and resolve with it, in order.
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

    private enum Owner { case remote, system }

    private struct EdgeKey: Hashable {
        let button: String
        let phase: InputPhase
    }

    private struct Edge {
        var time: TimeInterval
        var claimed: Bool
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

    private var lastHID: [EdgeKey: Edge] = [:]
    private var activePress: [String: Owner] = [:]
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
        activePress.removeAll()
        lastHID.removeAll()
        for press in presses {
            press.task?.cancel()
            press.tickets.forEach { onResolve?($0, .reinject) }
        }
    }

    /// Record a logical HID edge from the remote; resolves a held media press it matches.
    public func noteHID(_ event: InputLogicalEvent) {
        guard event.cause == .physical else { return }
        let key = EdgeKey(button: event.button, phase: event.phase)
        if let index = held.firstIndex(where: { $0.button == event.button && $0.phase == event.phase }) {
            let press = held.remove(at: index)
            press.task?.cancel()
            lastHID[key] = Edge(time: event.time, claimed: true)
            if press.phase == .down && !press.ended { activePress[press.button] = .remote }
            onProbe?(String(format: "BUG-01 media %@ %@ matched by HID %.1fms later (media first) → consume",
                            press.button, press.phase.rawValue, (event.time - press.time) * 1000))
            press.tickets.forEach { onResolve?($0, .consume) }
            return
        }
        lastHID[key] = Edge(time: event.time, claimed: false)
    }

    public func handleMediaKey(button: String, phase: InputPhase, isRepeat: Bool) -> Verdict {
        let now = clock.now
        guard isRemoteConnected else { return .pass }

        let continuing = isRepeat || phase == .up
        if continuing, let press = held.last(where: { $0.button == button && !$0.ended }) {
            let ticket = issueTicket()
            press.tickets.append(ticket)
            if phase == .up { press.ended = true }
            return .hold(ticket: ticket)
        }
        if continuing, let owner = activePress[button] {
            if phase == .up { activePress[button] = nil }
            return owner == .remote ? .consume : .pass
        }
        if !continuing {
            // A fresh down: whatever press of this key was still open has ended unseen.
            activePress[button] = nil
            held.filter { $0.button == button }.forEach { $0.ended = true }
        }

        // A new press (or an orphan repeat / release): look for the remote's HID edge first.
        let key = EdgeKey(button: button, phase: phase)
        let lastEdgeAge = lastHID[key].map { now - $0.time }
        if let edge = lastHID[key], !edge.claimed, now - edge.time <= evidenceWindow {
            lastHID[key]?.claimed = true
            if phase == .down { activePress[button] = .remote }
            onProbe?(String(format: "BUG-01 media %@ %@%@ %.1fms after HID (HID first) → consume",
                            button, phase.rawValue, isRepeat ? " repeat" : "", (now - edge.time) * 1000))
            return .consume
        }

        let ticket = issueTicket()
        let press = HeldPress(button: button, phase: phase, time: now, ticket: ticket)
        press.task = scheduler.schedule(after: holdWindow) { [weak self, weak press] in
            guard let self, let press else { return }
            self.timeout(press)
        }
        held.append(press)
        let ageText = lastEdgeAge.map { String(format: "last HID edge %.1fms ago", $0 * 1000) } ?? "no HID edge"
        onProbe?("BUG-01 media \(button) \(phase.rawValue)\(isRepeat ? " repeat" : "") with no HID evidence (\(ageText)) → hold")
        return .hold(ticket: ticket)
    }

    private func timeout(_ press: HeldPress) {
        guard let index = held.firstIndex(where: { $0 === press }) else { return }
        held.remove(at: index)
        if press.phase == .down && !press.ended { activePress[press.button] = .system }
        onProbe?(String(format: "BUG-01 media %@ %@ no HID within %.0fms → reinject (%d event(s))",
                        press.button, press.phase.rawValue, holdWindow * 1000, press.tickets.count))
        press.tickets.forEach { onResolve?($0, .reinject) }
    }

    private func issueTicket() -> Int {
        defer { nextTicket += 1 }
        return nextTicket
    }
}
