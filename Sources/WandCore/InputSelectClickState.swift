import Foundation

/// The center (select) button: mouseDown on press, mouseUp on release, plus the
/// `isClickActive` flag the trackpad reads to avoid turning a physical click into an extra tap.
///
/// NEW-15: `isClickActive` is cleared `hold` seconds after release by a delayed task. Each press
/// bumps a generation and cancels that task, and the task re-checks generation + pressed state,
/// so a release's cleanup can never clear the flag of a newer press.
public final class InputSelectClickState {
    public let hold: TimeInterval
    private let scheduler: InputScheduler
    private var generation = 0
    private var clearTask: InputScheduledTask?

    public private(set) var isPressed = false
    public private(set) var isClickActive = false

    public var onMouseDown: (() -> Void)?
    public var onMouseUp: (() -> Void)?
    public var onClickActiveChanged: ((Bool) -> Void)?

    public init(hold: TimeInterval = InputTuning.clickActiveHold, scheduler: InputScheduler) {
        self.hold = hold
        self.scheduler = scheduler
    }

    public func press() {
        guard !isPressed else { return }
        generation += 1
        clearTask?.cancel()
        clearTask = nil
        isPressed = true
        setClickActive(true)
        onMouseDown?()
    }

    /// `immediate`: the remote went away — release and clear the flag now (no grace period).
    public func release(immediate: Bool = false) {
        guard isPressed else { return }
        isPressed = false
        if immediate {
            clearTask?.cancel()
            clearTask = nil
            setClickActive(false)
            onMouseUp?()
            return
        }
        onMouseUp?()
        let gen = generation
        clearTask = scheduler.schedule(after: hold) { [weak self] in
            guard let self, self.generation == gen, !self.isPressed else { return }
            self.clearTask = nil
            self.setClickActive(false)
        }
    }

    private func setClickActive(_ active: Bool) {
        guard isClickActive != active else { return }
        isClickActive = active
        onClickActiveChanged?(active)
    }
}
