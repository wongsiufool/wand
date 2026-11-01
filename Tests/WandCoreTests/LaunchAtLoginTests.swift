import XCTest
import WandCore

/// FEAT-03: the menu item's rules (design N2), the 12 → 13 migration, one instance only.
final class LaunchAtLoginTests: XCTestCase {
    func testMechanismByMacOSVersion() {
        XCTAssertEqual(LoginItemMechanism(osMajorVersion: 11), .helper)
        XCTAssertEqual(LoginItemMechanism(osMajorVersion: 12), .helper)
        XCTAssertEqual(LoginItemMechanism(osMajorVersion: 13), .appService)
        XCTAssertEqual(LoginItemMechanism(osMajorVersion: 26), .appService)
    }

    func testMenuItemRules() {
        let on = LaunchAtLoginItem(registration: .enabled, inApplicationsFolder: true)
        XCTAssertTrue(on.isOn); XCTAssertTrue(on.isEnabled); XCTAssertEqual(on.action, .unregister)
        let off = LaunchAtLoginItem(registration: .notRegistered, inApplicationsFolder: true)
        XCTAssertFalse(off.isOn); XCTAssertTrue(off.isEnabled); XCTAssertEqual(off.action, .register)
        let pending = LaunchAtLoginItem(registration: .requiresApproval, inApplicationsFolder: true)
        XCTAssertTrue(pending.pendingApproval); XCTAssertFalse(pending.isOn); XCTAssertEqual(pending.action, .openSettings)
        let outside = LaunchAtLoginItem(registration: .notRegistered, inApplicationsFolder: false)
        XCTAssertTrue(outside.needsApplicationsFolder); XCTAssertFalse(outside.isEnabled); XCTAssertEqual(outside.action, .none)
        // Already on while outside /Applications: still switchable off.
        let onOutside = LaunchAtLoginItem(registration: .enabled, inApplicationsFolder: false)
        XCTAssertFalse(onOutside.needsApplicationsFolder); XCTAssertEqual(onOutside.action, .unregister)
    }

    func testUpgradeFrom12To13MovesToTheAppServiceOnce() {
        XCTAssertEqual(LaunchAtLoginMigration.plan(mechanism: .appService, helperFlag: true, appService: .notRegistered),
                       [.disableHelper, .registerAppService, .clearHelperFlag])
        // Already registered on 13 (e.g. re-run after a partial migration): only clean up.
        XCTAssertEqual(LaunchAtLoginMigration.plan(mechanism: .appService, helperFlag: true, appService: .enabled),
                       [.disableHelper, .clearHelperFlag])
        // Switched off by the user in Login Items: keep it off, do not re-register.
        XCTAssertEqual(LaunchAtLoginMigration.plan(mechanism: .appService, helperFlag: true, appService: .requiresApproval),
                       [.disableHelper, .clearHelperFlag])
        XCTAssertEqual(LaunchAtLoginMigration.plan(mechanism: .appService, helperFlag: false, appService: .notRegistered), [])
        XCTAssertEqual(LaunchAtLoginMigration.plan(mechanism: .helper, helperFlag: true, appService: nil), [])
    }

    private let me = SingleInstance.Instance(pid: 400, launchDate: 20)
    private let old = SingleInstance.Instance(pid: 500, launchDate: 10)

    /// An older instance that stays running: hand over after the wait.
    func testOlderInstanceStillRunningGetsTheHandOver() {
        var waits = 0
        let d = SingleInstance.resolve(me: me, others: { [old] in [old] }, wait: { _ in waits += 1 })
        XCTAssertEqual(d, .handOver(to: 500))
        XCTAssertEqual(waits, 20, "about 2 s in 0.1 s steps")
    }

    /// R1: the older instance is quitting ("Quit & Reopen"): it disappears during the wait,
    /// this one starts normally — no more "both gone".
    func testOlderInstanceThatQuitsDuringTheWaitLetsThisOneStart() {
        var calls = 0
        let d = SingleInstance.resolve(me: me, others: { [old] in
            calls += 1
            return calls <= 3 ? [old] : []
        }, wait: { _ in })
        XCTAssertEqual(d, .proceed)
        XCTAssertEqual(calls, 4)
    }

    /// R2: this process missing from the system's list (binary run directly) is still compared:
    /// `me` is always part of the decision.
    func testDirectlyRunBinaryStillHandsOver() {
        let d = SingleInstance.resolve(me: me, others: { [old] in [old] }, wait: { _ in }, timeout: 0)
        XCTAssertEqual(d, .handOver(to: 500))
    }

    func testTheOldestNeverWaitsOrQuits() {
        var waits = 0
        let newer = SingleInstance.Instance(pid: 600, launchDate: 30)
        XCTAssertEqual(SingleInstance.resolve(me: old, others: { [me, newer] in [me, newer] }, wait: { _ in waits += 1 }), .proceed)
        XCTAssertEqual(waits, 0)
        // Same start time: the lower pid is the older one.
        let twin = SingleInstance.Instance(pid: 8, launchDate: 1)
        XCTAssertEqual(SingleInstance.resolve(me: .init(pid: 9, launchDate: 1), others: { [twin] }, wait: { _ in }, timeout: 0),
                       .handOver(to: 8))
    }
}
