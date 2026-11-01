import XCTest
import WandCore

/// FEAT-01: what can be held, which keys a hold presses, the ledger, the repeater.
final class ActionHoldTests: XCTestCase {
    private let a = InputHoldID(device: DeviceID("A"), button: "siri")
    private let b = InputHoldID(device: DeviceID("A"), button: "tv")
    private let qwerty = ActionKeyResolver.ansi

    private func keys(_ action: RemoteAction, shortcut: ActionShortcut? = nil) -> [HoldKey]? {
        ActionHold.keys(for: ActionPlanner.command(for: action, resolver: qwerty, shortcut: shortcut))
    }

    // MARK: Capability

    func testCapabilities() {
        XCTAssertEqual(ActionHold.capability(.rightCmd), .hold)
        XCTAssertEqual(ActionHold.capability(.cmdC), .hold)
        XCTAssertEqual(ActionHold.capability(.learnedShortcut), .hold)
        XCTAssertEqual(ActionHold.capability(.leftClick), .hold)
        XCTAssertEqual(ActionHold.capability(.up), .repeating)
        XCTAssertEqual(ActionHold.capability(.pageDown), .repeating)
        XCTAssertEqual(ActionHold.capability(.cursorLeft), .repeating)
        XCTAssertEqual(ActionHold.capability(.customText), .none)
        XCTAssertEqual(ActionHold.capability(.openApp), .none)
        XCTAssertEqual(ActionHold.effectiveMode(.hold, for: .customText), .tap)
        XCTAssertEqual(ActionHold.effectiveMode(.hold, for: .rightCmd), .hold)
    }

    func testPanelTagsAndDoubleClickExclusion() {
        XCTAssertEqual(ActionHold.tag(.hold, for: .rightCmd), .hold)
        XCTAssertEqual(ActionHold.tag(.hold, for: .up), .repeating)
        XCTAssertNil(ActionHold.tag(.tap, for: .rightCmd))
        XCTAssertNil(ActionHold.tag(.hold, for: .openApp), "apps cannot be held")
        XCTAssertTrue(ActionHold.blocksDoubleClick(singleMode: .hold, singleAction: .cmdC))
        XCTAssertFalse(ActionHold.blocksDoubleClick(singleMode: .hold, singleAction: .customText))
        XCTAssertFalse(ActionHold.blocksDoubleClick(singleMode: .tap, singleAction: .cmdC))
    }

    func testLoneModifierTapSuggestsHold() {
        XCTAssertTrue(ActionHold.suggestsHold(learnedKeyCode: ActionKeyCode.rightCommand, mode: .tap))
        XCTAssertTrue(ActionHold.suggestsHold(learnedKeyCode: ActionKeyCode.function, mode: .tap))
        XCTAssertFalse(ActionHold.suggestsHold(learnedKeyCode: ActionKeyCode.rightCommand, mode: .hold))
        XCTAssertFalse(ActionHold.suggestsHold(learnedKeyCode: 0x28, mode: .tap), "⌘K is not a lone modifier")
        XCTAssertFalse(ActionHold.suggestsHold(learnedKeyCode: nil, mode: .tap))
    }

    func testVoiceQueries() {
        for q in ["语音", "语", "听写", "voice", "Voi", "dictation", " dict ", "第三方语音"] {
            XCTAssertTrue(ActionHold.isVoiceQuery(q), q)
        }
        for q in ["", "v", "enter", "cmd", "音乐"] {
            XCTAssertFalse(ActionHold.isVoiceQuery(q), q)
        }
    }

    // MARK: Keys a hold presses

    func testHoldKeysFollowTheTapCommand() {
        XCTAssertEqual(keys(.rightCmd), [.modifier(ActionKeyCode.rightCommand, .command)])
        XCTAssertEqual(keys(.enter), [.key(ActionKeyCode.returnKey)])
        XCTAssertEqual(keys(.cmdC), [.modifier(ActionKeyCode.command, .command), .key(0x08)])
        XCTAssertEqual(keys(.shiftTab), [.modifier(ActionKeyCode.shift, .shift), .key(ActionKeyCode.tab)])
        XCTAssertEqual(keys(.fn), [.function])
        XCTAssertEqual(keys(.leftClick), [.mouse(.left)])
        // Learned: lone right ⌘, and ⌘K.
        XCTAssertEqual(keys(.learnedShortcut, shortcut: ActionShortcut(keyCode: ActionKeyCode.rightCommand, modifiers: .command)),
                       [.modifier(ActionKeyCode.rightCommand, .command)])
        XCTAssertEqual(keys(.learnedShortcut, shortcut: ActionShortcut(keyCode: 0x28, modifiers: .command)),
                       [.modifier(ActionKeyCode.command, .command), .key(0x28)])
        XCTAssertNil(keys(.customText))
    }

    // MARK: Ledger

    /// Push-to-talk: right ⌘ down on press, up (flags cleared) on release.
    func testHoldThenRelease() {
        let ledger = HoldLedger()
        let down = ledger.press(a, keys: [.modifier(ActionKeyCode.rightCommand, .command)])
        XCTAssertEqual(down, [.key(code: ActionKeyCode.rightCommand, down: true, modifiers: .command)])
        XCTAssertEqual(ledger.flags, .command)
        let up = ledger.release(a)
        XCTAssertEqual(up, [.key(code: ActionKeyCode.rightCommand, down: false, modifiers: [])])
        XCTAssertEqual(ledger.flags, [])
        XCTAssertTrue(ledger.isEmpty)
    }

    /// Constraint 2: two remote keys on one modifier — the first release does not let go.
    func testSharedModifierIsReleasedByTheLastHolderOnly() {
        let ledger = HoldLedger()
        let cmd = HoldKey.modifier(ActionKeyCode.command, .command)
        XCTAssertEqual(ledger.press(a, keys: [cmd]).count, 1)
        XCTAssertEqual(ledger.press(b, keys: [cmd, .key(0x08)]), [.key(code: 0x08, down: true, modifiers: .command)],
                       "⌘ is already down: only C goes down, with ⌘ in its flags")
        XCTAssertEqual(ledger.release(a), [], "b still holds ⌘")
        XCTAssertEqual(ledger.flags, .command)
        XCTAssertEqual(ledger.release(b), [.key(code: 0x08, down: false, modifiers: .command),
                                           .key(code: ActionKeyCode.command, down: false, modifiers: [])])
        XCTAssertEqual(ledger.flags, [], "final flags are clear")
    }

    /// Constraint 2: what is released is what the press recorded, whatever the mapping became.
    func testReleaseUsesWhatThePressRecorded() {
        let ledger = HoldLedger()
        _ = ledger.press(a, keys: [.modifier(ActionKeyCode.rightOption, .option)])
        // (the mapping is changed to right ⌘ meanwhile: irrelevant to the release)
        XCTAssertEqual(ledger.release(a), [.key(code: ActionKeyCode.rightOption, down: false, modifiers: [])])
    }

    func testReleaseAllLetsGoOfEverything() {
        let ledger = HoldLedger()
        _ = ledger.press(a, keys: [.function])
        _ = ledger.press(b, keys: [.modifier(ActionKeyCode.shift, .shift), .key(ActionKeyCode.tab)])
        let ups = ledger.releaseAll()
        XCTAssertEqual(ups.count, 3)
        XCTAssertEqual(ledger.flags, [])
        XCTAssertTrue(ledger.isEmpty)
        XCTAssertEqual(ledger.releaseAll(), [])
    }

    func testDoublePressOfTheSameHolderIsIgnored() {
        let ledger = HoldLedger()
        XCTAssertEqual(ledger.press(a, keys: [.key(1)]).count, 1)
        XCTAssertEqual(ledger.press(a, keys: [.key(1)]), [])
        XCTAssertEqual(ledger.release(a).count, 1)
        XCTAssertEqual(ledger.release(a), [])
    }

    func testFnAndMouseEvents() {
        let ledger = HoldLedger()
        XCTAssertEqual(ledger.press(a, keys: [.function]), [.flagsChanged(code: ActionKeyCode.function, modifiers: .function)])
        XCTAssertEqual(ledger.release(a), [.flagsChanged(code: ActionKeyCode.function, modifiers: [])])
        XCTAssertEqual(ledger.press(b, keys: [.mouse(.left)]), [.mouse(button: .left, down: true, clickCount: 1)])
        XCTAssertEqual(ledger.release(b), [.mouse(button: .left, down: false, clickCount: 1)])
    }

    // MARK: Repeater

    func testRepeatFiresOnPressAfterTheDelayThenAtTheRateUntilReleased() {
        let clock = ManualClock()
        let scheduler = InputManualScheduler(clock: clock)
        let repeater = HoldRepeater(scheduler: scheduler)
        var fires: [TimeInterval] = []
        repeater.begin(a, initialDelay: 0.5, interval: 0.1) { fires.append(clock.now) }
        XCTAssertEqual(fires, [0])
        scheduler.advance(to: 0.45)
        XCTAssertEqual(fires.count, 1, "nothing before the initial delay")
        scheduler.advance(to: 0.75)
        XCTAssertEqual(fires.map { ($0 * 100).rounded() / 100 }, [0, 0.5, 0.6, 0.7])
        repeater.end(a)
        scheduler.advance(to: 2)
        XCTAssertEqual(fires.count, 4, "stops on release")
        XCTAssertTrue(repeater.isEmpty)
    }

    func testEndAllStopsEveryRepeat() {
        let clock = ManualClock()
        let scheduler = InputManualScheduler(clock: clock)
        let repeater = HoldRepeater(scheduler: scheduler)
        var count = 0
        repeater.begin(a, initialDelay: 0.2, interval: 0.1) { count += 1 }
        repeater.begin(b, initialDelay: 0.2, interval: 0.1) { count += 1 }
        repeater.endAll()
        scheduler.advance(to: 1)
        XCTAssertEqual(count, 2, "only the immediate fires")
    }

    // MARK: Picker footer (D1, F3)

    func testVoiceSearchIsPendingUntilAPick() {
        var footer = PickerTriggerMode(initial: .tap)
        footer.searchChanged("语音")
        XCTAssertEqual(footer.mode, .hold)
        XCTAssertTrue(footer.showsVoiceTip)
        XCTAssertNil(footer.modeToWrite(picked: nil), "esc / click outside: the target keeps Tap")
        XCTAssertEqual(footer.modeToWrite(picked: .rightCmd), .hold, "written with the pick")
        XCTAssertNil(footer.modeToWrite(picked: RemoteAction.none))
    }

    func testLeavingTheVoiceSearchRestoresUnlessTheUserChose() {
        var footer = PickerTriggerMode(initial: .tap)
        footer.searchChanged("voice")
        footer.searchChanged("enter")
        XCTAssertEqual(footer.mode, .tap)
        XCTAssertFalse(footer.showsVoiceTip)
        footer.searchChanged("听写")
        footer.choose(.hold)
        XCTAssertFalse(footer.showsVoiceTip)
        footer.searchChanged("")
        XCTAssertEqual(footer.mode, .hold, "the user's choice stands")
        XCTAssertEqual(footer.modeToWrite(picked: .fn), .hold)
    }

    func testAHeldTargetIsNotSwitchedAndUnchangedModeIsNotWritten() {
        var footer = PickerTriggerMode(initial: .hold)
        footer.searchChanged("语音")
        XCTAssertFalse(footer.showsVoiceTip, "already Hold: nothing to switch")
        XCTAssertNil(footer.modeToWrite(picked: .rightCmd))
        footer.choose(.tap)
        XCTAssertEqual(footer.modeToWrite(picked: .rightCmd), .tap)
    }
}
