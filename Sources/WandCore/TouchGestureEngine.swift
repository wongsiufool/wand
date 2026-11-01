import Foundation

// Trackpad gesture logic, lifted out of TouchHandler so it runs on simulated frames
// (BUG-06 / NEW-14 / NEW-21; cursor feel pinned by tests). Single-threaded: the App runs it
// on one serial queue through `TouchFrameRouter` (BUG-04).

/// One contact of a MultitouchSupport frame. Positions are normalized (0…1, y up), as Float
/// because that is what the framework reports and what the centroid has always been summed in.
public struct TouchContact: Equatable {
    public var x: Float
    public var y: Float
    /// `MTTouchState` raw value.
    public var state: Int

    public init(x: Float, y: Float, state: Int = TouchContact.touching) {
        self.x = x
        self.y = y
        self.state = state
    }

    public static let makeTouch = 3
    public static let touching = 4

    /// Only MakeTouch / Touching contacts count (hover, break, linger and out-of-range don't).
    public var isActive: Bool { state == Self.makeTouch || state == Self.touching }
}

/// One callback's worth of contacts. `time`: monotonic seconds, sampled when it arrived.
public struct TouchFrame: Equatable {
    public var contacts: [TouchContact]
    public var time: TimeInterval

    public init(contacts: [TouchContact], time: TimeInterval) {
        self.contacts = contacts
        self.time = time
    }
}

/// What a frame asks the App to do (on the main thread).
public enum TouchOutput: Equatable {
    /// Cursor delta in points (y down), before CursorController's sensitivity / acceleration.
    case moveCursor(dx: Double, dy: Double)
    /// Scroll wheel deltas in pixels: `dy` is wheel 1, `dx` wheel 2 (CGEvent sign convention).
    case scroll(dx: Int32, dy: Int32)
    /// Tap-to-click candidate. The App still checks the physical click and the user toggle.
    case tap
    /// Multi-finger pinch-in (fires once per touch session).
    case pinch(fingers: Int, peakSpread: Double, spread: Double)
}

public struct TouchGestureConfiguration {
    /// Normalized delta → cursor points. 500 since the original Mavrick port; pinned by tests.
    public var cursorScale: Double = 500
    /// Normalized delta → scroll pixels (ScrollSpeed.scale).
    public var scrollScale: Double = 150
    public var tapMaxDuration: TimeInterval = 0.22
    /// Largest distance (normalized) the centroid may stray from where the touch began.
    public var tapMaxDistance: Double = 0.07
    // Multi-finger pinch-in: scale-free, each contact's mean distance to the centroid
    // ("spread") must collapse to a fraction of its peak. ≥3 fingers because the small
    // trackpad reports a 4th contact unreliably.
    public var pinchMinFingers = 3
    public var pinchMinPeakSpread: Double = 0.03
    public var pinchCollapseRatio: Double = 0.55
    /// System "natural scrolling" (`com.apple.swipescrolldirection`), read when each
    /// two-finger scroll begins so a change in System Settings applies to the next scroll.
    public var isNaturalScrolling: () -> Bool = { false }

    public init() {}
}

/// Accumulates fractional scroll so slow scrolls still move (BUG-06). The remainder carries
/// over between frames; when the direction reverses it is dropped, so a leftover fraction of
/// the old direction can never produce a step the wrong way or delay the reversal.
public struct TouchScrollAccumulator: Equatable {
    public private(set) var remainder: Double = 0

    public init() {}

    public mutating func add(_ delta: Double) -> Int32 {
        if delta != 0, remainder != 0, (delta > 0) != (remainder > 0) {
            remainder = 0
        }
        let total = remainder + delta
        let whole = total.rounded(.towardZero)
        remainder = total - whole
        return Int32(max(Double(Int32.min), min(Double(Int32.max), whole)))
    }

    public mutating func reset() { remainder = 0 }
}

public final class TouchGestureEngine {
    public var configuration: TouchGestureConfiguration

    private struct Point { var x: Double; var y: Double }

    // Per touch session (first active frame → no active contacts).
    private var lastPosition: Point?
    private var lastCount = 0
    private var startTime: TimeInterval = 0
    private var startPosition = Point(x: 0, y: 0)
    /// Largest centroid distance from `startPosition` seen in this session (NEW-14).
    private var maxOffset: Double = 0
    private var hadMultipleFingers = false
    private var pinchPeakSpread: Double = 0
    private var pinchFired = false
    // Two-finger scroll segment.
    private var scrollX = TouchScrollAccumulator()
    private var scrollY = TouchScrollAccumulator()
    private var naturalScrolling = false

    public init(configuration: TouchGestureConfiguration = TouchGestureConfiguration()) {
        self.configuration = configuration
    }

    /// Whether a touch session is in progress.
    public var isTouching: Bool { lastPosition != nil }

    /// Forget the session without ending it (device stopped): no tap is reported.
    public func reset() {
        lastPosition = nil
        lastCount = 0
        hadMultipleFingers = false
        maxOffset = 0
        scrollX.reset()
        scrollY.reset()
    }

    public func process(_ frame: TouchFrame) -> [TouchOutput] {
        let active = frame.contacts.filter(\.isActive)
        guard !active.isEmpty else { return endSession(at: frame.time) }

        // Centroid summed in Float, as it always was (cursor feel).
        var sumX: Float = 0, sumY: Float = 0
        for contact in active { sumX += contact.x; sumY += contact.y }
        let count = active.count
        let current = Point(x: Double(sumX / Float(count)), y: Double(sumY / Float(count)))

        guard let last = lastPosition else {
            // Session start. NEW-14: a session that starts with two fingers is multi-finger
            // from its very first frame (the flag used to be set, then reset right here).
            hadMultipleFingers = count >= 2
            pinchPeakSpread = 0
            pinchFired = false
            startTime = frame.time
            startPosition = current
            maxOffset = 0
            lastPosition = current
            lastCount = count
            beginScrollSegment(fingers: count)
            return []
        }

        var outputs: [TouchOutput] = []
        if count >= 2 { hadMultipleFingers = true }
        maxOffset = max(maxOffset, hypot(current.x - startPosition.x, current.y - startPosition.y))

        if count >= configuration.pinchMinFingers && !pinchFired {
            var spread: Double = 0
            for contact in active {
                spread += hypot(Double(contact.x) - current.x, Double(contact.y) - current.y)
            }
            spread /= Double(count)
            pinchPeakSpread = max(pinchPeakSpread, spread)
            if pinchPeakSpread >= configuration.pinchMinPeakSpread
                && spread <= pinchPeakSpread * configuration.pinchCollapseRatio {
                pinchFired = true
                outputs.append(.pinch(fingers: count, peakSpread: pinchPeakSpread, spread: spread))
            }
        }

        let dx = current.x - last.x
        let dy = current.y - last.y
        if count == 1 && lastCount == 1 {
            // NEW-21: the reference always advances to the finger. It used to stay put on an
            // axis where the cursor was clamped at a screen edge, so moving back first had to
            // "pay off" all the travel made past the edge.
            outputs.append(.moveCursor(dx: dx * configuration.cursorScale, dy: -dy * configuration.cursorScale))
        } else if count == 2 && lastCount == 2 {
            if let scroll = scrollOutput(dx: dx, dy: dy) { outputs.append(scroll) }
        } else if count != lastCount {
            beginScrollSegment(fingers: count)
        }
        lastPosition = current
        lastCount = count
        return outputs
    }

    private func beginScrollSegment(fingers: Int) {
        scrollX.reset()
        scrollY.reset()
        if fingers == 2 { naturalScrolling = configuration.isNaturalScrolling() }
    }

    /// BUG-06: fractional pixels accumulate instead of being truncated away every frame.
    /// Traditional direction (natural scrolling off) is the formula Wand always used —
    /// wheel 2 = -dx·scale, wheel 1 = dy·scale; natural scrolling inverts both axes so the
    /// content follows the fingers.
    private func scrollOutput(dx: Double, dy: Double) -> TouchOutput? {
        let sign: Double = naturalScrolling ? -1 : 1
        let x = scrollX.add(sign * -dx * configuration.scrollScale)
        let y = scrollY.add(sign * dy * configuration.scrollScale)
        guard x != 0 || y != 0 else { return nil }
        return .scroll(dx: x, dy: y)
    }

    private func endSession(at time: TimeInterval) -> [TouchOutput] {
        guard lastPosition != nil else { return [] }
        let multi = hadMultipleFingers
        let duration = time - startTime
        let offset = maxOffset
        reset()
        // Gliding is purely cursor movement; only a short, still, single-finger touch is a tap.
        // NEW-14: "still" is the furthest the touch strayed, not where it ended — an out-and-back
        // swipe that ends where it began is not a tap.
        guard !multi, duration < configuration.tapMaxDuration, offset < configuration.tapMaxDistance else { return [] }
        return [.tap]
    }
}
