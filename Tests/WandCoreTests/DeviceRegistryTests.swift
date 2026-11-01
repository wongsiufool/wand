import XCTest
import WandCore

/// NEW-01 / D3 / NFR-07: interfaces grouped into physical remotes; a remote is connected until
/// its last interface leaves; same-model remotes are independent. NEW-02: the stop barrier.
final class DeviceRegistryTests: XCTestCase {
    private func started(_ strategy: DeviceGroupingStrategy = .default) -> (DeviceRegistry, Int) {
        let registry = DeviceRegistry(strategy: strategy)
        return (registry, registry.start())
    }

    // MARK: Grouping strategy

    func testDefaultStrategyPrefersUniqueIDThenSerialThenLocationThenInterface() {
        let s = DeviceGroupingStrategy.default
        XCTAssertEqual(s.name, "physicalDeviceUniqueID>serialNumber>locationID")
        XCTAssertEqual(s.deviceID(for: remoteInterface(1, location: 0x2A, serial: "X", pdu: "P")), DeviceID("pdu:P"))
        XCTAssertEqual(s.deviceID(for: remoteInterface(1, location: 0x2A, serial: "X")), DeviceID("sn:4C:314:X"))
        XCTAssertEqual(s.deviceID(for: remoteInterface(1, location: 0x2A)), DeviceID("loc:0x2A"))
        XCTAssertEqual(s.deviceID(for: remoteInterface(0x77, location: nil)), DeviceID("if:0x77"))
    }

    /// Real values from a Siri Remote 3rd gen A2854 over Bluetooth LE: four interfaces, four
    /// different LocationIDs, one PhysicalDeviceUniqueID and serial. They are one remote.
    func testA2854InterfacesWithDistinctLocationsFormOneDevice() {
        let (registry, gen) = started()
        for info in a2854Interfaces() { _ = registry.interfaceAdded(info, generation: gen) }
        XCTAssertEqual(registry.devices.map(\.id), [DeviceID("pdu:\(a2854PDU)")])
        XCTAssertEqual(registry.devices.first?.interfaces.count, 4)
        XCTAssertEqual(registry.status.connectedCount, 1)
    }

    func testZeroLocationAndBlankStringsCountAsMissing() {
        let s = DeviceGroupingStrategy.default
        XCTAssertEqual(s.deviceID(for: remoteInterface(5, location: 0, serial: "  ", pdu: "")), DeviceID("if:0x5"))
    }

    func testStrategyIsReplaceable() {
        let (registry, gen) = started(.serialNumber)
        // Same location, different serials: under the serial strategy these are two remotes.
        _ = registry.interfaceAdded(remoteInterface(1, location: 0x10, serial: "A"), generation: gen)
        _ = registry.interfaceAdded(remoteInterface(2, location: 0x10, serial: "B"), generation: gen)
        XCTAssertEqual(registry.devices.count, 2)
        let (perInterface, gen2) = started(.perInterface)
        _ = perInterface.interfaceAdded(remoteInterface(1), generation: gen2)
        _ = perInterface.interfaceAdded(remoteInterface(2), generation: gen2)
        XCTAssertEqual(perInterface.devices.map(\.id), [DeviceID("if:0x1"), DeviceID("if:0x2")])
    }

    // MARK: One remote, many interfaces

    func testInterfacesOfOneRemoteFormOneDevice() {
        let (registry, gen) = started()
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(1), generation: gen),
                       [.deviceConnected(DeviceID("loc:0x1000")), .interfaceAdded(DeviceID("loc:0x1000"), interface: 1)])
        for iface: UInt64 in 2...6 {
            XCTAssertEqual(registry.interfaceAdded(remoteInterface(iface), generation: gen),
                           [.interfaceAdded(DeviceID("loc:0x1000"), interface: iface)])
        }
        XCTAssertEqual(registry.devices.count, 1)
        XCTAssertEqual(registry.devices.first?.interfaces, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(registry.status.connectedCount, 1)
        XCTAssertEqual(registry.status.primaryModel, .a2854)
    }

    /// The old detector counted vendor:product keys: the first interface removed took the
    /// count to zero and reported the whole remote gone while five interfaces were still up.
    func testRemovingInterfacesOneByOneDisconnectsOnlyAtTheLast() {
        let (registry, gen) = started()
        for iface: UInt64 in 1...6 { _ = registry.interfaceAdded(remoteInterface(iface), generation: gen) }
        let id = DeviceID("loc:0x1000")
        for iface: UInt64 in [3, 1, 6, 2, 5] {
            XCTAssertEqual(registry.interfaceRemoved(iface, generation: gen), [.interfaceRemoved(id, interface: iface)])
            XCTAssertTrue(registry.status.isConnected, "still connected after removing 0x\(iface)")
        }
        XCTAssertEqual(registry.interfaceRemoved(4, generation: gen), [.deviceDisconnected(id)])
        XCTAssertFalse(registry.status.isConnected)
        XCTAssertNil(registry.status.primary)
    }

    func testDuplicateAddAndUnknownRemoveAreIgnored() {
        let (registry, gen) = started()
        _ = registry.interfaceAdded(remoteInterface(1), generation: gen)
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(1), generation: gen), [], "callback + enumeration")
        XCTAssertEqual(registry.interfaceRemoved(99, generation: gen), [])
        XCTAssertEqual(registry.interfaceRemoved(1, generation: gen), [.deviceDisconnected(DeviceID("loc:0x1000"))])
        XCTAssertEqual(registry.interfaceRemoved(1, generation: gen), [], "second removal of the same interface")
    }

    // MARK: Two remotes

    /// Same model (same vendor:product) — the old key merged them into one.
    func testTwoSameModelRemotesAreIndependent() {
        let (registry, gen) = started()
        let a = DeviceID("loc:0xA"), b = DeviceID("loc:0xB")
        for iface: UInt64 in [1, 2, 3] { _ = registry.interfaceAdded(remoteInterface(iface, location: 0xA), generation: gen) }
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(11, location: 0xB), generation: gen),
                       [.deviceConnected(b), .interfaceAdded(b, interface: 11)])
        _ = registry.interfaceAdded(remoteInterface(12, location: 0xB), generation: gen)
        XCTAssertEqual(registry.status.connectedCount, 2)

        // Remote A goes away entirely; B is untouched.
        _ = registry.interfaceRemoved(1, generation: gen)
        _ = registry.interfaceRemoved(2, generation: gen)
        XCTAssertEqual(registry.interfaceRemoved(3, generation: gen), [.deviceDisconnected(a)])
        XCTAssertEqual(registry.devices.map(\.id), [b])
        XCTAssertEqual(registry.device(b)?.interfaces, [11, 12])
        XCTAssertTrue(registry.status.isConnected)
    }

    func testPrimaryIsMostRecentlyConnectedOrPressed() {
        let (registry, gen) = started()
        let a = DeviceID("loc:0xA"), b = DeviceID("loc:0xB")
        _ = registry.interfaceAdded(remoteInterface(1, location: 0xA, product: 0x0266), generation: gen)   // A1513
        XCTAssertEqual(registry.status.primaryModel, .a1513)
        _ = registry.interfaceAdded(remoteInterface(11, location: 0xB, product: 0x0314), generation: gen)  // A2854
        XCTAssertEqual(registry.status.primary, b, "most recently connected")
        XCTAssertTrue(registry.noteActivity(a))
        XCTAssertEqual(registry.status.primary, a)
        XCTAssertEqual(registry.status.primaryModel, .a1513)
        XCTAssertFalse(registry.noteActivity(a), "already primary")
        _ = registry.interfaceRemoved(1, generation: gen)
        XCTAssertEqual(registry.status.primary, b, "falls back to the remaining remote")
        XCTAssertFalse(registry.noteActivity(a), "unknown device")
    }

    // MARK: NEW-02 stop barrier

    func testStopDisconnectsEverything() {
        let (registry, gen) = started()
        _ = registry.interfaceAdded(remoteInterface(1, location: 0xA), generation: gen)
        _ = registry.interfaceAdded(remoteInterface(2, location: 0xB), generation: gen)
        XCTAssertEqual(registry.stop(), [.deviceDisconnected(DeviceID("loc:0xA")), .deviceDisconnected(DeviceID("loc:0xB"))])
        XCTAssertFalse(registry.status.isConnected)
        XCTAssertEqual(registry.stop(), [], "idempotent")
    }

    /// A delivery queued before stop (old: a processingQueue task) arrives after it.
    func testLateDeliveryAfterStopChangesNothing() {
        let (registry, gen) = started()
        _ = registry.interfaceAdded(remoteInterface(1), generation: gen)
        _ = registry.stop()
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(2), generation: gen), [])
        XCTAssertEqual(registry.interfaceRemoved(1, generation: gen), [])
        XCTAssertFalse(registry.status.isConnected)
        XCTAssertTrue(registry.devices.isEmpty)
    }

    func testLateDeliveryAfterRestartIsStillDropped() {
        let (registry, old) = started()
        _ = registry.stop()
        let new = registry.start()
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(1), generation: old), [])
        XCTAssertFalse(registry.status.isConnected)
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(1), generation: new).count, 2)
    }

    func testNothingIsAcceptedBeforeStart() {
        let registry = DeviceRegistry()
        XCTAssertEqual(registry.interfaceAdded(remoteInterface(1), generation: registry.generation), [])
    }
}
