import XCTest
@testable import WandCore

/// FEAT-10 (D8) in the pipeline: with "adjust Mac volume" the remote's volume keys run no
/// mapping, arm no revert guard and their media events pass; switching is decided per press.
final class InputVolumeModeTests: XCTestCase {
    private let a = DeviceID("A"), b = DeviceID("B")

    private func harness() -> InputHarness {
        let h = InputHarness.connected()
        h.pipeline.connectionStarted(device: a)
        h.pipeline.connectionStarted(device: b)
        h.singles["volumeUp"] = .up
        h.singles["mute"] = .esc
        return h
    }

    private func hid(_ h: InputHarness, _ device: DeviceID, _ button: String, _ phase: InputPhase) {
        h.pipeline.handleHID(source: .hid(interface: 1, usagePage: 0x0C, usage: 0), button: button, phase: phase, device: device)
    }

    func testSystemModeRunsNoMappingAndArmsNoGuard() {
        let h = harness()
        h.pipeline.volumeKeysAdjustSystem = true
        hid(h, a, "volumeUp", .down)
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.performed, [])
        XCTAssertEqual(h.volume, [])
        XCTAssertEqual(h.media("volumeUp", .down), .pass, "not intercepted")
        XCTAssertEqual(h.media("volumeUp", .down, repeat: true), .pass)
        XCTAssertEqual(h.media("volumeUp", .up), .pass)
    }

    func testOtherKeysAreUnaffected() {
        let h = harness()
        h.pipeline.volumeKeysAdjustSystem = true
        hid(h, a, "mute", .down)
        hid(h, a, "mute", .up)
        XCTAssertEqual(h.performed, ["mute=esc"])
    }

    func testMappingModeIsUnchanged() {
        let h = harness()
        hid(h, a, "volumeUp", .down)
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.performed, ["volumeUp=up"])
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    /// Switching to "adjust Mac volume" while a mapped press is held releases its guard at
    /// once; the press's release does not release it again.
    func testSwitchingToSystemWhileHeldReleasesTheGuardOnce() {
        let h = harness()
        hid(h, a, "volumeUp", .down)
        XCTAssertEqual(h.volume, ["up=held"])
        h.pipeline.volumeKeysAdjustSystem = true
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    func testSwitchingWithTwoRemotesHoldingReleasesOnce() {
        let h = harness()
        hid(h, a, "volumeUp", .down)
        hid(h, b, "volumeUp", .down)
        h.pipeline.volumeKeysAdjustSystem = true
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
        hid(h, a, "volumeUp", .up)
        hid(h, b, "volumeUp", .up)
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    /// A press made in "adjust Mac volume" stays the system's after switching back: no guard
    /// mid-press, nothing on its release; the next press is mapped again.
    func testSwitchingBackWhileHeldLeavesThatPressToTheSystem() {
        let h = harness()
        h.pipeline.volumeKeysAdjustSystem = true
        hid(h, a, "volumeUp", .down)
        h.pipeline.volumeKeysAdjustSystem = false
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.volume, [])
        XCTAssertEqual(h.performed, [])
        hid(h, a, "volumeUp", .down)
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.performed, ["volumeUp=up"])
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    /// A held (repeating) mapping of a volume key still ends at its release after the switch.
    func testAHoldBindingEndsAtItsReleaseAfterTheSwitch() {
        let h = harness()
        h.modes["volumeUp"] = .hold
        hid(h, a, "volumeUp", .down)
        XCTAssertEqual(h.holdLog, ["begin:volumeUp=up"])
        h.pipeline.volumeKeysAdjustSystem = true
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.holdLog, ["begin:volumeUp=up", "end:A/volumeUp"])
    }

    func testAParkedClickIsDroppedOnSwitch() {
        let h = harness()
        h.doubles["volumeUp"] = .pageUp
        h.at(0); hid(h, a, "volumeUp", .down)
        h.at(0.05); hid(h, a, "volumeUp", .up)
        h.pipeline.volumeKeysAdjustSystem = true
        h.at(1)
        XCTAssertEqual(h.performed, [])
    }
}
