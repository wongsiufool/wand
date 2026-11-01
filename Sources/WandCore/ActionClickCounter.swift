import Foundation

/// `mouseEventClickState` for synthetic clicks (BUG-07). A press within the system double-click
/// interval of the previous press, near it and with the same button, continues the run (2 =
/// double, 3 = triple, …); anything else starts over at 1. A drag ends the run.
public struct ActionClickCounter {
    /// How far (points) the cursor may move between presses of one run.
    public static let defaultMaxDistance: Double = 6

    public var maxDistance: Double
    private var last: (time: TimeInterval, x: Double, y: Double, button: ActionMouseButton, count: Int)?

    public init(maxDistance: Double = ActionClickCounter.defaultMaxDistance) {
        self.maxDistance = maxDistance
    }

    /// Register a press and return its click count. `interval` is the current system
    /// double-click interval (`NSEvent.doubleClickInterval`), read at each press.
    public mutating func press(_ button: ActionMouseButton, x: Double, y: Double,
                               at time: TimeInterval, interval: TimeInterval) -> Int {
        var count = 1
        if let last = last, last.button == button, time - last.time <= interval, time >= last.time,
           hypot(x - last.x, y - last.y) <= maxDistance {
            count = last.count + 1
        }
        last = (time, x, y, button, count)
        return count
    }

    /// Forget the run (after a drag): the next press is a single click.
    public mutating func reset() {
        last = nil
    }
}
