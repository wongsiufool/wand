import XCTest
import WandCore

/// Center button click / drag, NEW-15, and the disconnect-mid-drag rule.
final class InputSelectClickTests: XCTestCase {
    private let hold = InputTuning.clickActiveHold

    func testClickActiveClearsAfterTheGracePeriod() {
        let h = InputHarness.connected()
        h.press("select", at: 0, hold: 0.08)
        XCTAssertEqual(h.mouse, ["active=true", "down", "up"])
        h.at(0.08 + hold - 0.001)
        XCTAssertTrue(h.pipeline.isClickActive)
        h.at(0.08 + hold)
        XCTAssertFalse(h.pipeline.isClickActive)
        XCTAssertEqual(h.mouse, ["active=true", "down", "up", "active=false"])
    }

    /// NEW-15: re-press inside the 100ms grace period; the old release's cleanup must not
    /// clear the new press's flag.
    func testRePressInsideTheGracePeriodKeepsClickActive() {
        let h = InputHarness.connected()
        h.press("select", at: 0, hold: 0.05)        // released at 0.05, cleanup due at 0.15
        h.at(0.1); h.hid("select", .down)           // pressed again, held
        h.at(0.3)
        XCTAssertTrue(h.pipeline.isSelectPressed)
        XCTAssertTrue(h.pipeline.isClickActive)
        h.at(0.5); h.hid("select", .up)
        h.at(0.5 + hold - 0.001)
        XCTAssertTrue(h.pipeline.isClickActive)
        h.at(0.5 + hold)
        XCTAssertFalse(h.pipeline.isClickActive)
        XCTAssertEqual(h.mouse, ["active=true", "down", "up", "down", "up", "active=false"])
    }

    func testMirroredSelectPressesTheMouseOnce() {
        let h = InputHarness.connected()
        h.press("select", at: 0, ifaces: [1, 2, 3, 4, 5, 6])
        h.at(1)
        XCTAssertEqual(h.mouse, ["active=true", "down", "up", "active=false"])
        XCTAssertEqual(h.performed, [], "select is click/drag only, never a mapped action")
    }

    /// Disconnect rule: a drag in progress is released immediately (no stuck mouse button), and
    /// the late HID up of the vanished remote does nothing.
    func testDisconnectMidDragReleasesTheMouseImmediately() {
        let h = InputHarness.connected()
        h.at(0); h.hid("select", .down, iface: 1); h.hid("select", .down, iface: 2)
        h.at(1)
        h.pipeline.remoteDisconnected()
        XCTAssertEqual(h.mouse, ["active=true", "down", "active=false", "up"])
        h.hid("select", .up, iface: 1)
        h.at(2)
        XCTAssertEqual(h.mouse, ["active=true", "down", "active=false", "up"])
        h.pipeline.remoteDisconnected()             // idempotent
        XCTAssertEqual(h.mouse.count, 4)
    }

    func testComponentStateMachine() {
        let clock = ManualClock()
        let scheduler = InputManualScheduler(clock: clock)
        let s = InputSelectClickState(hold: 0.1, scheduler: scheduler)
        var log: [String] = []
        s.onMouseDown = { log.append("down") }
        s.onMouseUp = { log.append("up") }
        s.onClickActiveChanged = { log.append("active=\($0)") }
        s.release()                                 // not pressed: no-op
        s.press(); s.press()                        // second press is a no-op
        s.release()
        scheduler.advance(to: 0.05)
        s.press()
        scheduler.advance(to: 1)
        XCTAssertTrue(s.isClickActive)
        XCTAssertEqual(log, ["active=true", "down", "up", "down"])
    }
}
