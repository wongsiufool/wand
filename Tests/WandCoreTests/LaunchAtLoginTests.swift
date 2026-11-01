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

    func testOnlyTheOldestInstanceStays() {
        let old = SingleInstance.Instance(pid: 500, launchDate: 10)
        let new = SingleInstance.Instance(pid: 400, launchDate: 20)
        XCTAssertTrue(SingleInstance.shouldQuit(me: 400, running: [old, new]))
        XCTAssertFalse(SingleInstance.shouldQuit(me: 500, running: [old, new]))
        XCTAssertFalse(SingleInstance.shouldQuit(me: 500, running: [old]))
        // Same launch date: the lower pid stays.
        XCTAssertTrue(SingleInstance.shouldQuit(me: 9, running: [.init(pid: 8, launchDate: 1), .init(pid: 9, launchDate: 1)]))
    }
}
