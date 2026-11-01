import XCTest
import WandCore

/// The device lifecycle end to end on simulated IOKit sequences: registry → seize queue →
/// pipeline. NEW-01 (multi-interface, multi-remote), NEW-02 (late deliveries), NEW-03 (open
/// before attach), NEW-13 (synchronous shutdown).
final class DeviceLifecycleTests: XCTestCase {
    private let a = DeviceID("loc:0xA")
    private let b = DeviceID("loc:0xB")

    /// Remote A = interfaces 1…n at location 0xA, remote B = 11… at 0xB, all attached.
    private func connected(aInterfaces: [UInt64] = [1, 2, 3], bInterfaces: [UInt64] = [],
                           swallow: InputConnectSwallowPolicy = .disabled) -> DeviceHarness {
        let h = DeviceHarness(swallow: swallow)
        aInterfaces.forEach { h.add(remoteInterface($0, location: 0xA)) }
        bInterfaces.forEach { h.add(remoteInterface($0, location: 0xB)) }
        h.run(to: 0.15 * Double(aInterfaces.count + bInterfaces.count) + 0.1)
        XCTAssertEqual(h.attachedInterfaces, Set(aInterfaces + bInterfaces))
        return h
    }

    private func press(_ h: DeviceHarness, _ button: String, ifaces: [UInt64], at t: TimeInterval, hold: TimeInterval = 0.05) {
        h.run(to: t)
        ifaces.forEach { h.hid(button, .down, iface: $0) }
        h.run(to: t + hold)
        ifaces.forEach { h.hid(button, .up, iface: $0) }
    }

    // MARK: NEW-01 one remote, many interfaces

    func testRemovingInterfacesOneByOneKeepsTheRemoteWorkingUntilTheLast() {
        let h = connected(aInterfaces: [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(h.pipeline.connectedDevices, [a])
        var t = 2.0
        for iface: UInt64 in [1, 2, 3, 4, 5] {
            h.remove(iface)
            XCTAssertTrue(h.lifecycle.status.isConnected)
            XCTAssertFalse(h.attachedInterfaces.contains(iface), "removed interface closed")
            press(h, "menu", ifaces: [6], at: t)
            t += 1
        }
        XCTAssertEqual(h.performed, Array(repeating: "menu=esc", count: 5))
        XCTAssertTrue(h.disconnects.isEmpty)
        h.remove(6)
        XCTAssertFalse(h.lifecycle.status.isConnected)
        XCTAssertEqual(h.disconnects.map(\.0), [a])
        XCTAssertTrue(h.pipeline.connectedDevices.isEmpty)
        XCTAssertFalse(h.pipeline.isRemoteConnected)
        XCTAssertEqual(h.attachedInterfaces, [])
        XCTAssertEqual(h.statuses.map(\.connectedCount), [0, 1, 0])
    }

    /// Regression (on-device, A2854): the remote's 4 interfaces have different LocationIDs. Grouped
    /// by PhysicalDeviceUniqueID they are one remote, so a press mirrored on all 4 fires once.
    func testA2854PressMirroredOnFourInterfacesWithDistinctLocationsFiresOnce() {
        let h = DeviceHarness()
        let interfaces = a2854Interfaces()
        interfaces.forEach { h.add($0) }
        h.run(to: 0.15 * Double(interfaces.count) + 0.1)
        let ifaces = interfaces.map(\.interfaceID)
        XCTAssertEqual(h.attachedInterfaces, Set(ifaces))
        XCTAssertEqual(h.pipeline.connectedDevices, [DeviceID("pdu:\(a2854PDU)")])
        XCTAssertEqual(h.lifecycle.status.connectedCount, 1)
        press(h, "menu", ifaces: ifaces, at: 2)
        h.run(to: 3)
        XCTAssertEqual(h.performed, ["menu=esc"])
    }

    /// The bug the regression above guards against: with LocationID as the first key the same
    /// remote splits into 4 devices and one physical press fires 4 times.
    func testLocationFirstGroupingSplitsTheA2854IntoFourRemotes() {
        let h = DeviceHarness(strategy: .firstAvailable([.locationID, .physicalDeviceUniqueID, .serialNumber]))
        let interfaces = a2854Interfaces()
        interfaces.forEach { h.add($0) }
        h.run(to: 0.15 * Double(interfaces.count) + 0.1)
        XCTAssertEqual(h.lifecycle.status.connectedCount, 4)
        press(h, "menu", ifaces: interfaces.map(\.interfaceID), at: 2)
        h.run(to: 3)
        XCTAssertEqual(h.performed.count, 4)
    }

    /// A drag held while one mirror interface leaves is not released; the last one releases it.
    func testInterfaceRemovalMidDragDoesNotReleaseUntilTheRemoteIsGone() {
        let h = connected(aInterfaces: [1, 2, 3])
        h.run(to: 2)
        [1, 2, 3].forEach { h.hid("select", .down, iface: $0) }
        h.remove(1)
        h.remove(2)
        XCTAssertTrue(h.pipeline.isSelectPressed)
        XCTAssertEqual(h.mouse, ["active=true", "down"])
        h.remove(3)
        XCTAssertEqual(h.mouse, ["active=true", "down", "active=false", "up"])
    }

    // MARK: NEW-01 / NFR-07 two remotes

    func testTwoSameModelRemotesPressingTheSameButtonAreTwoPresses() {
        let h = connected(aInterfaces: [1, 2], bInterfaces: [11, 12])
        h.run(to: 2)
        // Overlapping presses of "menu" on both remotes, each mirrored on its own interfaces.
        h.hid("menu", .down, iface: 1); h.hid("menu", .down, iface: 11)
        h.hid("menu", .down, iface: 2); h.hid("menu", .down, iface: 12)
        h.run(to: 2.05)
        [1, 2, 11, 12].forEach { h.hid("menu", .up, iface: $0) }
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
    }

    func testPressesOnTwoRemotesNeverFormADoubleClick() {
        let h = connected(aInterfaces: [1], bInterfaces: [11])
        h.input.doubles["menu"] = .tab
        press(h, "menu", ifaces: [1], at: 2)
        press(h, "menu", ifaces: [11], at: 2.1)
        h.run(to: 3)
        XCTAssertEqual(h.performed, ["menu=esc", "menu=esc"])
        press(h, "menu", ifaces: [1], at: 4)
        press(h, "menu", ifaces: [1], at: 4.1)
        h.run(to: 5)
        XCTAssertEqual(h.performed.last, "double:menu=tab", "same remote still double-clicks")
    }

    func testOneRemoteLeavingDoesNotDisturbTheOther() {
        let h = connected(aInterfaces: [1, 2], bInterfaces: [11, 12])
        h.run(to: 2)
        [1, 2].forEach { h.hid("select", .down, iface: $0) }    // A drags
        h.hid("siri", .down, iface: 11)                          // B holds siri
        h.remove(1); h.remove(2)                                 // A gone
        XCTAssertEqual(h.mouse, ["active=true", "down", "active=false", "up"], "A's drag released at once")
        XCTAssertEqual(h.disconnects.map(\.0), [a])
        XCTAssertEqual(h.disconnects.first?.1.map(\.button), ["select"])
        XCTAssertTrue(h.lifecycle.status.isConnected)
        XCTAssertTrue(h.pipeline.isRemoteConnected)
        XCTAssertEqual(h.pipeline.connectedDevices, [b])
        h.run(to: 2.1)
        h.hid("siri", .up, iface: 11)
        press(h, "menu", ifaces: [11, 12], at: 3)
        XCTAssertEqual(h.performed, ["siri=space", "menu=esc"])
        XCTAssertEqual(Set(h.attachedInterfaces), [11, 12])
    }

    func testMenuModelFollowsLastConnectedThenLastPressedRemote() {
        let h = DeviceHarness()
        h.add(remoteInterface(1, location: 0xA, product: 0x0266))     // A1513
        h.run(to: 0.5)
        XCTAssertEqual(h.statuses.last?.primaryModel, .a1513)
        h.add(remoteInterface(11, location: 0xB, product: 0x0314))    // A2854
        h.run(to: 1)
        XCTAssertEqual(h.statuses.last?.primaryModel, .a2854)
        press(h, "menu", ifaces: [1], at: 2)
        XCTAssertEqual(h.statuses.last?.primary, a)
        XCTAssertEqual(h.statuses.last?.primaryModel, .a1513)
        let count = h.statuses.count
        press(h, "menu", ifaces: [1], at: 3)
        XCTAssertEqual(h.statuses.count, count, "no status churn while the primary keeps pressing")
    }

    /// NEW-04 is armed per remote: a second remote connecting does not swallow the first's press.
    func testConnectFilterIsPerRemote() {
        let h = connected(aInterfaces: [1], swallow: .default)
        press(h, "menu", ifaces: [1], at: 5)             // outside A's window: passes
        h.add(remoteInterface(11, location: 0xB))
        h.run(to: 6)                                     // B attached at ~5.2
        press(h, "siri", ifaces: [1], at: 6.1)           // A: not swallowed
        press(h, "siri", ifaces: [11], at: 6.2)          // B's first press: swallowed
        press(h, "siri", ifaces: [11], at: 6.6)
        XCTAssertEqual(h.performed, ["menu=esc", "siri=space", "siri=space"])
    }

    // MARK: NEW-03 opened, then gone before attach

    func testRemoteLeavingWhileItsInterfaceIsBeingOpenedIsNeverRegistered() {
        let h = DeviceHarness()
        h.add(remoteInterface(1, location: 0xA))
        h.add(remoteInterface(2, location: 0xA))
        h.run(to: 0.15, completeOpens: false)            // open of 1 issued, not finished
        XCTAssertEqual(h.io, ["open 0x1"])
        h.remove(1); h.remove(2)                         // remote gone
        h.completeNextOpen()                             // IOHIDDeviceOpen returns success late
        h.run(to: 2)
        XCTAssertEqual(h.io, ["open 0x1", "close 0x1"])
        XCTAssertEqual(h.attachedInterfaces, [])
        XCTAssertTrue(h.pipeline.connectedDevices.isEmpty, "pipeline connection never started")
        XCTAssertFalse(h.pipeline.isRemoteConnected)
        XCTAssertFalse(h.lifecycle.status.isConnected)
    }

    func testDuplicateMatchFromEnumerationOpensOnce() {
        let h = DeviceHarness()
        h.add(remoteInterface(1, location: 0xA))
        h.run(to: 0.1)
        h.add(remoteInterface(1, location: 0xA))         // 0.5s enumeration reports it again
        h.run(to: 0.5)
        h.add(remoteInterface(1, location: 0xA))         // after attach, too
        h.run(to: 1)
        XCTAssertEqual(h.io, ["open 0x1", "attach 0x1"])
    }

    // MARK: NEW-02 late deliveries

    func testDeliveriesStampedBeforeStopNeverReportConnected() {
        let h = connected(aInterfaces: [1])
        let old = h.lifecycle.generation
        h.lifecycle.stop()
        XCTAssertEqual(h.statuses.last?.isConnected, false)
        let statusCount = h.statuses.count
        h.lifecycle.interfaceAdded(remoteInterface(2, location: 0xB), generation: old)
        h.lifecycle.interfaceRemoved(1, generation: old)
        h.run(to: 5)
        XCTAssertEqual(h.statuses.count, statusCount, "no status callback after stop")
        XCTAssertFalse(h.lifecycle.status.isConnected)
        XCTAssertEqual(h.io.filter { $0.hasPrefix("open") }, ["open 0x1"])
        // Restarted detection: the old stamp is still dropped, a fresh one is accepted.
        let new = h.lifecycle.start()
        h.lifecycle.interfaceAdded(remoteInterface(2, location: 0xB), generation: old)
        XCTAssertFalse(h.lifecycle.status.isConnected)
        h.lifecycle.interfaceAdded(remoteInterface(2, location: 0xB), generation: new)
        XCTAssertTrue(h.lifecycle.status.isConnected)
    }

    // MARK: NEW-13 quit

    /// Quit mid-drag: the mouse is released and every interface closed *before* shutdown
    /// returns — no scheduler / async hop is run (a terminating process never runs them).
    func testShutdownMidDragReleasesTheMouseAndClosesInterfacesSynchronously() {
        let h = connected(aInterfaces: [1, 2], bInterfaces: [11])
        h.run(to: 2)
        [1, 2].forEach { h.hid("select", .down, iface: $0) }
        XCTAssertEqual(h.mouse, ["active=true", "down"])
        h.lifecycle.shutdown()
        XCTAssertEqual(h.mouse, ["active=true", "down", "active=false", "up"])
        XCTAssertFalse(h.pipeline.isSelectPressed)
        XCTAssertEqual(h.attachedInterfaces, [])
        XCTAssertEqual(h.openInterfaces, [])
        XCTAssertFalse(h.lifecycle.status.isConnected)
        XCTAssertEqual(h.disconnects.first?.1.map(\.button), ["select"])
    }

    func testShutdownWhileAnOpenIsInFlightClosesItWhenItReturns() {
        let h = DeviceHarness()
        h.add(remoteInterface(1, location: 0xA))
        h.add(remoteInterface(2, location: 0xA))
        h.run(to: 0.2)                                   // 1 attached
        h.run(to: 0.35, completeOpens: false)            // open 2 in flight
        h.lifecycle.shutdown()
        XCTAssertEqual(h.io.last, "close 0x1")
        h.completeNextOpen()
        XCTAssertEqual(h.io.last, "close 0x2")
        h.run(to: 3)
        XCTAssertEqual(h.attachedInterfaces, [])
        XCTAssertEqual(h.openInterfaces, [])
    }

    func testShutdownHandsHeldMediaKeysBack() {
        let h = connected(aInterfaces: [1])
        h.run(to: 2)
        let verdict = h.pipeline.handleMediaKey(button: "playPause", phase: .down, isRepeat: false)
        XCTAssertEqual(h.input.fate(verdict), "held")
        h.lifecycle.shutdown()
        XCTAssertEqual(h.input.fate(verdict), "reinject")
    }

    func testShutdownIsIdempotent() {
        let h = connected(aInterfaces: [1])
        h.lifecycle.shutdown()
        let io = h.io, mouse = h.mouse
        h.lifecycle.shutdown()
        XCTAssertEqual(h.io, io)
        XCTAssertEqual(h.mouse, mouse)
    }
}
