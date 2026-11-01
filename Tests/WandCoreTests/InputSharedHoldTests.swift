import XCTest
@testable import WandCore

/// CX-03 / CX-04: outputs several remotes share (the select drag, the volume guard) are held
/// per (DeviceID, button), and an interface leaving a still-connected remote ends the presses
/// only it was holding.
final class InputSharedHoldTests: XCTestCase {
    private let a = DeviceID("A"), b = DeviceID("B")

    private func harness() -> InputHarness {
        let h = InputHarness.connected()
        h.pipeline.connectionStarted(device: a)
        h.pipeline.connectionStarted(device: b)
        return h
    }

    private func hid(_ h: InputHarness, _ device: DeviceID, _ button: String, _ phase: InputPhase, iface: UInt64 = 1) {
        h.pipeline.handleHID(source: .hid(interface: iface, usagePage: 0x0C, usage: 0), button: button,
                             phase: phase, device: device)
    }

    // MARK: Select drag

    func testSelectHeldOnTwoRemotesReleasesTheMouseOnlyWhenBothLetGo() {
        let h = harness()
        hid(h, a, "select", .down)
        hid(h, b, "select", .down)
        XCTAssertEqual(h.mouse.filter { $0 == "down" }.count, 1)
        hid(h, a, "select", .up)
        XCTAssertFalse(h.mouse.contains("up"), "B still holds the drag")
        XCTAssertTrue(h.pipeline.isSelectPressed)
        hid(h, b, "select", .up)
        XCTAssertEqual(h.mouse.filter { $0 == "up" }.count, 1)
        XCTAssertFalse(h.pipeline.isSelectPressed)
    }

    func testDisconnectOfOneRemoteKeepsTheOtherOnesDrag() {
        let h = harness()
        hid(h, a, "select", .down)
        hid(h, b, "select", .down)
        h.pipeline.remoteDisconnected(device: a)
        XCTAssertFalse(h.mouse.contains("up"))
        hid(h, b, "select", .up)
        XCTAssertEqual(h.mouse.filter { $0 == "up" }.count, 1)
    }

    func testDisconnectOfTheOnlyHolderReleasesTheMouse() {
        let h = harness()
        hid(h, a, "select", .down)
        h.pipeline.remoteDisconnected(device: a)
        XCTAssertEqual(h.mouse.filter { $0 == "up" }.count, 1)
        XCTAssertFalse(h.pipeline.isSelectPressed)
        // B can still drag afterwards.
        hid(h, b, "select", .down)
        XCTAssertTrue(h.pipeline.isSelectPressed)
    }

    // MARK: Volume guard

    func testSameVolumeKeyOnTwoRemotesKeepsTheGuardUntilTheLastRelease() {
        let h = harness()
        hid(h, a, "volumeUp", .down)
        hid(h, b, "volumeUp", .down)
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.volume, ["up=held"])
        hid(h, b, "volumeUp", .up)
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    func testDisconnectDuringAVolumeHoldOnlyDropsThatRemote() {
        let h = harness()
        hid(h, a, "volumeDown", .down)
        hid(h, b, "volumeDown", .down)
        h.pipeline.remoteDisconnected(device: a)
        XCTAssertEqual(h.volume, ["down=held"], "B still holds the key: guard stays armed")
        h.pipeline.remoteDisconnected(device: b)
        XCTAssertEqual(h.volume, ["down=held", "down=released"])
    }

    func testOppositeVolumeKeysAreIndependent() {
        let h = harness()
        hid(h, a, "volumeUp", .down)
        hid(h, b, "volumeDown", .down)
        hid(h, a, "volumeUp", .up)
        XCTAssertEqual(h.volume, ["up=held", "down=held", "up=released"])
    }

    // MARK: Interface removed, device stays (CX-04)

    func testRemovingTheOnlyInterfaceHoldingSelectReleasesTheMouse() {
        let h = harness()
        hid(h, a, "select", .down, iface: 10)
        let ups = h.pipeline.interfaceRemoved(10, device: a)
        XCTAssertEqual(ups.map(\.button), ["select"])
        XCTAssertEqual(ups.first?.cause, .disconnected)
        XCTAssertEqual(h.mouse.filter { $0 == "up" }.count, 1)
        XCTAssertFalse(h.pipeline.isSelectPressed)
        // A stale up from the removed interface changes nothing.
        hid(h, a, "select", .up, iface: 10)
        XCTAssertEqual(h.mouse.filter { $0 == "up" }.count, 1)
    }

    func testRemovingOneOfTwoInterfacesReportingThePressKeepsItDown() {
        let h = harness()
        hid(h, a, "select", .down, iface: 10)
        hid(h, a, "select", .down, iface: 11)
        XCTAssertEqual(h.pipeline.interfaceRemoved(10, device: a), [])
        XCTAssertTrue(h.pipeline.isSelectPressed)
        hid(h, a, "select", .up, iface: 11)
        XCTAssertFalse(h.pipeline.isSelectPressed)
    }

    func testRemovingAnInterfaceOfOneRemoteLeavesTheOtherRemotesPress() {
        let h = harness()
        hid(h, a, "select", .down, iface: 10)
        hid(h, b, "select", .down, iface: 10)       // same id on another device: not the same interface
        h.pipeline.interfaceRemoved(10, device: a)
        XCTAssertTrue(h.pipeline.isSelectPressed, "B still holds")
        XCTAssertFalse(h.mouse.contains("up"))
    }

    func testRemovingAnInterfaceReleasesAHeldVolumeKey() {
        let h = harness()
        hid(h, a, "volumeUp", .down, iface: 20)
        h.pipeline.interfaceRemoved(20, device: a)
        XCTAssertEqual(h.volume, ["up=held", "up=released"])
    }

    func testDeduplicatorRemoveInterfaceAlone() {
        let d = InputDeduplicator()
        _ = d.process(InputEvent(source: .hid(interface: 1, usagePage: 0xC, usage: 0), button: "menu", phase: .down, time: 0, device: a))
        _ = d.process(InputEvent(source: .hid(interface: 2, usagePage: 0xC, usage: 0), button: "play", phase: .down, time: 0, device: a))
        XCTAssertEqual(d.removeInterface(1, device: a, at: 1),
                       [InputLogicalEvent(button: "menu", phase: .up, time: 1, cause: .disconnected, device: a)])
        XCTAssertFalse(d.isDown("menu", device: a))
        XCTAssertTrue(d.isDown("play", device: a))
    }
}
