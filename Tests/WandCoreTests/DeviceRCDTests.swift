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
        /// After a successful bootstrap rcd shows up only after this many more `print`s
        /// (Int.max: never — the command said yes, the service never appeared).
        var queriesUntilLoadedAfterRestore = 0
        /// Upcoming `print` results that override the real state (transient failures).
        var queryOverrides: [DeviceRCDLoadState] = []
        /// Called during bootout, before it returns (a kill can happen here).
        var duringSuspend: (() -> Void)?
        private var pendingLoad: Int?
        private(set) var calls: [String] = []

        func loadState() -> DeviceRCDLoadState {
            calls.append("print")
            if !queryOverrides.isEmpty { return queryOverrides.removeFirst() }
            if let pending = pendingLoad {
                if pending <= 0 {
                    loaded = true
                    pendingLoad = nil
                } else if pending != Int.max {
                    pendingLoad = pending - 1
                }
            }
            return loaded ? .loaded : .notFound
        }

        func suspend() -> Bool {
            calls.append("bootout")
            guard loaded, suspendSucceeds else { return false }
            loaded = false
            duringSuspend?()
            return true
        }

        func restore() -> Bool {
            calls.append("bootstrap")
            let ok = restoreResults.isEmpty ? true : restoreResults.removeFirst()
            guard ok, !loaded else { return false }     // bootstrap of a loaded service errors
            if queriesUntilLoadedAfterRestore == 0 {
                loaded = true
            } else {
                pendingLoad = queriesUntilLoadedAfterRestore
            }
            return true
        }

        /// launchctl calls other than `print`.
        var actions: [String] { calls.filter { $0 != "print" } }
    }

    /// The state file (shared by every process of the test): only `write` reaches "disk".
    final class FakeStore: DeviceRCDStore {
        var record: DeviceRCDRecord?
        var lockFails = false
        var readFails = false
        /// Writes fail while this is true (disk full, permissions).
        var writeFails = false
        private(set) var locked = false

        func withLock<T>(_ body: () throws -> T) throws -> T {
            if lockFails { throw DeviceRCDStoreError.lock("test") }
            locked = true
            defer { locked = false }
            return try body()
        }

        func read() throws -> DeviceRCDRecord? {
            precondition(locked, "read outside the lock")
            if readFails { throw DeviceRCDStoreError.read("test") }
            return record
        }

        func write(_ record: DeviceRCDRecord?) throws {
            precondition(locked, "write outside the lock")
            if writeFails { throw DeviceRCDStoreError.write("test") }
            self.record = record
        }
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
            retryDelays: [0.2, 0.5], confirmDelays: [0.1, 0.2], absentRecheckDelays: [0.3],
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
        XCTAssertEqual(launchd.actions, ["bootout", "bootstrap"])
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
        XCTAssertEqual(launchd.actions, ["bootout", "bootstrap", "bootout", "bootstrap"])
    }

    /// The record is written before bootout: a crash right after bootout is still recoverable.
    func testCrashBetweenRecordAndBootoutIsHarmless() {
        store.record = DeviceRCDRecord(originallyLoaded: true, holders: [DeviceRCDHolder(pid: 100, startTime: 1100)])
        // rcd still loaded: the crashed process never got to bootout.
        let w = wand(200)
        XCTAssertEqual(w.launch(), .suspended(recovered: true))
        XCTAssertEqual(launchd.actions, ["bootout"], "nothing to restore, no bootstrap of a loaded service")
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
        XCTAssertEqual(launchd.actions, ["bootstrap", "bootout"])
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
        XCTAssertEqual(launchd.actions, [])
        // Even after a kill -9 of such a run, the next launch has nothing to "recover".
        let x = wand(101)
        x.launch()
        kill9(101)
        _ = wand(102).launch()
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(launchd.actions, [])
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
        XCTAssertEqual(launchd.actions, ["bootout", "bootstrap"])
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
        XCTAssertEqual(launchd.actions, ["bootout"])
    }

    // MARK: Restore failures

    func testRestoreIsRetriedUntilItSucceeds() {
        let w = wand(100)
        w.launch()
        launchd.restoreResults = [false, true]
        XCTAssertEqual(quit(w), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertEqual(sleeps, [0.2])
        XCTAssertEqual(launchd.actions, ["bootout", "bootstrap", "bootstrap"])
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
        XCTAssertFalse(launchd.actions.suffix(1).contains("bootout"), "no new bootout on top")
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
        XCTAssertEqual(launchd.actions, ["bootout", "bootstrap"])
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

    // MARK: Persistence boundary (CX-13 / CX-14)

    /// The record is on disk before bootout starts; a kill inside bootout is recovered.
    func testRecordIsOnDiskBeforeBootoutAndAKillDuringBootoutIsRecovered() {
        let first = wand(100)
        var onDiskDuringBootout: DeviceRCDRecord?
        launchd.duringSuspend = { [unowned self] in
            onDiskDuringBootout = self.store.record
            self.kill9(100)                        // killed before bootout even returns
        }
        first.launch()
        launchd.duringSuspend = nil
        XCTAssertEqual(onDiskDuringBootout, DeviceRCDRecord(originallyLoaded: true, holders: [first.me]))
        XCTAssertFalse(launchd.loaded)

        let second = wand(200)
        XCTAssertEqual(second.launch(), .suspended(recovered: true))
        XCTAssertEqual(quit(second), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
    }

    func testRecordWriteFailureMeansNoBootout() {
        store.writeFails = true
        let w = wand(100)
        XCTAssertEqual(w.launch(), .storeFailed(.write("test")))
        XCTAssertTrue(launchd.loaded)
        XCTAssertEqual(launchd.actions, [])
        XCTAssertEqual(quit(w), .nothingToDo)
    }

    func testLockFailureMeansNoBootout() {
        store.lockFails = true
        let w = wand(100)
        XCTAssertEqual(w.launch(), .storeFailed(.lock("test")))
        XCTAssertEqual(launchd.calls, [], "no launchctl at all without the lock")
        XCTAssertTrue(launchd.loaded)
    }

    /// A state file that exists but cannot be read is not "no record": another Wand may hold rcd.
    func testReadFailureNeitherSuspendsNorRestores() {
        let first = wand(100)
        first.launch()
        store.readFails = true
        let second = wand(200)
        XCTAssertEqual(second.launch(), .storeFailed(.read("test")))
        XCTAssertEqual(launchd.actions, ["bootout"])
        XCTAssertEqual(quit(second), .storeFailed(.read("test")))
        store.readFails = false
        XCTAssertEqual(quit(first), .restored)
        XCTAssertTrue(launchd.loaded)
    }

    /// Joining is only reported once the new holder is on disk; otherwise the first Wand's
    /// exit would restore rcd under the second one without knowing.
    func testJoinIsNotReportedWhenTheHolderCannotBeSaved() {
        let first = wand(100)
        first.launch()
        store.writeFails = true
        let second = wand(200)
        XCTAssertEqual(second.launch(), .storeFailed(.write("test")))
        store.writeFails = false
        XCTAssertEqual(store.record?.holders, [first.me])
        XCTAssertEqual(quit(second), .nothingToDo)
        XCTAssertFalse(launchd.loaded, "the first Wand still holds it")
    }

    /// rcd restored but the record cannot be deleted: the next launch finds rcd loaded and
    /// simply takes the record over.
    func testRestoreWithUndeletableRecordIsHarmless() {
        let w = wand(100)
        w.launch()
        store.writeFails = true
        XCTAssertEqual(quit(w), .storeFailed(.write("test")))
        XCTAssertTrue(launchd.loaded)
        store.writeFails = false
        let next = wand(200)
        XCTAssertEqual(next.launch(), .suspended(recovered: true))
        XCTAssertEqual(quit(next), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
    }

    // MARK: Confirmed restores and the three-state query (CX-12)

    /// bootstrap says yes, rcd shows up two `print`s later: confirmed within the settle window.
    func testRestoreIsConfirmedAfterASettle() {
        let w = wand(100)
        w.launch()
        launchd.queriesUntilLoadedAfterRestore = 2
        XCTAssertEqual(quit(w), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertEqual(sleeps, [0.1, 0.2])
        XCTAssertNil(store.record)
    }

    /// bootstrap says yes but rcd never shows up: the record stays, so the next launch does not
    /// take "not loaded" for the user's choice.
    func testUnconfirmedRestoreKeepsTheRecord() {
        let w = wand(100)
        w.launch()
        launchd.queriesUntilLoadedAfterRestore = Int.max
        XCTAssertEqual(quit(w), .restoreFailed)
        XCTAssertEqual(store.record, DeviceRCDRecord(originallyLoaded: true, holders: []))
        XCTAssertTrue(logs.contains { $0.contains("succeeded but rcd is not loaded") })
    }

    /// The on-device trace: "Quit and reopen" — the old process logged "rcd restored", 7 s later
    /// the new one saw "not loaded (disabled outside Wand)" and gave up; the third suspended
    /// normally. Now the old process only deletes the record once rcd is confirmed loaded, so
    /// the new one recovers instead of leaving rcd alone.
    func testQuitAndReopenWhileRcdIsSlowToComeBack() {
        let old = wand(100)
        old.launch()
        launchd.queriesUntilLoadedAfterRestore = Int.max      // not back within the old process's window
        XCTAssertEqual(quit(old), .restoreFailed)
        launchd.queriesUntilLoadedAfterRestore = 0

        let new = wand(200)
        XCTAssertEqual(new.launch(), .suspended(recovered: true))
        XCTAssertFalse(launchd.loaded)
        XCTAssertEqual(quit(new), .restored)
        XCTAssertTrue(launchd.loaded)
        XCTAssertNil(store.record)
    }

    /// Same trace, other branch: the restore was confirmed, but `print` briefly says "not found"
    /// when the next Wand starts. A re-check after a short settle finds it loaded.
    func testTransientNotFoundAtLaunchIsRechecked() {
        launchd.queryOverrides = [.notFound]
        let w = wand(100)
        XCTAssertEqual(w.launch(), .suspended(recovered: false))
        XCTAssertEqual(sleeps, [0.3])
        XCTAssertFalse(launchd.loaded)
    }

    /// A failed query proves nothing: no suspension, and certainly not "disabled outside Wand".
    func testQueryFailureAtLaunchDoesNothing() {
        launchd.queryOverrides = [.queryFailed("exit=112")]
        let w = wand(100)
        XCTAssertEqual(w.launch(), .queryFailed)
        XCTAssertNil(store.record)
        XCTAssertEqual(launchd.actions, [])
        XCTAssertFalse(logs.contains { $0.contains("disabled outside Wand") })
    }

    /// Queries failing throughout a restore never count as confirmation.
    func testQueryFailuresDuringRestoreAreNotConfirmation() {
        let w = wand(100)
        w.launch()
        launchd.queriesUntilLoadedAfterRestore = Int.max
        launchd.queryOverrides = Array(repeating: .queryFailed("exit=5"), count: 20)
        XCTAssertEqual(quit(w), .restoreFailed)
        XCTAssertNotNil(store.record)
    }
}

