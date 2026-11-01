import XCTest
import WandCore

/// NEW-07: single vs double click, including what happens to a parked single click when the
/// mappings or the frontmost app change while it waits.
final class InputDoubleClickTests: XCTestCase {
    private let interval = InputTuning.doubleClickInterval

    private func harness() -> InputHarness {
        let h = InputHarness.connected()
        h.doubles["menu"] = .tab
        h.doubles["siri"] = .f5
        return h
    }

    private func tap(_ h: InputHarness, _ button: String, at time: TimeInterval) {
        h.at(time)
        h.hid(button, .down)
        h.hid(button, .up)
    }

    func testNoDoubleMappingFiresOnPress() {
        let h = harness()
        tap(h, "tv", at: 0)
        XCTAssertEqual(h.performed, ["tv=ctrlC"])
        XCTAssertEqual(h.scheduler.pendingCount, 0)
    }

    func testSingleFiresWhenTheWindowCloses() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.at(interval - 0.001)
        XCTAssertEqual(h.performed, [])
        h.at(interval)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    func testSecondPressAt319msIsADouble() {
        let h = harness()
        tap(h, "menu", at: 0)
        tap(h, "menu", at: 0.319)
        h.at(2)
        XCTAssertEqual(h.performed, ["double:menu=tab"])
    }

    func testSecondPressAt320msIsTwoSingles() {
        let h = harness()
        tap(h, "menu", at: 0)
        tap(h, "menu", at: 0.320)
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    func testSecondPressAt321msIsTwoSingles() {
        let h = harness()
        tap(h, "menu", at: 0)
        tap(h, "menu", at: 0.321)
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    /// Main thread busy past the window: the timer has not run when the second press is
    /// processed. Event time decides — this is two singles, not a double.
    func testLateSecondPressOnABusyMainThreadIsNotADouble() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.stall(to: 0.40)
        h.hid("menu", .down); h.hid("menu", .up)
        XCTAssertEqual(h.performed, ["menu=esc"], "overdue single fires first")
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    func testTripleClickIsDoubleThenSingle() {
        let h = harness()
        tap(h, "menu", at: 0)
        tap(h, "menu", at: 0.1)
        tap(h, "menu", at: 0.2)
        h.at(2)
        XCTAssertEqual(h.performed, ["double:menu=tab", "menu=esc"])
    }

    func testInterleavedButtonsResolveIndependently() {
        let h = harness()
        tap(h, "menu", at: 0)
        tap(h, "siri", at: 0.05)
        tap(h, "menu", at: 0.1)
        h.at(2)
        XCTAssertEqual(h.performed, ["double:menu=tab", "siri=space"])
    }

    func testMappingEditWhileParkedDropsTheSingle() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.at(0.1)
        h.singles["menu"] = .f5
        h.pipeline.configurationChanged(reason: "mapping changed")
        h.at(2)
        XCTAssertEqual(h.performed, [])
    }

    func testResetWhileParkedDropsTheSingle() {
        let h = harness()
        tap(h, "siri", at: 0)
        h.at(0.2)
        h.singles = MappingResolver.defaultButtonMappings
        h.doubles = [:]
        h.pipeline.configurationChanged(reason: "reset to defaults")
        h.at(2)
        XCTAssertEqual(h.performed, [])
    }

    func testFrontmostAppChangeWhileParkedDropsTheSingle() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.at(0.05)
        h.pipeline.configurationChanged(reason: "frontmost app changed")
        h.at(2)
        XCTAssertEqual(h.performed, [])
    }

    /// After a change, the next press is a first press under the new mapping — never the
    /// second half of a double that started under the old one.
    func testPressAfterAChangeStartsFresh() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.at(0.1)
        h.singles["menu"] = .f5
        h.pipeline.configurationChanged(reason: "mapping changed")
        tap(h, "menu", at: 0.2)
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=f5"])
    }

    /// The parked click runs the binding captured at press time.
    func testParkedClickUsesItsSnapshot() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.singles["menu"] = .f12          // lookup changes but nobody announced it
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    func testDisconnectDropsTheParkedSingle() {
        let h = harness()
        tap(h, "menu", at: 0)
        h.at(0.1)
        h.pipeline.remoteDisconnected()
        h.at(2)
        XCTAssertEqual(h.performed, [])
    }
}
