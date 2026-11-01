import XCTest
import WandCore

/// Simulated frame sequences for the trackpad gesture engine. Frame times are seconds; the
/// remote reports about 66 frames per second (on-device, 2026-11-01).
final class TouchFrameScript {
    let engine: TouchGestureEngine
    private(set) var time: TimeInterval = 0
    private(set) var outputs: [TouchOutput] = []
    static let frameInterval = 1.0 / 66

    init(configuration: TouchGestureConfiguration = TouchGestureConfiguration()) {
        engine = TouchGestureEngine(configuration: configuration)
    }

    @discardableResult
    func frame(_ points: [(Float, Float)], state: Int = TouchContact.touching, after dt: TimeInterval = frameInterval) -> [TouchOutput] {
        time += dt
        let out = engine.process(TouchFrame(contacts: points.map { TouchContact(x: $0.0, y: $0.1, state: state) }, time: time))
        outputs += out
        return out
    }

    @discardableResult
    func lift(after dt: TimeInterval = frameInterval) -> [TouchOutput] { frame([], after: dt) }

    var moves: [(dx: Double, dy: Double)] {
        outputs.compactMap { if case let .moveCursor(dx, dy) = $0 { return (dx, dy) } else { return nil } }
    }
    var scrolls: [(dx: Int32, dy: Int32)] {
        outputs.compactMap { if case let .scroll(dx, dy) = $0 { return (dx, dy) } else { return nil } }
    }
    var taps: Int { outputs.filter { $0 == .tap }.count }
}

final class TouchGestureEngineTests: XCTestCase {
    // MARK: - Cursor feel (must not change)

    func testDefaultsAreTheShippedValues() {
        let c = TouchGestureConfiguration()
        XCTAssertEqual(c.cursorScale, 500)
        XCTAssertEqual(c.scrollScale, 150)
        XCTAssertEqual(c.tapMaxDuration, 0.22)
        XCTAssertEqual(c.tapMaxDistance, 0.07)
        XCTAssertEqual(c.pinchMinFingers, 3)
        XCTAssertEqual(c.pinchMinPeakSpread, 0.03)
        XCTAssertEqual(c.pinchCollapseRatio, 0.55)
    }

    func testOneFingerDeltaTimes500WithYFlipped() {
        let s = TouchFrameScript()
        XCTAssertEqual(s.frame([(0.5, 0.5)]), [], "the first frame only sets the reference")
        s.frame([(0.51, 0.49)])
        s.frame([(0.5, 0.52)])
        XCTAssertEqual(s.moves.count, 2)
        // Exactly the old formula: Float centroid → Double, delta × 500, y negated.
        let expected1 = ((Double(Float(0.51)) - Double(Float(0.5))) * 500, -(Double(Float(0.49)) - Double(Float(0.5))) * 500)
        XCTAssertEqual(s.moves[0].dx, expected1.0, accuracy: 1e-12)
        XCTAssertEqual(s.moves[0].dy, expected1.1, accuracy: 1e-12)
        XCTAssertEqual(s.moves[0].dx, 5, accuracy: 1e-4)
        XCTAssertEqual(s.moves[0].dy, 5, accuracy: 1e-4)
        XCTAssertEqual(s.moves[1].dx, -5, accuracy: 1e-4)
        XCTAssertEqual(s.moves[1].dy, -15, accuracy: 1e-4)
    }

    func testOnlyMakeTouchAndTouchingContactsCount() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        for state in [1, 2, 5, 6, 7] {
            // Hover / break / linger / out-of-range only: the touch has ended (no tap — long gone).
            let probe = TouchFrameScript()
            probe.frame([(0.5, 0.5)])
            probe.frame([(0.6, 0.6)], state: state)
            XCTAssertFalse(probe.engine.isTouching, "state \(state) ends the touch")
        }
        s.frame([(0.52, 0.5)], state: TouchContact.makeTouch)
        XCTAssertEqual(s.moves.count, 1, "MakeTouch moves like Touching")
    }

    func testFingerCountChangeMovesNothing() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        s.frame([(0.5, 0.5), (0.7, 0.5)])   // centroid jumps to 0.6: must not move the cursor
        s.frame([(0.6, 0.5)])               // back to one finger at the same centroid
        s.frame([(0.61, 0.5)])
        XCTAssertEqual(s.moves.count, 1)
        XCTAssertEqual(s.moves[0].dx, (Double(Float(0.61)) - Double(Float(0.6))) * 500, accuracy: 1e-12)
        s.frame([(0.5, 0.5), (0.6, 0.5), (0.7, 0.5)])
        s.frame([(0.55, 0.5), (0.65, 0.5), (0.75, 0.5)])
        XCTAssertEqual(s.moves.count, 1, "three fingers neither move nor scroll")
        XCTAssertTrue(s.scrolls.isEmpty)
    }

    // MARK: - NEW-21

    /// Screen 0…99 wide; the cursor is clamped like CursorController clamps to the display.
    private struct ClampedCursor {
        var x: Double = 90
        mutating func apply(_ moves: [(dx: Double, dy: Double)]) -> [Double] {
            moves.map { x = min(max(x + $0.dx, 0), 99); return x }
        }
    }

    func testReverseAtScreenEdgeMovesBackImmediately() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        // 5 frames right, 10 points each: the cursor reaches the edge after the first.
        for i in 1...5 { s.frame([(0.5 + Float(i) * 0.02, 0.5)]) }
        // Then left.
        for i in 1...3 { s.frame([(0.6 - Float(i) * 0.02, 0.5)]) }
        var cursor = ClampedCursor()
        let xs = cursor.apply(s.moves)
        XCTAssertEqual(xs[4], 99, "pinned at the edge")
        XCTAssertEqual(xs[5], 89, accuracy: 1e-3, "the first move back is immediate, no debt to pay off")
        XCTAssertEqual(xs[7], 69, accuracy: 1e-3)
    }

    // MARK: - BUG-06 scroll

    func testSlowScrollAccumulatesFractions() {
        // 0.3 px per frame for 100 frames (dy = 0.3 / 150 per frame).
        let s = TouchFrameScript()
        var y: Float = 0.3
        s.frame([(0.4, y), (0.6, y)])
        for _ in 0..<100 {
            y += 0.002
            s.frame([(0.4, y), (0.6, y)])
        }
        let total = s.scrolls.reduce(0) { $0 + Int($1.dy) }
        XCTAssertLessThan(abs(Double(total) - 30), 1, "accumulated output \(total) vs 30 px")
        XCTAssertTrue(s.scrolls.allSatisfy { $0.dy >= 0 && $0.dx == 0 })
    }

    func testVerySlowScrollKeepsMovingForTwoSeconds() {
        let s = TouchFrameScript()
        var y: Float = 0.3
        s.frame([(0.4, y), (0.6, y)])
        var lastOutputFrame = 0, longestGap = 0
        for frame in 1...132 {   // 2 s at 66 Hz, 0.3 px per frame
            y += 0.002
            if !s.frame([(0.4, y), (0.6, y)]).isEmpty {
                longestGap = max(longestGap, frame - lastOutputFrame)
                lastOutputFrame = frame
            }
        }
        XCTAssertLessThanOrEqual(longestGap, 4, "a step at least every 4 frames (~60 ms)")
        XCTAssertGreaterThanOrEqual(lastOutputFrame, 128)
    }

    func testReversalDropsTheOldDirectionsRemainder() {
        var acc = TouchScrollAccumulator()
        XCTAssertEqual(acc.add(0.7), 0)
        XCTAssertEqual(acc.add(-0.4), 0)
        XCTAssertEqual(acc.remainder, -0.4, accuracy: 1e-12, "not 0.3: the +0.7 was dropped on reversal")
        XCTAssertEqual(acc.add(-0.4), 0)
        XCTAssertEqual(acc.add(-0.4), -1)
        XCTAssertEqual(acc.add(2.5), 2, "reversal again: the -0.2 does not eat into it")
        XCTAssertEqual(acc.remainder, 0.5, accuracy: 1e-12)
    }

    func testReversedScrollNeverStepsTheOldWay() {
        let s = TouchFrameScript()
        var y: Float = 0.3
        s.frame([(0.4, y), (0.6, y)])
        for _ in 0..<7 { y += 0.003; s.frame([(0.4, y), (0.6, y)]) }   // +0.45 px/frame up
        let upCount = s.scrolls.count
        for _ in 0..<20 { y -= 0.002; s.frame([(0.4, y), (0.6, y)]) }  // -0.3 px/frame down
        let after = s.scrolls.dropFirst(upCount)
        XCTAssertTrue(after.allSatisfy { $0.dy < 0 }, "no step in the old direction after reversing")
        let down = after.reduce(0) { $0 + Int($1.dy) }
        XCTAssertLessThan(abs(Double(down) + 6), 1, "20 × -0.3 px ≈ -6 px, got \(down)")
    }

    func testFastScrollMatchesTheOldFormula() {
        // The first frame of a scroll is exactly the old per-frame value (wheel 1 = Int32(dy·150),
        // wheel 2 = Int32(-dx·150)); after that the truncated fractions are carried, not lost.
        let s = TouchFrameScript()
        let (x0, y0, x1, y1): (Float, Float, Float, Float) = (0.40, 0.50, 0.42, 0.54)
        s.frame([(x0, y0), (x0 + 0.2, y0)])
        s.frame([(x1, y1), (x1 + 0.2, y1)])
        let cx0 = Double((x0 + (x0 + 0.2)) / 2), cx1 = Double((x1 + (x1 + 0.2)) / 2)
        let oldX = Int32(-(cx1 - cx0) * 150), oldY = Int32((Double(y1) - Double(y0)) * 150)
        XCTAssertEqual(s.scrolls.count, 1)
        XCTAssertEqual(s.scrolls[0].dx, oldX)
        XCTAssertEqual(s.scrolls[0].dy, oldY)
        let y2: Float = 0.58
        s.frame([(0.44, y2), (0.64, y2)])
        // Accumulated: the two frames together are the truncation of the whole travel.
        XCTAssertEqual(s.scrolls.reduce(0) { $0 + $1.dy }, Int32((Double(y2) - Double(y0)) * 150))
    }

    func testNaturalScrollingInvertsAndIsReadPerScroll() {
        var natural = true
        var config = TouchGestureConfiguration()
        config.scrollScale = 128   // with 1/32 steps every delta is a whole pixel
        config.isNaturalScrolling = { natural }
        let s = TouchFrameScript(configuration: config)
        func fingers(_ step: Float) -> [(Float, Float)] {
            [(0.25 + step / 64, 0.5 + step / 32), (0.75 + step / 64, 0.5 + step / 32)]
        }
        s.frame(fingers(0))
        s.frame(fingers(1))           // up 1/32, right 1/64
        natural = false               // changed in System Settings mid-scroll: applies from the next scroll
        s.frame(fingers(2))
        s.lift()
        s.frame(fingers(0))
        s.frame(fingers(1))
        // Natural: content follows the fingers (up → wheel 1 negative, right → wheel 2 positive).
        // Off: the formula Wand always used (up → positive, right → negative).
        XCTAssertEqual(s.scrolls.map(\.dy), [-4, -4, 4])
        XCTAssertEqual(s.scrolls.map(\.dx), [2, 2, -2])
    }

    // MARK: - NEW-14 tap

    func testStillShortTouchIsATap() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        s.frame([(0.505, 0.502)])
        s.frame([(0.503, 0.499)])
        s.lift(after: 0.1)
        XCTAssertEqual(s.taps, 1)
    }

    func testTwoFingerTapFromTheFirstFrameIsNotATap() {
        let s = TouchFrameScript()
        s.frame([(0.45, 0.5), (0.55, 0.5)])
        s.lift(after: 0.1)
        XCTAssertEqual(s.taps, 0, "the multi-finger flag set on the first frame must survive")
    }

    func testOutAndBackSwipeIsNotATap() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        for x: Float in [0.54, 0.58, 0.62, 0.58, 0.54, 0.5] { s.frame([(x, 0.5)]) }
        s.lift()
        XCTAssertLessThan(s.time, 0.22)
        XCTAssertEqual(s.taps, 0, "ends where it began, but strayed 0.12")
    }

    func testLongOrTravellingTouchIsNotATap() {
        let long = TouchFrameScript()
        long.frame([(0.5, 0.5)])
        long.lift(after: 0.25)
        XCTAssertEqual(long.taps, 0)

        let travel = TouchFrameScript()
        travel.frame([(0.5, 0.5)])
        travel.frame([(0.58, 0.5)])
        travel.lift()
        XCTAssertEqual(travel.taps, 0)
    }

    func testResetDropsTheSessionWithoutATap() {
        let s = TouchFrameScript()
        s.frame([(0.5, 0.5)])
        s.engine.reset()
        s.lift()
        XCTAssertEqual(s.taps, 0)
        XCTAssertFalse(s.engine.isTouching)
    }

    // MARK: - Pinch

    func testThreeFingerPinchFiresOnce() {
        let s = TouchFrameScript()
        s.frame([(0.4, 0.4), (0.6, 0.4), (0.5, 0.6)])
        s.frame([(0.35, 0.35), (0.65, 0.35), (0.5, 0.65)])   // spread out
        for k: Float in [0.08, 0.05, 0.03, 0.02] {
            s.frame([(0.5 - k, 0.5 - k), (0.5 + k, 0.5 - k), (0.5, 0.5 + k)])
        }
        let pinches = s.outputs.filter { if case .pinch = $0 { return true } else { return false } }
        XCTAssertEqual(pinches.count, 1)
        s.lift(after: 0.05)
        XCTAssertEqual(s.taps, 0)
    }
}
