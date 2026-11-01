import XCTest
import WandCore

/// BUG-02: DeviceRegistry / DeviceLifecycle publish the LocationIDs of the connected remotes'
/// digitizer interfaces — the identity the trackpad selection matches MT deviceIDs against.
final class DeviceDigitizerTests: XCTestCase {
    func testOnlyDigitizerInterfacesCount() {
        XCTAssertEqual(remoteInterface(1, location: 0xABCECBA8, usagePage: 0x0D, usage: 1).digitizerLocationID, 0xABCECBA8)
        XCTAssertNil(remoteInterface(1, location: 0xABCECBA9, usagePage: 0x0C, usage: 1).digitizerLocationID)
        XCTAssertNil(remoteInterface(1, location: 0xABCECBA8).digitizerLocationID, "usage page unknown")
        XCTAssertNil(remoteInterface(1, location: 0, usagePage: 0x0D).digitizerLocationID)
        XCTAssertNil(remoteInterface(1, location: nil, usagePage: 0x0D).digitizerLocationID)
    }

    func testDigitizerSetFollowsInterfacesAndDevices() {
        let h = DeviceHarness()
        let first = a2854Interfaces()
        let second = a2854Interfaces(firstInterface: 0x200, pdu: "SECOND", locationOffset: 0x10)
        first.forEach(h.add)
        second.forEach(h.add)
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [0xABCECBA8, 0xABCECBB8])
        XCTAssertEqual(h.digitizerChanges, [[0xABCECBA8], [0xABCECBA8, 0xABCECBB8]],
                       "only digitizer arrivals publish a change")

        // The first remote's digitizer interface goes away while its other interfaces remain.
        h.remove(first[1].interfaceID)
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [0xABCECBB8])
        // Its remaining interfaces leave: no further change.
        [first[0], first[2], first[3]].forEach { h.remove($0.interfaceID) }
        XCTAssertEqual(h.digitizerChanges.count, 3)

        h.lifecycle.stop()
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [])
        XCTAssertEqual(h.digitizerChanges.last, [])
    }

    func testStaleDeliveryDoesNotPublish() {
        let h = DeviceHarness()
        let old = h.lifecycle.generation
        h.lifecycle.stop()
        h.lifecycle.start()
        h.lifecycle.interfaceAdded(a2854Interfaces()[1], generation: old)
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [])
        XCTAssertTrue(h.digitizerChanges.isEmpty)
    }
}
