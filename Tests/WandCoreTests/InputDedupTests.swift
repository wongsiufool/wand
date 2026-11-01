import XCTest
import WandCore

/// NEW-06 / ARCH-06: one physical press → one logical down and one logical up, however many
/// mirrored interfaces report it and in whatever order.
final class InputDedupTests: XCTestCase {
    // MARK: Through the pipeline

    func testNestedMirrorsFireOnce() {
        let h = InputHarness.connected()
        h.press("menu", at: 0, ifaces: [1, 2, 3])
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    /// A↓A↑B↓B↑C↓C↑ — the order a single Bool per button reads as three presses.
    func testSequentialMirrorsFireOnce() {
        let h = InputHarness.connected()
        for (i, iface) in [UInt64(1), 2, 3].enumerated() {
            h.at(Double(i) * 0.004)
            h.hid("menu", .down, iface: iface)
            h.hid("menu", .up, iface: iface)
        }
        h.at(1)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    func testSequentialMirrorsDoNotFakeADoubleClick() {
        let h = InputHarness.connected()
        h.doubles["menu"] = .tab
        h.at(0)
        h.hid("menu", .down, iface: 1); h.hid("menu", .up, iface: 1)
        h.at(0.003)
        h.hid("menu", .down, iface: 2); h.hid("menu", .up, iface: 2)
        h.at(1)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    func testRealDoubleClickWithSequentialMirrors() {
        let h = InputHarness.connected()
        h.doubles["menu"] = .tab
        for start in [0.0, 0.15] {
            h.at(start)
            h.hid("menu", .down, iface: 1); h.hid("menu", .up, iface: 1)
            h.at(start + 0.003)
            h.hid("menu", .down, iface: 2); h.hid("menu", .up, iface: 2)
        }
        h.at(1)
        XCTAssertEqual(h.performed, ["double:menu=tab"])
    }

    /// A genuine re-press inside the mirror window is still a new press: the interface already
    /// reported the previous press, so it cannot be mirroring it.
    func testFastRePressFromSameInterfaceIsANewPress() {
        let h = InputHarness.connected()
        h.at(0); h.hid("siri", .down, iface: 1)
        h.at(0.03); h.hid("siri", .up, iface: 1)
        h.at(0.04); h.hid("siri", .down, iface: 1)
        h.at(0.07); h.hid("siri", .up, iface: 1)
        XCTAssertEqual(h.performed, ["siri=space", "siri=space"])
    }

    func testRePressWithInterfacesInReverseOrder() {
        let h = InputHarness.connected()
        h.press("siri", at: 0, hold: 0.03, ifaces: [1, 2])
        h.press("siri", at: 0.05, hold: 0.03, ifaces: [2, 1])
        XCTAssertEqual(h.performed, ["siri=space", "siri=space"])
    }

    func testLongPressFiresOnceAndReleasesOnce() {
        let h = InputHarness.connected()
        h.press("siri", at: 0, hold: 2.0, ifaces: [1, 2, 3])
        h.press("select", at: 3, hold: 2.0, ifaces: [1, 2, 3])
        h.at(6)
        XCTAssertEqual(h.performed, ["siri=space"])
        XCTAssertEqual(h.mouse, ["active=true", "down", "up", "active=false"])
    }

    func testInterleavedButtonsAreIndependent() {
        let h = InputHarness.connected()
        h.at(0)
        h.hid("menu", .down, iface: 1)
        h.hid("siri", .down, iface: 1)
        h.hid("menu", .down, iface: 2)
        h.hid("siri", .down, iface: 2)
        h.at(0.05)
        h.hid("siri", .up, iface: 2)
        h.hid("menu", .up, iface: 1)
        h.hid("menu", .up, iface: 2)
        h.hid("siri", .up, iface: 1)
        XCTAssertEqual(h.performed, ["menu=esc", "siri=space"])
    }

    /// Rule (documented): a different interface's down later than `mirrorWindow` after the
    /// press ended is a new press.
    func testLateMirrorOutsideWindowCountsAsNewPress() {
        let h = InputHarness.connected()
        h.at(0); h.hid("menu", .down, iface: 1); h.hid("menu", .up, iface: 1)
        h.at(InputTuning.mirrorWindow + 0.01); h.hid("menu", .down, iface: 2); h.hid("menu", .up, iface: 2)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    /// ARCH-06: dedup state belongs to a pipeline instance, not to a process-wide global.
    func testPipelinesDoNotShareState() {
        let a = InputHarness.connected()
        let b = InputHarness.connected()
        a.at(0); a.hid("volumeUp", .down)
        b.at(0.01)
        // b never saw a HID volumeUp, so b must not treat its media event as the remote's.
        XCTAssertEqual(b.media("volumeUp", .down), .hold(ticket: 1))
        b.at(1)
        XCTAssertEqual(b.fate(.hold(ticket: 1)), "reinject")
        XCTAssertEqual(b.performed, [])
    }

    // MARK: Component rules

    private func ev(_ iface: UInt64, _ phase: InputPhase, _ time: TimeInterval, _ button: String = "menu") -> InputEvent {
        InputEvent(source: .hid(interface: iface, usagePage: 0x0C, usage: 0x40), button: button, phase: phase, time: time)
    }

    private func assertMirror(_ disposition: InputDeduplicator.Disposition, spread expected: TimeInterval,
                              file: StaticString = #filePath, line: UInt = #line) {
        guard case .mirror(let spread) = disposition else {
            return XCTFail("expected a mirror, got \(disposition)", file: file, line: line)
        }
        XCTAssertEqual(spread, expected, accuracy: 1e-9, file: file, line: line)
    }

    func testFirstUpEndsPressAndOtherMirrorUpsAreAbsorbed() {
        let d = InputDeduplicator()
        XCTAssertEqual(d.process(ev(1, .down, 0)), .logicalDown)
        XCTAssertEqual(d.process(ev(2, .down, 0.002)), .mirror(spread: 0.002))
        XCTAssertEqual(d.process(ev(1, .up, 0.1)), .logicalUp)
        XCTAssertFalse(d.isDown("menu"))
        assertMirror(d.process(ev(2, .up, 0.101)), spread: 0.001)
    }

    func testSameInterfaceDifferentUsagesAreMirrors() {
        let d = InputDeduplicator()
        let a = InputEvent(source: .hid(interface: 7, usagePage: 0x0C, usage: 0x80), button: "select", phase: .down, time: 0)
        let b = InputEvent(source: .hid(interface: 7, usagePage: 0x09, usage: 0x01), button: "select", phase: .down, time: 0.001)
        XCTAssertEqual(d.process(a), .logicalDown)
        XCTAssertEqual(d.process(b), .mirror(spread: 0.001))
    }

    /// One mirror's up gets lost: the button must not stay down, and the next press is clean.
    func testLostMirrorUpDoesNotStickTheButton() {
        let d = InputDeduplicator()
        _ = d.process(ev(1, .down, 0))
        _ = d.process(ev(2, .down, 0.001))
        XCTAssertEqual(d.process(ev(1, .up, 0.1)), .logicalUp)       // iface 2's up never arrives
        XCTAssertEqual(d.process(ev(1, .down, 0.5)), .logicalDown)
        assertMirror(d.process(ev(2, .down, 0.501)), spread: 0.001)
        XCTAssertEqual(d.process(ev(2, .up, 0.6)), .logicalUp)
    }

    func testDuplicateAndOrphanReportsAreIgnored() {
        let d = InputDeduplicator()
        XCTAssertEqual(d.process(ev(1, .up, 0)), .ignored)            // up with no down
        XCTAssertEqual(d.process(ev(1, .down, 0.1)), .logicalDown)
        XCTAssertEqual(d.process(ev(1, .down, 0.2)), .ignored)       // same source again
        XCTAssertEqual(d.process(ev(3, .up, 0.3)), .ignored)         // source that never went down
        XCTAssertTrue(d.isDown("menu"))
    }

    /// Disconnect rule: held buttons get one synthesized up; stale reports afterwards do nothing.
    func testReleaseAllEndsHeldPressesOnce() {
        let d = InputDeduplicator()
        _ = d.process(ev(1, .down, 0, "siri"))
        _ = d.process(ev(1, .down, 0, "menu"))
        _ = d.process(ev(1, .up, 0.1, "menu"))
        XCTAssertEqual(d.releaseAll(at: 0.2), [
            InputLogicalEvent(button: "siri", phase: .up, time: 0.2, cause: .disconnected),
        ])
        XCTAssertEqual(d.process(ev(1, .up, 0.3, "siri")), .ignored)
        XCTAssertEqual(d.process(ev(1, .down, 0.4, "siri")), .logicalDown)
    }

    // MARK: Per physical device (NEW-01 / NFR-07)

    private func ev(_ device: String, _ iface: UInt64, _ phase: InputPhase, _ time: TimeInterval) -> InputEvent {
        InputEvent(source: .hid(interface: iface, usagePage: 0x0C, usage: 0x40), button: "menu", phase: phase,
                   time: time, device: DeviceID(device))
    }

    /// Two remotes pressing the same button: two presses (a button-name-only key merged them,
    /// and B's down inside A's press was taken for a mirror).
    func testSameButtonOnTwoDevicesIsTwoPresses() {
        let d = InputDeduplicator()
        XCTAssertEqual(d.process(ev("A", 1, .down, 0)), .logicalDown)
        XCTAssertEqual(d.process(ev("B", 11, .down, 0.01)), .logicalDown)
        XCTAssertEqual(d.process(ev("A", 1, .up, 0.05)), .logicalUp)
        XCTAssertTrue(d.isDown("menu", device: DeviceID("B")))
        XCTAssertEqual(d.process(ev("B", 11, .up, 0.06)), .logicalUp)
    }

    /// Right after A's press ends, a down from B is B's press, not a late mirror of A's.
    func testOtherDeviceRightAfterAPressIsNotAMirror() {
        let d = InputDeduplicator()
        _ = d.process(ev("A", 1, .down, 0))
        _ = d.process(ev("A", 1, .up, 0.05))
        XCTAssertEqual(d.process(ev("B", 11, .down, 0.051)), .logicalDown)
    }

    func testReleaseAllForOneDeviceKeepsTheOthers() {
        let d = InputDeduplicator()
        _ = d.process(ev("A", 1, .down, 0))
        _ = d.process(ev("B", 11, .down, 0))
        XCTAssertEqual(d.releaseAll(device: DeviceID("A"), at: 1), [
            InputLogicalEvent(button: "menu", phase: .up, time: 1, cause: .disconnected, device: DeviceID("A")),
        ])
        XCTAssertTrue(d.isDown("menu", device: DeviceID("B")))
        XCTAssertEqual(d.process(ev("A", 1, .up, 1.1)), .ignored, "stale up of the gone remote")
        XCTAssertEqual(d.releaseAll(at: 2).map(\.device), [DeviceID("B")])
    }
}
