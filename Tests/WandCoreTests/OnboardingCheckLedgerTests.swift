import XCTest
import WandCore

/// CX-11: onboarding checks belong to one remote's current connection.
final class OnboardingCheckLedgerTests: XCTestCase {
    private let a = DeviceID("A"), b = DeviceID("B")

    func testRemoteBDoesNotInheritRemoteAsChecks() {
        var ledger = OnboardingCheckLedger()
        ledger.sync(connected: [a])
        XCTAssertTrue(ledger.button("playPause", device: a))
        XCTAssertTrue(ledger.touch(device: a))
        ledger.sync(connected: [])                       // A disconnects
        ledger.sync(connected: [b])                      // B connects
        XCTAssertEqual(ledger.checks(for: b), OnboardingCheckLedger.Checks())
    }

    func testReconnectingStartsTheChecksOver() {
        var ledger = OnboardingCheckLedger()
        ledger.sync(connected: [a])
        _ = ledger.button("menu", device: a)
        ledger.disconnected(a)
        ledger.sync(connected: [a])
        XCTAssertNil(ledger.checks(for: a).firstButton)
    }

    func testOnlyTheFirstPressOfAConnectionCounts() {
        var ledger = OnboardingCheckLedger()
        ledger.sync(connected: [a, b])
        XCTAssertTrue(ledger.button("menu", device: a))
        XCTAssertFalse(ledger.button("siri", device: a))
        XCTAssertEqual(ledger.checks(for: a).firstButton, "menu")
        XCTAssertNil(ledger.checks(for: b).firstButton, "two remotes connected: each has its own")
        XCTAssertFalse(ledger.touch(device: DeviceID("unknown")), "a remote not connected records nothing")
        XCTAssertEqual(ledger.checks(for: nil), OnboardingCheckLedger.Checks())
    }

    func testSyncKeepsTheChecksOfRemotesStillConnected() {
        var ledger = OnboardingCheckLedger()
        ledger.sync(connected: [a])
        _ = ledger.touch(device: a)
        ledger.sync(connected: [a, b])
        XCTAssertTrue(ledger.checks(for: a).touchSeen)
    }

    func testRegistryMapsTheTouchInterfaceLocationToItsRemote() {
        let registry = DeviceRegistry(strategy: .default)
        let generation = registry.start()
        _ = registry.interfaceAdded(remoteInterface(1, location: 0xA8, usagePage: 0x0D, usage: 0x01),
                                    generation: generation)
        let device = registry.device(ofInterface: 1)
        XCTAssertNotNil(device)
        XCTAssertEqual(registry.remoteDigitizerLocationIDs, [0xA8])
        XCTAssertEqual(registry.device(ofDigitizerLocation: 0xA8), device)
        XCTAssertNil(registry.device(ofDigitizerLocation: 0xFF))
    }
}
