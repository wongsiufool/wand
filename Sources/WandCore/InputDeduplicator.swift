import Foundation

/// Collapses mirrored raw reports into logical presses (NEW-06, ARCH-06).
///
/// The Siri Remote reports one physical button on several HID interfaces (and sometimes on two
/// usages of one interface). Reports can arrive nested (A↓B↓A↑B↑) or one interface after the
/// other (A↓A↑B↓B↑). A single Bool per button turns the latter into two presses. Rules, per button:
///
/// - **down**: if the button is up, it starts a new press — unless the press just ended (within
///   `mirrorWindow`) and this source did *not* take part in it: then it is a late mirror of that
///   press. A source that already reported the press can only be re-pressing, so a fast genuine
///   double press never depends on the window.
/// - **up**: the first up from a source that is down ends the press (mirrors report the same
///   physical switch, so this is the release within mirror latency). Waiting for the *last* up
///   instead would leave the button stuck down whenever one mirror's up is lost — fatal for
///   press-and-hold (FEAT-01). Later ups from the other mirrors are absorbed.
/// - Ups from sources that never went down, and repeats while down, are ignored.
///
/// State is kept per **physical device + button** (NEW-01 / NFR-07): mirrors only ever come
/// from interfaces of the same remote, so the same button on two remotes is two presses.
public final class InputDeduplicator {
    public enum Disposition: Equatable {
        case logicalDown
        case logicalUp
        /// A duplicate of the current / just-ended press from another source. `spread` is the
        /// time since that press's logical edge (probe data for `mirrorWindow`).
        case mirror(spread: TimeInterval)
        case ignored
    }

    private struct ButtonState {
        var isDown = false
        /// Sources currently reporting down (includes late mirrors after the logical up).
        var downSources: Set<InputSource> = []
        /// Every source that reported down during the current / last press.
        var pressSources: Set<InputSource> = []
        var pressStart: TimeInterval = 0
        var lastUp: TimeInterval?
    }

    private struct Key: Hashable {
        let device: DeviceID
        let button: String
    }

    public let mirrorWindow: TimeInterval
    private var states: [Key: ButtonState] = [:]

    public init(mirrorWindow: TimeInterval = InputTuning.mirrorWindow) {
        self.mirrorWindow = mirrorWindow
    }

    public func isDown(_ button: String, device: DeviceID = .unspecified) -> Bool {
        states[Key(device: device, button: button)]?.isDown ?? false
    }

    /// Buttons currently logically down (on any device; a button held on two remotes is listed once).
    public var pressedButtons: [String] {
        Array(Set(states.filter { $0.value.isDown }.map(\.key.button))).sorted()
    }

    public func process(_ event: InputEvent) -> Disposition {
        let key = Key(device: event.device, button: event.button)
        var s = states[key] ?? ButtonState()
        defer { states[key] = s }
        let src = event.source

        switch event.phase {
        case .down:
            if s.isDown {
                guard !s.downSources.contains(src) else { return .ignored }   // repeat / dup report
                s.downSources.insert(src)
                s.pressSources.insert(src)
                return .mirror(spread: event.time - s.pressStart)
            }
            if let up = s.lastUp, event.time - up <= mirrorWindow, !s.pressSources.contains(src) {
                // Sequential delivery: this interface reports the press that just ended.
                s.downSources.insert(src)
                s.pressSources.insert(src)
                return .mirror(spread: event.time - s.pressStart)
            }
            s.isDown = true
            s.downSources = [src]
            s.pressSources = [src]
            s.pressStart = event.time
            s.lastUp = nil
            return .logicalDown

        case .up:
            guard s.downSources.remove(src) != nil else { return .ignored }
            if s.isDown {
                s.isDown = false
                s.lastUp = event.time
                return .logicalUp
            }
            return .mirror(spread: event.time - (s.lastUp ?? s.pressStart))
        }
    }

    /// One HID interface of `device` went away while the device stays (CX-04): forget it as a
    /// source of that device's presses. A press it was the only one still holding down ends
    /// (cause `.disconnected`) — its up can never arrive now; a press another interface still
    /// reports stays down.
    public func removeInterface(_ interface: UInt64, device: DeviceID, at time: TimeInterval) -> [InputLogicalEvent] {
        var ups: [InputLogicalEvent] = []
        for key in states.keys.filter({ $0.device == device }).sorted(by: { $0.button < $1.button }) {
            guard var s = states[key] else { continue }
            let gone = s.downSources.filter { $0.interfaceID == interface }
            guard !gone.isEmpty || s.pressSources.contains(where: { $0.interfaceID == interface }) else { continue }
            s.downSources.subtract(gone)
            s.pressSources = s.pressSources.filter { $0.interfaceID != interface }
            if s.isDown && s.downSources.isEmpty {
                s.isDown = false
                s.lastUp = time
                ups.append(InputLogicalEvent(button: key.button, phase: .up, time: time, cause: .disconnected, device: device))
            }
            states[key] = s
        }
        return ups
    }

    /// Every remote gone: end every press in progress (cause `.disconnected`) and forget all
    /// state, so stale reports that still trickle in afterwards cannot open or close anything.
    public func releaseAll(at time: TimeInterval) -> [InputLogicalEvent] {
        release(states.keys, at: time)
    }

    /// One remote gone: the same, for that device's presses only; other remotes are untouched.
    public func releaseAll(device: DeviceID, at time: TimeInterval) -> [InputLogicalEvent] {
        release(states.keys.filter { $0.device == device }, at: time)
    }

    private func release<Keys: Sequence>(_ keys: Keys, at time: TimeInterval) -> [InputLogicalEvent] where Keys.Element == Key {
        let keys = Array(keys)
        let ups = keys
            .filter { states[$0]?.isDown == true }
            .sorted { ($0.device, $0.button) < ($1.device, $1.button) }
            .map { InputLogicalEvent(button: $0.button, phase: .up, time: time, cause: .disconnected, device: $0.device) }
        keys.forEach { states[$0] = nil }
        return ups
    }
}
