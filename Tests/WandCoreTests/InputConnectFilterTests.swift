import XCTest
import WandCore

/// NEW-04 / CX-02: "swallow the first press after connect" is a policy, off by default; when
/// explicitly enabled it is bounded by a window, not an unconditional rule.
final class InputConnectFilterTests: XCTestCase {
    private func harness(_ policy: InputConnectSwallowPolicy) -> InputHarness {
        var config = InputPipeline.Configuration()
        config.connectSwallow = policy
        let h = InputHarness(configuration: config)
        h.at(0)
        h.pipeline.connectionStarted()
        return h
    }

    func testDefaultPolicyIsOff() {
        XCTAssertEqual(InputPipeline.Configuration().connectSwallow, .default)
        XCTAssertFalse(InputConnectSwallowPolicy.default.isEnabled)
        XCTAssertTrue(InputConnectSwallowPolicy.enabled.isEnabled)
        XCTAssertEqual(InputConnectSwallowPolicy.enabled.window, InputTuning.connectSwallowWindow)
    }

    /// CX-02: by default the first press right after connect does its action.
    func testDefaultPolicyKeepsTheFirstPressAfterConnect() {
        let h = harness(.default)
        h.press("menu", at: 0.05)
        XCTAssertEqual(h.performed, ["menu=esc"])
        XCTAssertTrue(h.probes.contains { $0.hasPrefix("NEW-04 first press after connect NOT swallowed (policy off): menu") })
    }

    func testEnabledPolicySwallowsOnlyTheFirstPressInsideTheWindow() {
        let h = harness(.enabled)
        h.press("menu", at: 0.5)
        XCTAssertEqual(h.performed, [])
        h.press("menu", at: 1.0)
        XCTAssertEqual(h.performed, ["menu=esc"])
        XCTAssertTrue(h.probes.contains { $0.hasPrefix("NEW-04 swallowed first press after connect: menu") })
    }

    func testEnabledPolicyKeepsAFirstPressAfterTheWindow() {
        let h = harness(.enabled)
        h.press("siri", at: InputTuning.connectSwallowWindow + 3)
        XCTAssertEqual(h.performed, ["siri=space"])
        XCTAssertTrue(h.probes.contains { $0.hasPrefix("NEW-04 first press after connect NOT swallowed (policy on): siri") })
    }

    func testDisabledPolicyNeverSwallows() {
        let h = harness(.disabled)
        h.press("menu", at: 0.05)
        XCTAssertEqual(h.performed, ["menu=esc"])
        XCTAssertTrue(h.probes.contains { $0.hasPrefix("NEW-04 first press after connect NOT swallowed (policy off): menu") })
    }

    /// The release (and the mirrors) of a swallowed press are swallowed with it.
    func testSwallowedSelectPressLeavesNoMouseEvents() {
        let h = harness(.enabled)
        h.press("select", at: 0.2, ifaces: [1, 2, 3])
        h.at(1)
        XCTAssertEqual(h.mouse, [])
        h.press("select", at: 1.0)
        h.at(2)
        XCTAssertEqual(h.mouse, ["active=true", "down", "up", "active=false"])
    }

    func testRearmsOnEveryConnection() {
        let h = harness(.enabled)
        h.press("menu", at: 0.1)
        h.pipeline.remoteDisconnected()
        h.at(5)
        h.pipeline.connectionStarted()
        h.press("menu", at: 5.1)
        h.press("menu", at: 5.5)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    func testWindowBoundary() {
        let filter = InputConnectFilter(policy: InputConnectSwallowPolicy(isEnabled: true, window: 1.0))
        filter.arm(at: 10)
        XCTAssertEqual(filter.firstPress(at: 11.0), .swallow(sinceConnect: 1.0))
        XCTAssertEqual(filter.firstPress(at: 11.1), .notArmed, "only one press per connection")
        filter.arm(at: 20)
        XCTAssertEqual(filter.firstPress(at: 21.5), .pass(sinceConnect: 1.5))
        filter.arm(at: 30)
        filter.disarm()
        XCTAssertEqual(filter.firstPress(at: 30.1), .notArmed)
    }
}
