import XCTest
import WandCore

private let a = DeviceID("pdu:A")
private let b = DeviceID("pdu:B")

final class RemoteRosterTests: XCTestCase {
    func testConnectedFirstMostRecentlyUsedFirst() {
        var roster = RemoteRoster()
        roster.update(connected: [(a, .a2540)], primary: a, now: 10)
        roster.update(connected: [(a, .a2540), (b, .a1513)], primary: b, now: 20)
        XCTAssertEqual(roster.rows.map(\.id), [b, a])
        roster.update(connected: [(a, .a2540), (b, .a1513)], primary: a, now: 30)   // a pressed
        XCTAssertEqual(roster.rows.map(\.id), [a, b])
        XCTAssertEqual(roster.connectedCount, 2)
    }

    func testDisconnectedRemoteStaysWithItsTime() {
        var roster = RemoteRoster()
        roster.update(connected: [(a, .a2540), (b, .a1513)], primary: a, now: 0)
        roster.update(connected: [(a, .a2540)], primary: a, now: 100)
        XCTAssertEqual(roster.rows.map(\.id), [a, b])
        XCTAssertEqual(roster.entries[b]?.isConnected, false)
        XCTAssertEqual(roster.entries[b]?.disconnectedAt, 100)
        XCTAssertEqual(roster.connectedCount, 1)
        XCTAssertEqual(roster.totalCount, 2)
        XCTAssertEqual(RemoteRowStatus(roster.entries[b]!, now: 100 + 5 * 60 + 10), .disconnected(.minutes(5)))
        XCTAssertEqual(RemoteRowStatus(roster.entries[a]!, now: 999), .connected)
    }

    func testReconnectClearsDisconnection() {
        var roster = RemoteRoster()
        roster.update(connected: [(a, .a2854)], primary: a, now: 0)
        roster.update(connected: [], primary: nil, now: 5)
        roster.update(connected: [(a, .a2854)], primary: a, now: 9)
        XCTAssertEqual(roster.entries[a]?.isConnected, true)
        XCTAssertNil(roster.entries[a]?.disconnectedAt)
    }

    func testBatteryDefaultsToUnavailableAndCanBeSet() {
        var roster = RemoteRoster()
        roster.update(connected: [(a, .a2540)], primary: a, now: 0)
        XCTAssertEqual(roster.entries[a]?.battery, .unavailable)
        roster.setBattery(.percent(15), for: a)
        XCTAssertEqual(roster.entries[a]?.battery.isLow, true)
        XCTAssertFalse(RemoteBattery.percent(20).isLow)
    }

    func testRelativeAgo() {
        XCTAssertEqual(RelativeAgo(seconds: 0), .justNow)
        XCTAssertEqual(RelativeAgo(seconds: 59), .justNow)
        XCTAssertEqual(RelativeAgo(seconds: 60), .minutes(1))
        XCTAssertEqual(RelativeAgo(seconds: 3599), .minutes(59))
        XCTAssertEqual(RelativeAgo(seconds: 7300), .hours(2))
        XCTAssertEqual(RelativeAgo(seconds: -5), .justNow)
    }

    func testSectionCount() {
        XCTAssertEqual(RemoteSectionCount(connected: 0, total: 0), .none)
        XCTAssertEqual(RemoteSectionCount(connected: 1, total: 1), .none)
        XCTAssertEqual(RemoteSectionCount(connected: 2, total: 2), .count(2))
        XCTAssertEqual(RemoteSectionCount(connected: 1, total: 2), .partial(connected: 1, total: 2))
        XCTAssertEqual(RemoteSectionCount(connected: 0, total: 1), .partial(connected: 0, total: 1))
    }
}

final class PermissionPromptTests: XCTestCase {
    private func status(ax: Bool, im: PermissionAccess, tap: Bool = true) -> PermissionStatus {
        PermissionStatus(accessibility: ax, inputMonitoring: im, eventTapRunning: tap, hidOpen: true)
    }

    func testPromptsAccessibilityFirst() {
        XCTAssertEqual(PermissionPrompt.prompts(for: nil), [])
        XCTAssertEqual(PermissionPrompt.prompts(for: status(ax: true, im: .granted)), [])
        XCTAssertEqual(PermissionPrompt.prompts(for: status(ax: false, im: .granted)), [.accessibility])
        XCTAssertEqual(PermissionPrompt.prompts(for: status(ax: true, im: .unknown)), [.inputMonitoring])
        XCTAssertEqual(PermissionPrompt.prompts(for: status(ax: false, im: .denied)), [.accessibility, .inputMonitoring])
        // A tap that is not running with both permissions granted is not a menu prompt.
        XCTAssertEqual(PermissionPrompt.prompts(for: status(ax: true, im: .granted, tap: false)), [])
    }

    func testRevokedOnlyWhileRunning() {
        XCTAssertEqual(PermissionPrompt.revoked(from: nil, to: status(ax: false, im: .denied)), [])
        XCTAssertEqual(PermissionPrompt.revoked(from: status(ax: true, im: .granted), to: status(ax: false, im: .granted)),
                       [.accessibility])
        XCTAssertEqual(PermissionPrompt.revoked(from: status(ax: true, im: .granted), to: status(ax: true, im: .denied)),
                       [.inputMonitoring])
        XCTAssertEqual(PermissionPrompt.revoked(from: status(ax: false, im: .denied), to: status(ax: false, im: .denied)), [])
        XCTAssertEqual(PermissionPrompt.revoked(from: status(ax: false, im: .denied), to: status(ax: true, im: .granted)), [])
    }
}

final class OnboardingChecklistTests: XCTestCase {
    private func status(ax: Bool = true, im: PermissionAccess = .granted, tap: Bool = true) -> PermissionStatus {
        PermissionStatus(accessibility: ax, inputMonitoring: im, eventTapRunning: tap, hidOpen: true)
    }

    func testEverythingDone() {
        let c = OnboardingChecklist(status: status(), tapAttempts: 0,
                                    remote: OnboardingRemoteProgress(model: .a2540, firstButton: "playPause", touchSeen: true))
        XCTAssertEqual(c.accessibility.state, .ok)
        XCTAssertEqual(c.inputMonitoring.state, .ok)
        XCTAssertEqual(c.remote.state, .ok)
        XCTAssertEqual(c.remote.status, .ready)
        XCTAssertEqual(c.remote.button, .pairingGuide, "shown in every state (O5)")
        XCTAssertEqual(c.footer, .allDone)
        XCTAssertEqual(c.remote.steps.last?.1, .battery(.unavailable))
        XCTAssertEqual(c.remote.steps.last?.0, .todo)
    }

    func testMissingPermissionsOfferSettings() {
        let c = OnboardingChecklist(status: status(ax: false, im: .denied, tap: false), tapAttempts: 3, remote: OnboardingRemoteProgress())
        XCTAssertEqual(c.accessibility.button, .openAccessibilitySettings)
        XCTAssertEqual(c.inputMonitoring.status, .notGranted)
        XCTAssertEqual(c.inputMonitoring.button, .openInputMonitoringSettings)
        XCTAssertEqual(c.footer, .requiredMissing)
    }

    func testGrantedButTapNotRunningOffersRetryWithAttempts() {
        let c = OnboardingChecklist(status: status(tap: false), tapAttempts: 2, remote: OnboardingRemoteProgress())
        XCTAssertEqual(c.inputMonitoring.state, .warn)
        XCTAssertEqual(c.inputMonitoring.status, .tapNotRunning)
        XCTAssertEqual(c.inputMonitoring.button, .retry)
        XCTAssertEqual(c.inputMonitoring.steps.map(\.1), [.permissionGranted, .tapFailed(attempts: 2)])
        XCTAssertEqual(c.footer, .requiredDoneTapPending)
    }

    func testTapWaitsForAccessibilityInsteadOfBlamingInputMonitoring() {
        let c = OnboardingChecklist(status: status(ax: false, tap: false), tapAttempts: 1, remote: OnboardingRemoteProgress())
        XCTAssertEqual(c.inputMonitoring.steps.map(\.1), [.permissionGranted, .tapWaitingForAccessibility])
        XCTAssertNil(c.inputMonitoring.button)
    }

    func testRemoteStepsProgress() {
        var progress = OnboardingRemoteProgress()
        var c = OnboardingChecklist(status: status(), tapAttempts: 0, remote: progress)
        XCTAssertEqual(c.remote.steps.map(\.0), [.wait, .todo, .todo, .todo])
        XCTAssertEqual(c.remote.steps.last?.1, .batteryPending, "battery is checked after connecting (O3)")
        XCTAssertEqual(c.remote.status, .waitingForRemote, "O10")
        XCTAssertEqual(c.remote.button, .pairingGuide)

        progress.model = .a2854
        c = OnboardingChecklist(status: status(), tapAttempts: 0, remote: progress)
        XCTAssertEqual(c.remote.status, .checking)
        XCTAssertEqual(c.remote.steps.map(\.1), [.deviceFound(.a2854), .pressAnyKey, .swipePrompt, .battery(.unavailable)])
        XCTAssertEqual(c.remote.steps.map(\.0), [.ok, .wait, .wait, .todo])

        progress.firstButton = "menu"
        c = OnboardingChecklist(status: status(), tapAttempts: 0, remote: progress)
        XCTAssertEqual(c.remote.steps[1].1, .keyReceived("menu"))
        XCTAssertEqual(c.remote.state, .wait)

        progress.touchSeen = true
        c = OnboardingChecklist(status: status(), tapAttempts: 0, remote: progress)
        XCTAssertEqual(c.remote.state, .ok)
    }

    func testUnknownStatusBeforeFirstSampleIsNotReady() {
        let c = OnboardingChecklist(status: nil, tapAttempts: 0, remote: OnboardingRemoteProgress())
        XCTAssertEqual(c.footer, .requiredMissing)
        XCTAssertEqual(c.accessibility.state, .warn)
    }
}

final class PermissionBannerTests: XCTestCase {
    private func status(ax: Bool, im: PermissionAccess) -> PermissionStatus {
        PermissionStatus(accessibility: ax, inputMonitoring: im, eventTapRunning: true, hidOpen: true)
    }

    func testBannerFollowsMissingPermissions() {
        XCTAssertEqual(PermissionBanner(nil), .none)
        XCTAssertEqual(PermissionBanner(status(ax: true, im: .granted)), .none)
        XCTAssertEqual(PermissionBanner(status(ax: false, im: .granted)), .accessibility)
        XCTAssertEqual(PermissionBanner(status(ax: true, im: .denied)), .inputMonitoring)
        XCTAssertEqual(PermissionBanner(status(ax: false, im: .unknown)), .both)
    }

    func testButtonOpensAccessibilityWheneverItIsMissing() {
        XCTAssertEqual(PermissionBanner.both.settingsPane, .accessibility)
        XCTAssertEqual(PermissionBanner.inputMonitoring.settingsPane, .inputMonitoring)
        XCTAssertNil(PermissionBanner.none.settingsPane)
    }
}

final class ShortcutLearnFieldTests: XCTestCase {
    func testWaitingHoldingAndSaved() {
        var field = ShortcutLearnField()
        XCTAssertEqual(field.phase, .hidden)
        field.start()
        XCTAssertEqual(field.phase, .waiting)
        field.flagsChanged(keyCode: ShortcutKeyCode.command, modifiers: .command)
        XCTAssertEqual(field.phase, .holding)
        XCTAssertEqual(field.heldKeys, [ShortcutKeyCode.command])
        field.flagsChanged(keyCode: ShortcutKeyCode.rightShift, modifiers: [.command, .shift])
        XCTAssertEqual(field.heldKeys, [ShortcutKeyCode.command, ShortcutKeyCode.rightShift])
        field.flagsChanged(keyCode: ShortcutKeyCode.rightShift, modifiers: .command)
        XCTAssertEqual(field.heldKeys, [ShortcutKeyCode.command])
        field.finish(.recorded(ShortcutRecorder.Shortcut(keyCode: 0x28, modifiers: .command, isModifierOnly: false)))
        XCTAssertEqual(field.phase, .saved)
        XCTAssertTrue(field.heldKeys.isEmpty)
        XCTAssertFalse(field.isRecording)
    }

    func testReleasingAllModifiersGoesBackToWaiting() {
        var field = ShortcutLearnField()
        field.start()
        field.flagsChanged(keyCode: ShortcutKeyCode.rightCommand, modifiers: .command)
        field.flagsChanged(keyCode: ShortcutKeyCode.rightCommand, modifiers: [])
        XCTAssertEqual(field.phase, .waiting)
        field.finish(.pending)
        XCTAssertEqual(field.phase, .waiting)
    }

    func testCancelAndReset() {
        var field = ShortcutLearnField()
        field.start()
        field.finish(.cancelled)
        XCTAssertEqual(field.phase, .cancelled)
        field.flagsChanged(keyCode: ShortcutKeyCode.command, modifiers: .command)
        XCTAssertEqual(field.phase, .cancelled, "events after the end are ignored")
        field.reset()
        XCTAssertEqual(field.phase, .hidden)
    }

    func testModifierReleasedWithoutItsOwnEventIsDropped() {
        var field = ShortcutLearnField()
        field.start()
        field.flagsChanged(keyCode: ShortcutKeyCode.command, modifiers: .command)
        field.flagsChanged(keyCode: ShortcutKeyCode.option, modifiers: .option)   // ⌘ gone from the flags
        XCTAssertEqual(field.heldKeys, [ShortcutKeyCode.option])
    }
}

final class OnboardingFooterTests: XCTestCase {
    func testWelcomeModeGatesGetStartedOnRequiredItems() {
        XCTAssertEqual(OnboardingFooterButtons(mode: .welcome, footer: .requiredMissing),
                       OnboardingFooterButtons(showsLater: true, primary: .getStarted, primaryEnabled: false, showsReturnHint: true))
        XCTAssertEqual(OnboardingFooterButtons(mode: .welcome, footer: .requiredDoneTapPending),
                       OnboardingFooterButtons(showsLater: true, primary: .getStarted, primaryEnabled: true, showsReturnHint: true))
        XCTAssertEqual(OnboardingFooterButtons(mode: .welcome, footer: .allDone),
                       OnboardingFooterButtons(showsLater: false, primary: .getStarted, primaryEnabled: true, showsReturnHint: true))
    }

    func testSetupModeOnlyHasDone() {
        for footer in [OnboardingChecklist.Footer.requiredMissing, .requiredDoneTapPending, .allDone] {
            XCTAssertEqual(OnboardingFooterButtons(mode: .setup, footer: footer),
                           OnboardingFooterButtons(showsLater: false, primary: .done, primaryEnabled: true, showsReturnHint: false))
        }
    }
}

final class LaunchAtLoginItemTests: XCTestCase {
    func testDisplayStates() {
        let on = LaunchAtLoginItem(registration: .enabled, inApplicationsFolder: true)
        XCTAssertTrue(on.isOn); XCTAssertFalse(on.isEnabled); XCTAssertFalse(on.pendingApproval)
        let pending = LaunchAtLoginItem(registration: .requiresApproval, inApplicationsFolder: true)
        XCTAssertTrue(pending.pendingApproval); XCTAssertTrue(pending.isEnabled); XCTAssertFalse(pending.isOn)
        let outside = LaunchAtLoginItem(registration: .notRegistered, inApplicationsFolder: false)
        XCTAssertTrue(outside.needsApplicationsFolder); XCTAssertFalse(outside.isEnabled)
        let old = LaunchAtLoginItem(registration: .unsupported, inApplicationsFolder: true)
        XCTAssertFalse(old.isOn); XCTAssertFalse(old.isEnabled); XCTAssertFalse(old.needsApplicationsFolder)
    }
}
