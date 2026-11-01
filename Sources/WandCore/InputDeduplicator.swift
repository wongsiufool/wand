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

    public let mirrorWindow: TimeInterval
    private var states: [String: ButtonState] = [:]

    public init(mirrorWindow: TimeInterval = InputTuning.mirrorWindow) {
        self.mirrorWindow = mirrorWindow
    }

    public func isDown(_ button: String) -> Bool { states[button]?.isDown ?? false }

    /// Buttons currently logically down.
    public var pressedButtons: [String] { states.filter { $0.value.isDown }.map(\.key).sorted() }

    public func process(_ event: InputEvent) -> Disposition {
        var s = states[event.button] ?? ButtonState()
        defer { states[event.button] = s }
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

    /// Remote gone: end every press in progress (cause `.disconnected`) and forget all state, so
    /// stale reports that still trickle in afterwards cannot open or close anything.
    public func releaseAll(at time: TimeInterval) -> [InputLogicalEvent] {
        let ups = pressedButtons.map {
            InputLogicalEvent(button: $0, phase: .up, time: time, cause: .disconnected)
        }
        states.removeAll()
        return ups
    }
}
