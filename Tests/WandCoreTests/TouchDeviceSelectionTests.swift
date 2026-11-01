import XCTest
import WandCore

/// BUG-02 / NEW-26 / BUG-05: the trackpad follows only the MultitouchSupport device whose
/// deviceID is a connected remote's digitizer LocationID, and is restarted only when invalid.
/// Device values are the 2026-11-01 on-device probe (A2854: digitizer LocationID 0xABCECBA8 ==
/// MT deviceID 0xABCECBA8).
final class TouchDeviceSelectionTests: XCTestCase {
    /// A Magic Trackpad: also not built in, another deviceID.
    let magicTrackpad: UInt64 = 0x2000_0000_0010_0A2B
    let remote = a2854MTDeviceID

    private func decide(_ current: TouchDeviceReconciler.Current?, _ ids: [UInt64?], _ locations: Set<UInt64>,
                        _ trigger: TouchDeviceReconciler.Trigger = .periodic) -> TouchDeviceReconciler.Decision {
        TouchDeviceReconciler.decide(current: current, deviceIDs: ids, remoteDigitizerLocations: locations,
                                     trigger: trigger).decision
    }

    private func running(_ id: UInt64, _ isRunning: Bool = true) -> TouchDeviceReconciler.Current {
        TouchDeviceReconciler.Current(deviceID: id, isRunning: isRunning)
    }

    // MARK: - Selection (BUG-02)

    func testOnDeviceValuesSelectTheRemote() {
        let h = DeviceHarness()
        a2854Interfaces().forEach(h.add)
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [0xABCECBA8])
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [remote], remoteDigitizerLocations: h.lifecycle.remoteDigitizerLocationIDs),
                       .selected(index: 0, deviceID: 0xABCECBA8, match: .fullID))
    }

    func testMagicTrackpadAlongsideTheRemoteIsNeverTaken() {
        let locations: Set<UInt64> = [remote]
        // Either list order: the old code took the first non-built-in device, i.e. the trackpad
        // whenever it was listed first.
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [magicTrackpad, remote], remoteDigitizerLocations: locations),
                       .selected(index: 1, deviceID: remote, match: .fullID))
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [remote, magicTrackpad], remoteDigitizerLocations: locations),
                       .selected(index: 0, deviceID: remote, match: .fullID))
    }

    func testOnlyAMagicTrackpadMeansNoTouchDevice() {
        // Remote connected but its MT device not listed (yet): the trackpad is not a substitute.
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [magicTrackpad], remoteDigitizerLocations: [remote]),
                       .none(.noMatchingDevice))
        // No remote at all: nothing, even with two devices listed (no "index 1" fallback).
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [0x1, magicTrackpad], remoteDigitizerLocations: []),
                       .none(.noRemoteDigitizer))
        XCTAssertEqual(decide(nil, [0x1, magicTrackpad], []), .keep)
    }

    func testFull64BitMatchWinsOverLow32() {
        let highBits: UInt64 = 0x0000_0001_ABCE_CBA8   // low 32 bits equal the remote's
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [highBits, remote], remoteDigitizerLocations: [remote]),
                       .selected(index: 1, deviceID: remote, match: .fullID))
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [highBits], remoteDigitizerLocations: [remote]),
                       .selected(index: 0, deviceID: highBits, match: .low32))
    }

    func testSignExtendedLocationMatchesOnLow32Bits() {
        // A LocationID read back as a negative Int (sign-extended 32-bit value).
        let h = DeviceHarness()
        h.add(remoteInterface(1, location: Int(bitPattern: 0xFFFF_FFFF_ABCE_CBA8), pdu: "X", usagePage: 0x0D, usage: 1))
        XCTAssertEqual(h.lifecycle.remoteDigitizerLocationIDs, [0xFFFF_FFFF_ABCE_CBA8])
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [magicTrackpad, remote],
                                                  remoteDigitizerLocations: h.lifecycle.remoteDigitizerLocationIDs),
                       .selected(index: 1, deviceID: remote, match: .low32))
    }

    func testUnreadableDeviceIDsSelectNothing() {
        // MTDeviceGetDeviceID missing (NEW-26) or failing: never guess.
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [nil, nil], remoteDigitizerLocations: [remote]),
                       .none(.noDeviceIDs))
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [nil, remote], remoteDigitizerLocations: [remote]),
                       .selected(index: 1, deviceID: remote, match: .fullID))
    }

    func testTwoRemotesKeepTheCurrentOne() {
        let second: UInt64 = 0xABCECBB8
        let both: Set<UInt64> = [remote, second]
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [remote, second], remoteDigitizerLocations: both, current: second),
                       .selected(index: 1, deviceID: second, match: .fullID))
        XCTAssertEqual(TouchDeviceSelector.select(deviceIDs: [remote, second], remoteDigitizerLocations: both),
                       .selected(index: 0, deviceID: remote, match: .fullID))
        XCTAssertEqual(decide(running(second), [remote, second], both), .keep)
    }

    // MARK: - Re-selection when remotes change

    func testMTDeviceListedBeforeTheRemotesHIDInterfaces() {
        let h = DeviceHarness()
        // Launch: the MT list already has the remote, HID has not reported it yet.
        XCTAssertEqual(decide(nil, [magicTrackpad, remote], h.lifecycle.remoteDigitizerLocationIDs, .launch), .keep)
        a2854Interfaces().forEach(h.add)
        XCTAssertEqual(h.digitizerChanges, [[0xABCECBA8]], "one change, when the digitizer interface arrived")
        guard case .start(index: 1, deviceID: remote, _) = decide(nil, [magicTrackpad, remote],
                                                                  h.lifecycle.remoteDigitizerLocationIDs, .remotesChanged) else {
            return XCTFail("the remote's device starts once its digitizer interface is known")
        }
    }

    func testHIDBeforeTheMTDeviceStartsOnALaterCheck() {
        XCTAssertEqual(decide(nil, [magicTrackpad], [remote], .remotesChanged), .keep)
        guard case .start(index: 1, deviceID: remote, _) = decide(nil, [magicTrackpad, remote], [remote], .periodic) else {
            return XCTFail("the periodic check picks the device up when it appears")
        }
    }

    func testRemoteDisconnectStopsAndReconnectRestarts() {
        let h = DeviceHarness()
        let interfaces = a2854Interfaces()
        interfaces.forEach(h.add)
        interfaces.forEach { h.remove($0.interfaceID) }
        XCTAssertEqual(h.digitizerChanges, [[0xABCECBA8], []])
        guard case .stop = decide(running(remote), [remote], h.lifecycle.remoteDigitizerLocationIDs, .remotesChanged) else {
            return XCTFail("a disconnected remote's device is stopped even if MT still lists it")
        }
        interfaces.forEach(h.add)
        XCTAssertEqual(h.digitizerChanges.last, [0xABCECBA8])
        guard case .start(index: 0, deviceID: remote, _) = decide(nil, [remote], h.lifecycle.remoteDigitizerLocationIDs, .remotesChanged) else {
            return XCTFail("reconnected remote restarts")
        }
    }

    // MARK: - Reconnect policy (BUG-05)

    func testIdleNeverRestarts() {
        // Ten minutes of the 2-second check with a running device and no touches.
        var restarts = 0
        for _ in 0..<300 where decide(running(remote), [magicTrackpad, remote], [remote], .periodic) != .keep {
            restarts += 1
        }
        XCTAssertEqual(restarts, 0)
    }

    func testRestartsOnlyWhenInvalid() {
        guard case .start(index: 0, deviceID: remote, _) = decide(running(remote, false), [remote], [remote]) else {
            return XCTFail("MTDeviceIsRunning=false restarts")
        }
        guard case .start(index: 0, deviceID: remote, _) = decide(running(remote), [remote], [remote], .wake) else {
            return XCTFail("system wake restarts")
        }
        guard case .stop = decide(running(remote), [magicTrackpad], [remote]) else {
            return XCTFail("device gone from the MT list stops (and is re-picked when it is back)")
        }
        XCTAssertEqual(decide(running(remote), [remote], [remote], .buttonActivity), .keep,
                       "a button press never restarts a running device")
        XCTAssertEqual(decide(running(remote), [remote], [remote], .remotesChanged), .keep,
                       "another remote connecting does not disturb the running one")
    }
}
