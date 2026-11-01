import XCTest
import WandCore

/// SEC-03: the rcd suspension survives a crash / kill -9 (persisted, restored at next launch),
/// a user-disabled rcd is never enabled, several Wand processes share one suspension, and a
/// failed restore is retried and kept for later.
final class DeviceRCDTests: XCTestCase {
    /// launchctl as seen from the GUI domain: one rcd service, loaded or not.
    final class FakeLaunchd: DeviceRCDSystem {
        var loaded = true
        /// Upcoming bootstrap results (true = success); empty → success.
        var restoreResults: [Bool] = []
        var suspendSucceeds = true
        private(set) var calls: [String] = []

        func isLoaded() -> Bool { loaded }

        func suspend() -> Bool {
            calls.append("bootout")
            guard loaded, suspendSucceeds else { return false }
            loaded = false
            return true
        }

        func restore() -> Bool {
            calls.append("bootstrap")
            let ok = restoreResults.isEmpty ? true : restoreResults.removeFirst()
            guard ok, !loaded else { return false }     // bootstrap of a loaded service errors
            loaded = true
            return true
        }
    }

    /// The state file (shared by every process of the test).
    final class FakeStore: DeviceRCDStore {
        var record: DeviceRCDRecord?
        func update<T>(_ body: (inout DeviceRCDRecord?) -> T) -> T { body(&record) }
    }

    private let launchd = FakeLaunchd()
    private let store = FakeStore()
    private var alive: Set<Int32> = []
    private var sleeps: [TimeInterval] = []
    private var logs: [String] = []

    /// A Wand process with this pid (alive from creation until `kill9` / `exit`).
    private func wand(_ pid: Int32) -> DeviceRCDController {
        alive.insert(pid)
        let controller = DeviceRCDController(
            me: DeviceRCDHolder(pid: pid, startTime: 1000 + Double(pid)),
            system: launchd, store: store,
            isAlive: { [unowned self] in self.alive.contains($0.pid) && $0.startTime == 1000 + Double($0.pid) },
            retryDelays: [0.2, 0.5],
            sleep: { [unowned self] in self.sleeps.append($0) })
        controller.log = { [unowned self] in self.logs.append($0) }
        return controller
    }

    private func kill9(_ pid: Int32) { alive.remove(pid) }

    private func quit(_ controller: DeviceRCDController) -> DeviceRCDController.Outcome {
        let outcome = controller.exit()
        alive.remove(controller.me.pid)
        return outcome
    }

    // MARK: Normal run

    func testNormalRunSuspendsAndRestores() {
        let w = wand(100)
        XCTAssertEqual(w.launch(), .suspended(recovered: false))
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(store.record, DeviceRCDRecord(originallyLoaded: true, holders: [w.me]))
        XCTAssertEqual(quit(w), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
        XCTAssertEqual(launchd.calls, ["bootout", "bootstrap"])
    }

    // MARK: kill -9

    /// Acceptance: kill -9 Wand, launch again, quit normally → rcd is back. (Old: the second
    /// launch saw rcd "not loaded", skipped the suspend, and its exit never restored it.)
    func testKill9ThenRelaunchRestoresAndQuitLeavesRcdLoaded() {
        let first = wand(100)
        first.launch()
        kill9(100)
        XCTAssertFalse(launchd.loaded)

        let second = wand(200)
        XCTAssertEqual(second.launch(), .suspended(recovered: true))
        XCTAssertFalse(launchd.loaded, "suspended again for this run")
        XCTAssertEqual(store.record?.holders, [second.me])
        XCTAssertEqual(quit(second), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
        XCTAssertEqual(launchd.calls, ["bootout", "bootstrap", "bootout", "bootstrap"])
    }

    /// The record is written before bootout: a crash right after bootout is still recoverable.
    func testCrashBetweenRecordAndBootoutIsHarmless() {
        store.record = DeviceRCDRecord(originallyLoaded: true, holders: [DeviceRCDHolder(pid: 100, startTime: 1100)])
        // rcd still loaded: the crashed process never got to bootout.
        let w = wand(200)
        XCTAssertEqual(w.launch(), .suspended(recovered: true))
        XCTAssertEqual(launchd.calls, ["bootout"], "nothing to restore, no bootstrap of a loaded service")
    }

    /// After a re-login rcd is loaded again but the stale record is still on disk.
    func testStaleRecordWithRcdAlreadyBackIsDropped() {
        store.record = DeviceRCDRecord(originallyLoaded: true, holders: [DeviceRCDHolder(pid: 100, startTime: 1100)])
        let w = wand(200)
        w.launch()
        XCTAssertEqual(store.record?.holders, [w.me])
        XCTAssertEqual(quit(w), .restored)
        XCTAssertTrue(launchd.loaded)
    }

    /// A reused PID of a dead holder is not mistaken for a live Wand.
    func testReusedPidOfADeadHolderIsNotAlive() {
        store.record = DeviceRCDRecord(originallyLoaded: true, holders: [DeviceRCDHolder(pid: 300, startTime: 5)])
        launchd.loaded = false
        alive.insert(300)                                  // some other process now has pid 300
        let w = wand(200)
        XCTAssertEqual(w.launch(), .suspended(recovered: true))
        XCTAssertEqual(launchd.calls, ["bootstrap", "bootout"])
    }

    func testUnreadableStateFileCountsAsAStaleSuspension() {
        let record = DeviceRCDRecord.decode(Data("{ trunc".utf8))
        XCTAssertEqual(record, DeviceRCDRecord(originallyLoaded: true, holders: []))
        let roundTrip = DeviceRCDRecord(originallyLoaded: true, holders: [DeviceRCDHolder(pid: 1, startTime: 2.5)])
        XCTAssertEqual(DeviceRCDRecord.decode(roundTrip.encoded()), roundTrip)
    }

    // MARK: User had rcd disabled

    func testUserDisabledRcdIsNeverEnabled() {
        launchd.loaded = false
        let w = wand(100)
        XCTAssertEqual(w.launch(), .leftAlone)
        XCTAssertNil(store.record)
        XCTAssertEqual(quit(w), .nothingToDo)
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(launchd.calls, [])
        // Even after a kill -9 of such a run, the next launch has nothing to "recover".
        let x = wand(101)
        x.launch()
        kill9(101)
        _ = wand(102).launch()
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(launchd.calls, [])
    }

    // MARK: Several Wand processes

    func testSecondInstanceJoinsAndRcdStaysSuspendedUntilTheLastExits() {
        let first = wand(100), second = wand(200)
        first.launch()
        XCTAssertEqual(second.launch(), .joined)
        XCTAssertEqual(store.record?.holders, [first.me, second.me])
        XCTAssertEqual(quit(first), .stillHeld)
        XCTAssertFalse(launchd.loaded, "the second Wand is still running")
        XCTAssertEqual(quit(second), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertEqual(launchd.calls, ["bootout", "bootstrap"])
    }

    func testFirstInstanceCrashWhileSecondRunsRestoresAtSecondsExit() {
        let first = wand(100), second = wand(200)
        first.launch()
        second.launch()
        kill9(100)
        XCTAssertEqual(quit(second), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
    }

    func testInstanceStartedWhileAnotherRunsDoesNotRestoreItsSuspension() {
        let first = wand(100)
        first.launch()
        let second = wand(200)
        second.launch()
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(launchd.calls, ["bootout"])
    }

    // MARK: Restore failures

    func testRestoreIsRetriedUntilItSucceeds() {
        let w = wand(100)
        w.launch()
        launchd.restoreResults = [false, true]
        XCTAssertEqual(quit(w), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertEqual(sleeps, [0.2])
        XCTAssertEqual(launchd.calls, ["bootout", "bootstrap", "bootstrap"])
        XCTAssertTrue(logs.contains { $0.contains("bootstrap com.apple.rcd failed (attempt 1/3)") })
    }

    func testRestoreFailingEveryTimeKeepsTheRecordForTheNextLaunch() {
        let w = wand(100)
        w.launch()
        launchd.restoreResults = [false, false, false]
        XCTAssertEqual(quit(w), .restoreFailed)
        XCTAssertEqual(sleeps, [0.2, 0.5])
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(store.record, DeviceRCDRecord(originallyLoaded: true, holders: []))
        // Next launch retries — and does not take "not loaded" for the user's choice.
        let next = wand(200)
        XCTAssertEqual(next.launch(), .suspended(recovered: true))
        XCTAssertEqual(quit(next), .restored)
        XCTAssertTrue(launchd.loaded)
    }

    func testRecoveryFailingAtLaunchIsTakenOverAndRetriedOnExit() {
        let first = wand(100)
        first.launch()
        kill9(100)
        launchd.restoreResults = [false, false, false]
        let second = wand(200)
        XCTAssertEqual(second.launch(), .recoveryFailed)
        XCTAssertEqual(store.record?.holders, [second.me])
        XCTAssertFalse(launchd.calls.suffix(1).contains("bootout"), "no new bootout on top")
        XCTAssertEqual(quit(second), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
    }

    /// bootstrap reports an error but rcd comes back anyway (launchd raced us): no more retries.
    func testRetryStopsEarlyWhenRcdIsBackAnyway() {
        let w = wand(100)
        w.launch()
        launchd.restoreResults = [false]
        let launchd = self.launchd
        let racing = DeviceRCDController(me: w.me, system: launchd, store: store, isAlive: { _ in false },
                                         retryDelays: [0.2, 0.5], sleep: { _ in launchd.loaded = true })
        XCTAssertEqual(racing.exit(), .restored)
        XCTAssertEqual(launchd.calls, ["bootout", "bootstrap"])
        XCTAssertNil(store.record)
    }

    func testSuspendFailureLeavesNoRecord() {
        launchd.suspendSucceeds = false
        let w = wand(100)
        XCTAssertEqual(w.launch(), .suspendFailed(recovered: false))
        XCTAssertNil(store.record)
        XCTAssertEqual(quit(w), .nothingToDo)
        XCTAssertTrue(launchd.loaded)
    }
}
