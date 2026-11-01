import XCTest
import WandCore

/// CX-10: double-click, dedup and media evidence windows use when the event happened, not when
/// a busy main thread delivered it.
final class InputEventTimeTests: XCTestCase {
    /// Two presses 0.5 s apart (beyond the 0.32 s double-click window), both delivered at 0.6 s
    /// after a stall: two single clicks, not a double click.
    func testStalledDeliveryDoesNotTurnTwoPressesIntoADoubleClick() {
        let h = InputHarness.connected()
        h.doubles["menu"] = .cmdW
        h.stall(to: 0.6)
        for (down, up) in [(0.0, 0.05), (0.5, 0.55)] {
            h.pipeline.handleHID(source: .hid(interface: 1, usagePage: 0xC, usage: 0), button: "menu", phase: .down, time: down)
            h.pipeline.handleHID(source: .hid(interface: 1, usagePage: 0xC, usage: 0), button: "menu", phase: .up, time: up)
        }
        h.at(2)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    /// The same presses delivered on time 0.2 s apart are a double click (control case).
    func testOnTimeDeliveryWithinTheWindowIsADoubleClick() {
        let h = InputHarness.connected()
        h.doubles["menu"] = .cmdW
        h.press("menu", at: 0, hold: 0.05, ifaces: [1])
        h.press("menu", at: 0.2, hold: 0.05, ifaces: [1])
        h.at(2)
        XCTAssertEqual(h.performed, ["double:menu=cmdW"])
    }

    /// A media mirror whose callback is late is still matched by the age of its event.
    func testMediaEvidenceUsesTheEventTime() {
        let h = InputHarness.connected()
        h.at(0); h.hid("mute", .down)
        h.stall(to: 0.3)                                             // callback 300 ms late
        XCTAssertEqual(h.pipeline.handleMediaKey(button: "mute", phase: .down, isRepeat: false, time: 0.01), .consume)
    }

    func testFutureTimestampsAreClampedToNow() {
        let h = InputHarness.connected()
        h.at(1)
        h.pipeline.handleHID(source: .hid(interface: 1, usagePage: 0xC, usage: 0), button: "siri", phase: .down, time: 50)
        h.at(2)
        XCTAssertEqual(h.performed, ["siri=space"])
    }

    func testConverterMapsTicksByAge() {
        let c = EventTimestampConverter(numer: 125, denom: 3)        // Apple silicon: 41.67 ns / tick
        let ticksPerSecond: UInt64 = 24_000_000
        let t = c.time(ofTicks: 10 * ticksPerSecond, nowTicks: 12 * ticksPerSecond, clockNow: 100)
        XCTAssertEqual(t ?? 0, 98, accuracy: 1e-6)
        XCTAssertNil(c.time(ofTicks: 13 * ticksPerSecond, nowTicks: 12 * ticksPerSecond, clockNow: 100), "future")
        XCTAssertNil(c.time(ofTicks: 1, nowTicks: 12 * ticksPerSecond, clockNow: 100), "older than maxAge")
        XCTAssertNil(c.time(ofTicks: 0, nowTicks: 5, clockNow: 100), "missing")
    }

    /// ARCH-07: one converter, one contract — 0 is "no timestamp".
    func testSystemConverterZeroContract() {
        XCTAssertNil(EventTimestampConverter.systemTime(ofTicks: 0))
        XCTAssertNil(EventTimestampConverter.systemTime(ofTicks: UInt64.max), "future")
        let now = mach_absolute_time()
        let t = EventTimestampConverter.systemTime(ofTicks: now)
        XCTAssertNotNil(t)
        XCTAssertEqual(t ?? 0, SystemClock().now, accuracy: 0.5)
    }
}

