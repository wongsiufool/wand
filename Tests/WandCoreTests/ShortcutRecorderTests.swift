import XCTest
import WandCore

/// NEW-11: learning a shortcut records the combination, not the first modifier pressed.
final class ShortcutRecorderTests: XCTestCase {
    typealias K = ShortcutKeyCode
    let kKey: UInt16 = 0x28   // kVK_ANSI_K

    private func down(_ code: UInt16, _ mods: ShortcutModifiers = [], repeat isRepeat: Bool = false) -> ShortcutRecorder.Event {
        .keyDown(keyCode: code, modifiers: mods, isRepeat: isRepeat)
    }

    private func flags(_ code: UInt16, _ mods: ShortcutModifiers) -> ShortcutRecorder.Event {
        .flagsChanged(keyCode: code, modifiers: mods)
    }

    private func run(_ events: [ShortcutRecorder.Event]) -> [ShortcutRecorder.Outcome] {
        let recorder = ShortcutRecorder()
        return events.map(recorder.handle)
    }

    func testCommandK() {
        let out = run([flags(K.command, .command), down(kKey, .command)])
        XCTAssertEqual(out, [.pending, .recorded(.init(keyCode: kKey, modifiers: .command, isModifierOnly: false))])
    }

    func testCommandShiftK() {
        let out = run([flags(K.command, .command), flags(K.shift, [.command, .shift]), down(kKey, [.command, .shift])])
        XCTAssertEqual(out.last, .recorded(.init(keyCode: kKey, modifiers: [.command, .shift], isModifierOnly: false)))
        XCTAssertEqual(out.dropLast(), [.pending, .pending], "holding modifiers alone saves nothing")
    }

    func testRightCommandAlone() {
        let out = run([flags(K.rightCommand, .command), flags(K.rightCommand, [])])
        XCTAssertEqual(out, [.pending, .recorded(.init(keyCode: K.rightCommand, modifiers: .command, isModifierOnly: true))])
        let left = run([flags(K.command, .command), flags(K.command, [])])
        XCTAssertEqual(left.last, .recorded(.init(keyCode: K.command, modifiers: .command, isModifierOnly: true)),
                       "left and right are told apart by key code")
    }

    func testFnAlone() {
        let out = run([flags(K.function, .function), flags(K.function, [])])
        XCTAssertEqual(out.last, .recorded(.init(keyCode: K.function, modifiers: .function, isModifierOnly: true)))
    }

    func testTwoModifiersReleasedWithoutAKeyIsAbandoned() {
        let recorder = ShortcutRecorder()
        let out = [flags(K.command, .command), flags(K.shift, [.command, .shift]),
                   flags(K.shift, .command), flags(K.command, [])].map(recorder.handle)
        XCTAssertEqual(out, [.pending, .pending, .pending, .pending])
        XCTAssertFalse(recorder.isFinished, "learning goes on")
        XCTAssertEqual(recorder.handle(down(kKey)), .recorded(.init(keyCode: kKey, modifiers: [], isModifierOnly: false)))
    }

    func testLeftAndRightOfTheSameModifierTogetherIsAbandoned() {
        let out = run([flags(K.command, .command), flags(K.rightCommand, .command),
                       flags(K.rightCommand, .command), flags(K.command, [])])
        XCTAssertEqual(out, [.pending, .pending, .pending, .pending])
    }

    func testModifierHeldThenKeyIsNotTheLoneModifier() {
        // Cmd down, K down (recorded); a lone release can never come after.
        let recorder = ShortcutRecorder()
        XCTAssertEqual(recorder.handle(flags(K.command, .command)), .pending)
        XCTAssertEqual(recorder.handle(down(kKey, .command)), .recorded(.init(keyCode: kKey, modifiers: .command, isModifierOnly: false)))
        XCTAssertEqual(recorder.handle(flags(K.command, [])), .pending, "finished: nothing more")
    }

    func testHoldingAModifierThenEscCancels() {
        XCTAssertEqual(run([flags(K.command, .command), down(K.escape, .command)]), [.pending, .cancelled])
        XCTAssertEqual(run([down(K.escape)]), [.cancelled])
        XCTAssertEqual(run([down(K.escape, [], repeat: true)]), [.cancelled])
    }

    func testRepeatsAndCapsLockAreIgnored() {
        XCTAssertEqual(run([down(kKey, .command, repeat: true)]), [.pending])
        XCTAssertEqual(run([flags(K.capsLock, []), down(K.capsLock)]), [.pending, .pending])
    }

    func testModifierHeldSinceBeforeLearning() {
        // Shift held when learning started (its press was never seen), Cmd tapped alone.
        let out = run([flags(K.command, [.shift, .command]), flags(K.command, .shift)])
        XCTAssertEqual(out, [.pending, .pending], "not a lone Cmd while Shift is down")
        // Release of a key whose press was never seen does nothing.
        XCTAssertEqual(run([flags(K.shift, [])]), [.pending])
    }

    // MARK: U2: a result only shows while the learned shortcut is the mapping

    func testSavedResultDisappearsWhenTheMappingMovesAway() {
        var field = ShortcutLearnField()
        field.start()
        field.finish(.recorded(ShortcutRecorder.Shortcut(keyCode: 0x28, modifiers: .command, isModifierOnly: false)))
        field.mappingChanged(to: .learnedShortcut)
        XCTAssertEqual(field.phase, .saved)
        field.mappingChanged(to: .none)
        XCTAssertEqual(field.phase, .hidden)
    }

    func testCancelledResultAlsoDisappears() {
        var field = ShortcutLearnField()
        field.start()
        field.finish(.cancelled)
        field.mappingChanged(to: .cmdC)
        XCTAssertEqual(field.phase, .hidden)
    }

    func testRecordingIsNotInterrupted() {
        var field = ShortcutLearnField()
        field.start()
        field.mappingChanged(to: .none)
        XCTAssertEqual(field.phase, .waiting)
    }
}

