import XCTest
@testable import WandCore

/// FEAT-01 in the pipeline: hold begins on press and ends on release; hold and double click
/// exclude each other; disconnects and releaseAll end holds; holds are per press and remote.
final class InputHoldTests: XCTestCase {
    private func harness() -> InputHarness {
        let h = InputHarness.connected()
        h.singles["siri"] = .rightCmd
        h.modes["siri"] = .hold
        return h
    }

    func testHoldBeginsOnPressAndEndsOnRelease() {
        let h = harness()
        h.at(0); h.hid("siri", .down)
        XCTAssertEqual(h.holdLog, ["begin:siri=rightCmd"], "no wait for a double click")
        XCTAssertEqual(h.performed, [])
        h.at(2); h.hid("siri", .up)
        XCTAssertEqual(h.holdLog, ["begin:siri=rightCmd", "end:unspecified/siri"])
        XCTAssertEqual(h.pipeline.heldCount, 0)
    }

    /// Constraint 1: with the click on hold, a double-click mapping is not consulted at all.
    func testHoldBypassesTheDoubleClickResolver() {
        let h = harness()
        h.doubles["siri"] = .cmdW
        h.press("siri", at: 0, hold: 0.05, ifaces: [1])
        h.press("siri", at: 0.1, hold: 0.05, ifaces: [1])
        h.at(2)
        XCTAssertEqual(h.holdLog.filter { $0.hasPrefix("begin") }.count, 2, "two presses, two holds")
        XCTAssertFalse(h.performed.contains("double:siri=cmdW"))
    }

    /// A double click set to hold holds from its second press until that press's release.
    func testDoubleClickHold() {
        let h = InputHarness.connected()
        h.singles["tv"] = .ctrlC
        h.doubles["tv"] = .rightOpt
        h.modes["double:tv"] = .hold
        h.press("tv", at: 0, hold: 0.05, ifaces: [1])
        h.at(0.15); h.hid("tv", .down)
        XCTAssertEqual(h.holdLog, ["begin:double:tv=rightOpt"])
        h.at(1); h.hid("tv", .up)
        XCTAssertEqual(h.holdLog.last, "end:unspecified/tv")
        XCTAssertEqual(h.performed, [], "the parked single was consumed by the double")
    }

    func testTextAndAppActionsCannotBeHeld() {
        let h = InputHarness.connected()
        h.singles["menu"] = .customText
        h.modes["menu"] = .hold
        h.press("menu", at: 0, ifaces: [1])
        h.at(1)
        XCTAssertEqual(h.holdLog, [])
        XCTAssertEqual(h.performed, ["menu=customText"], "falls back to a tap")
    }

    /// Constraint 2: disconnect ends the remote's holds.
    func testDisconnectEndsHolds() {
        let h = harness()
        let a = DeviceID("A"), b = DeviceID("B")
        h.pipeline.connectionStarted(device: a)
        h.pipeline.connectionStarted(device: b)
        h.pipeline.handleHID(source: .hid(interface: 1, usagePage: 0xC, usage: 0), button: "siri", phase: .down, device: a)
        h.pipeline.handleHID(source: .hid(interface: 2, usagePage: 0xC, usage: 0), button: "siri", phase: .down, device: b)
        XCTAssertEqual(h.pipeline.heldCount, 2)
        h.pipeline.remoteDisconnected(device: a)
        XCTAssertEqual(h.holdLog.last, "end:A/siri")
        XCTAssertEqual(h.pipeline.heldCount, 1, "B still holds")
        h.pipeline.remoteDisconnected()
        XCTAssertEqual(h.pipeline.heldCount, 0)
    }

    /// Constraint 2: sleep / quit / permission change end every hold.
    func testReleaseAllHolds() {
        let h = harness()
        h.singles["tv"] = .leftShift
        h.modes["tv"] = .hold
        h.at(0); h.hid("siri", .down); h.hid("tv", .down, iface: 2)
        h.pipeline.releaseAllHolds()
        XCTAssertEqual(h.holdLog.filter { $0.hasPrefix("end") }.count, 2)
        XCTAssertEqual(h.pipeline.heldCount, 0)
        // The later physical releases change nothing.
        h.hid("siri", .up); h.hid("tv", .up, iface: 2)
        XCTAssertEqual(h.holdLog.filter { $0.hasPrefix("end") }.count, 2)
    }

    /// Constraint 2: a mapping change while held does not change what the release ends.
    func testMappingChangeWhileHeld() {
        let h = harness()
        h.at(0); h.hid("siri", .down)
        h.singles["siri"] = .enter
        h.modes["siri"] = .tap
        h.pipeline.configurationChanged(reason: "test")
        h.at(1); h.hid("siri", .up)
        XCTAssertEqual(h.holdLog, ["begin:siri=rightCmd", "end:unspecified/siri"])
    }

    func testModesPersist() {
        let store = DictionaryStore()
        var config = MappingConfiguration()
        config.global.triggerModes = ["siri": .hold, "tv": .tap]
        MappingConfigStore.save(config, to: store)
        let loaded = MappingConfigStore.load(from: store).configuration.global
        XCTAssertEqual(loaded.triggerModes, ["siri": .hold])
        XCTAssertEqual(loaded.mode(for: .button("siri")), .hold)
        XCTAssertEqual(loaded.mode(for: .button("tv")), .tap)
        store.set(["siri": "press-hard"], forKey: MappingConfigStore.Key.triggerModes)
        let bad = MappingConfigStore.load(from: store)
        XCTAssertTrue(bad.configuration.global.triggerModes.isEmpty)
        XCTAssertTrue(bad.problems.contains { $0.contains("unknown mode") })
    }
}

private final class DictionaryStore: MappingKeyValueStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}
