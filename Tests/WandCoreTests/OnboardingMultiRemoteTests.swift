import XCTest
import WandCore

/// 3b: several remotes in the onboarding window (design notes D, "多台在线" rules).
final class OnboardingMultiRemoteTests: XCTestCase {
    private let a = DeviceID("A"), b = DeviceID("B"), c = DeviceID("C")

    private func remote(_ id: DeviceID, _ model: AppleRemoteModel = .a2540, at activity: Double,
                        battery: RemoteBattery = .unavailable) -> OnboardingRemote {
        OnboardingRemote(id: id, model: model, battery: battery, activity: activity)
    }

    // MARK: Which one is expanded

    func testLastOperatedExpandsAndOrderStaysByConnection() {
        var s = OnboardingMultiState()
        s.update([remote(a, at: 1)])
        s.update([remote(a, at: 1), remote(b, at: 2)])
        XCTAssertEqual(s.order, [a, b])
        XCTAssertEqual(s.expanded, b, "a new connection expands")
        s.update([remote(a, at: 5), remote(b, at: 2)])
        XCTAssertEqual(s.expanded, a, "a press or touch expands that one")
        XCTAssertEqual(s.order, [a, b], "rows never reorder")
    }

    func testClickLocksUntilTheWindowCloses() {
        var s = OnboardingMultiState()
        s.update([remote(a, at: 1), remote(b, at: 2)])
        s.choose(a)
        s.update([remote(a, at: 1), remote(b, at: 9)])
        XCTAssertEqual(s.expanded, a, "locked by the click")
        s.windowClosed()
        s.update([remote(a, at: 1), remote(b, at: 10)])
        XCTAssertEqual(s.expanded, b)
    }

    func testExpandedDisconnectingMovesToTheLastUsedStillConnected() {
        var s = OnboardingMultiState()
        s.update([remote(a, at: 3), remote(b, at: 1), remote(c, at: 2)])
        s.choose(a)
        s.update([remote(b, at: 1), remote(c, at: 2)])
        XCTAssertEqual(s.expanded, c)
        XCTAssertFalse(s.isLocked)
        XCTAssertEqual(s.order, [b, c])
    }

    // MARK: Summary

    func testSummaryAndReadyCounting() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 1, battery: .percent(78)), remote(b, .a1513, at: 2)]
        s.update(remotes)
        let ledger: [DeviceID: OnboardingCheckLedger.Checks] = [
            a: .init(firstButton: "menu", touchSeen: true),
            b: .init(firstButton: "menu", touchSeen: false),
        ]
        let summary = OnboardingMultiSummary(state: s, remotes: remotes, checks: { ledger[$0] ?? .init() }, cursorDevice: a)
        // B does not move the pointer: its touch surface is not part of its check.
        XCTAssertEqual(summary.readyCount, 2)
        XCTAssertTrue(summary.isReady)
        XCTAssertEqual(summary.rows.map(\.missing), [[], []])
        XCTAssertEqual(summary.rows[0].drivesCursor, true)
        XCTAssertEqual(summary.rows[1].isExpanded, true)
        XCTAssertEqual(summary.rows[1].steps, [.init(.ok, .keyReceived("menu")), .init(.todo, .noCursor),
                                               .init(.todo, .battery(.unavailable))])
        XCTAssertTrue(summary.rows[0].steps.isEmpty, "collapsed rows list no steps")
    }

    func testCursorRemoteAsksForAPlainSwipeAndNothingCheckedIsChecking() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 2, battery: .percent(62)), remote(b, at: 1)]
        s.update(remotes)
        let summary = OnboardingMultiSummary(state: s, remotes: remotes, checks: { _ in .init() }, cursorDevice: a)
        XCTAssertEqual(summary.rows[0].steps, [.init(.wait, .pressThisRemote), .init(.wait, .swipeThisRemote),
                                               .init(.ok, .battery(.percent(62)))])
        XCTAssertEqual(summary.readyCount, 0)
        XCTAssertFalse(summary.isReady)
    }

    func testSameModelGetsAnOrdinal() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 1), remote(b, at: 2), remote(c, .a2854, at: 3)]
        s.update(remotes)
        let summary = OnboardingMultiSummary(state: s, remotes: remotes, checks: { _ in .init() }, cursorDevice: nil)
        XCTAssertEqual(summary.rows.map(\.ordinal), [nil, 2, nil])
    }

    // MARK: Checklist

    private func status() -> PermissionStatus {
        PermissionStatus(accessibility: true, inputMonitoring: .granted, eventTapRunning: true, hidOpen: true)
    }

    func testChecklistUsesTheDeviceListForTwoOrMore() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 1), remote(b, at: 2)]
        s.update(remotes)
        let none = OnboardingMultiSummary(state: s, remotes: remotes, checks: { _ in .init() }, cursorDevice: a)
        let checking = OnboardingChecklist(status: status(), tapAttempts: 0, remote: OnboardingRemoteProgress(model: .a2540), remotes: none)
        XCTAssertEqual(checking.remote.status, .remotes(ready: false, checked: 0, total: 2))
        XCTAssertEqual(checking.remote.state, .wait)
        XCTAssertTrue(checking.remote.steps.isEmpty)
        XCTAssertEqual(checking.footer, .remotesPending, "All set waits for the Siri Remote row, with no tap hint")
        let buttons = OnboardingFooterButtons(mode: .welcome, footer: checking.footer)
        XCTAssertTrue(buttons.showsLater)
        XCTAssertTrue(buttons.primaryEnabled)

        let done = OnboardingMultiSummary(state: s, remotes: remotes, checks: { $0 == self.a ? .init(firstButton: "tv", touchSeen: true) : .init() },
                                          cursorDevice: a)
        let ready = OnboardingChecklist(status: status(), tapAttempts: 0, remote: OnboardingRemoteProgress(model: .a2540), remotes: done)
        XCTAssertEqual(ready.remote.status, .remotes(ready: true, checked: 1, total: 2))
        XCTAssertEqual(ready.footer, .allDone)
    }

    /// The checked remote disconnecting re-judges with what is left (its record is gone).
    func testCheckedRemoteLeavingReJudges() {
        var s = OnboardingMultiState()
        var ledger = OnboardingCheckLedger()
        ledger.sync(connected: [a, b, c])
        _ = ledger.button("menu", device: a)
        _ = ledger.touch(device: a)
        s.update([remote(a, at: 1), remote(b, at: 2), remote(c, at: 3)])
        ledger.disconnected(a)
        ledger.sync(connected: [b, c])
        let remotes = [remote(b, at: 2), remote(c, at: 3)]
        s.update(remotes)
        let summary = OnboardingMultiSummary(state: s, remotes: remotes, checks: ledger.checks(for:), cursorDevice: b)
        XCTAssertEqual(summary.readyCount, 0)
        XCTAssertEqual(summary.total, 2)
    }

    func testOneRemoteKeepsTheSingleLayout() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 1)]
        s.update(remotes)
        let single = OnboardingMultiSummary(state: s, remotes: remotes, checks: { _ in .init() }, cursorDevice: a)
        let c = OnboardingChecklist(status: status(), tapAttempts: 0, remote: OnboardingRemoteProgress(model: .a2540), remotes: single)
        XCTAssertNil(c.remotes)
        XCTAssertEqual(c.remote.status, .checking)
        XCTAssertEqual(c.remote.steps.count, 4)
    }

    /// 11.2 item 13 (decided): the remote not moving the pointer is ready on buttons alone;
    /// the one moving it still needs its touch surface.
    func testOnlyThePointerRemoteNeedsATouch() {
        var s = OnboardingMultiState()
        let remotes = [remote(a, at: 1), remote(b, at: 2)]
        s.update(remotes)
        let ledger: [DeviceID: OnboardingCheckLedger.Checks] = [a: .init(firstButton: "menu"), b: .init(firstButton: "tv")]
        let summary = OnboardingMultiSummary(state: s, remotes: remotes, checks: { ledger[$0] ?? .init() }, cursorDevice: a)
        XCTAssertEqual(summary.rows.map(\.isReady), [false, true])
        XCTAssertEqual(summary.rows.map(\.missing), [[.touch], []])
        XCTAssertEqual(summary.readyCount, 1)
        // B (expanded, no pointer) shows the grey "not moving the pointer" step.
        XCTAssertEqual(summary.rows[1].steps[1], .init(.todo, .noCursor))
    }
}

