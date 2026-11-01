import XCTest
import WandCore

/// CX-05: a tap that exists but stays disabled is rebuilt. CX-06: the HID state comes from the
/// manager that receives input, and a retry reports that manager's own result.
final class PermissionRecoveryTests: XCTestCase {
    final class FakeTap: EventTapPort {
        var exists = false
        var isEnabled = false
        /// Whether `enable()` brings an existing tap back (false: a dead port).
        var enableWorks = true
        var createWorks = true
        private(set) var calls: [String] = []

        func enable() {
            calls.append("enable")
            if exists && enableWorks { isEnabled = true }
        }

        func destroy() {
            calls.append("destroy")
            exists = false
            isEnabled = false
        }

        func create() -> Bool {
            calls.append("create")
            guard createWorks else { return false }
            exists = true
            isEnabled = true
            enableWorks = true
            return true
        }
    }

    func testRunningTapIsLeftAlone() {
        let tap = FakeTap()
        tap.exists = true; tap.isEnabled = true
        XCTAssertEqual(EventTapRepair.run(tap), .alreadyRunning)
        XCTAssertEqual(tap.calls, [])
    }

    func testDisabledTapThatComesBackIsOnlyReenabled() {
        let tap = FakeTap()
        tap.exists = true
        XCTAssertEqual(EventTapRepair.run(tap), .reenabled)
        XCTAssertEqual(tap.calls, ["enable"])
    }

    /// The audited bug: start() saw a tap and returned "not running" forever.
    func testDeadTapIsDestroyedAndRecreated() {
        let tap = FakeTap()
        tap.exists = true
        tap.enableWorks = false
        XCTAssertEqual(EventTapRepair.run(tap), .rebuilt)
        XCTAssertEqual(tap.calls, ["enable", "destroy", "create"])
        XCTAssertTrue(tap.isEnabled)
    }

    func testRebuildFailureLeavesNoDeadTapForTheNextRetry() {
        let tap = FakeTap()
        tap.exists = true
        tap.enableWorks = false
        tap.createWorks = false
        XCTAssertEqual(EventTapRepair.run(tap), .failed(rebuildAttempted: true))
        XCTAssertFalse(tap.exists)
        tap.createWorks = true
        XCTAssertEqual(EventTapRepair.run(tap), .created)
    }

    func testMissingTapIsCreated() {
        let tap = FakeTap()
        XCTAssertEqual(EventTapRepair.run(tap), .created)
        XCTAssertTrue(EventTapRepair.created.isRunning)
        XCTAssertFalse(EventTapRepair.failed(rebuildAttempted: false).isRunning)
    }

    // MARK: HID

    /// The real manager failed; a probe would have opened — the state stays "not open".
    func testStateFollowsTheRealManager() {
        var tracker = HIDOpenTracker()
        XCTAssertNil(tracker.effective(managerOpen: nil, inputMonitoring: .granted))
        XCTAssertEqual(tracker.effective(managerOpen: false, inputMonitoring: .granted), false)
        XCTAssertEqual(tracker.effective(managerOpen: true, inputMonitoring: .granted), true)
    }

    func testRetryReportsTheRestartedManagersResult() {
        var tracker = HIDOpenTracker()
        XCTAssertFalse(tracker.restarted(opened: false))
        XCTAssertEqual(tracker.effective(managerOpen: false, inputMonitoring: .granted), false)
        XCTAssertTrue(tracker.restarted(opened: true))
        XCTAssertEqual(tracker.effective(managerOpen: true, inputMonitoring: .granted), true)
    }

    /// Input Monitoring revoked: the manager is still "open" but delivers nothing; it counts as
    /// not open until a restart succeeds, even after the permission is back.
    func testDenialInvalidatesAnOpenManagerUntilRestart() {
        var tracker = HIDOpenTracker()
        XCTAssertEqual(tracker.effective(managerOpen: true, inputMonitoring: .denied), false)
        XCTAssertEqual(tracker.effective(managerOpen: true, inputMonitoring: .granted), false)
        XCTAssertFalse(tracker.restarted(opened: false))
        XCTAssertEqual(tracker.effective(managerOpen: false, inputMonitoring: .granted), false)
        XCTAssertTrue(tracker.restarted(opened: true))
        XCTAssertEqual(tracker.effective(managerOpen: true, inputMonitoring: .granted), true)
    }
}
