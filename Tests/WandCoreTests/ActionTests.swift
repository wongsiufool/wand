import XCTest
import WandCore

// MARK: - Fake keyboard layouts (BUG-03)

/// ANSI positions of the letters, inverted: key code → letter.
private let ansiByCode: [UInt16: Character] = Dictionary(uniqueKeysWithValues: ActionKeyCode.ansiLetters.map { ($1, $0) })

/// A layout that is QWERTY except for `swaps` (QWERTY letter → letter typed on that key), in
/// both states unless `commandIsQWERTY` (then the Command state is plain QWERTY).
private func layout(swapping swaps: [Character: Character], commandIsQWERTY: Bool = false,
                    commandLatin: Bool = true, plainLatin: Bool = true) -> ActionKeyLayout {
    ActionKeyLayout { code, state in
        guard let qwerty = ansiByCode[code] else { return code == 0x52 ? "0" : nil }   // keypad 0
        switch state {
        case .command:
            guard commandLatin else { return "ж" }
            return String(commandIsQWERTY ? qwerty : (swaps[qwerty] ?? qwerty))
        case .plain:
            guard plainLatin else { return "ж" }
            return String(swaps[qwerty] ?? qwerty)
        }
    }
}

/// French AZERTY letters: A↔Q, Z↔W swapped, M moved (only the letters matter here).
private let azerty = layout(swapping: ["q": "a", "a": "q", "w": "z", "z": "w", "m": ","])
/// Dvorak letters on QWERTY keys (subset covering the shortcut letters).
private let dvorakSwaps: [Character: Character] = [
    "s": "o", "d": "e", "f": "u", "z": ";", "x": "q", "c": "j", "v": "k", "b": "x",
    "q": "'", "w": ",", "e": ".", "r": "p", "t": "y", "y": "f", "u": "g", "i": "c", "o": "r",
    "p": "l", "h": "d", "j": "h", "k": "t", "l": "n", "n": "b", "m": "m", "g": "i",
]
private let dvorak = layout(swapping: dvorakSwaps)
private let dvorakQwertyCommand = layout(swapping: dvorakSwaps, commandIsQWERTY: true)

final class ActionKeyLayoutTests: XCTestCase {
    func testAZERTYTypesAOnTheQKey() {
        XCTAssertEqual(azerty.keyCode(for: "a", command: true), ActionKeyCode.ansiLetters["q"])
        XCTAssertEqual(azerty.keyCode(for: "q", command: true), ActionKeyCode.ansiLetters["a"])
        XCTAssertEqual(azerty.keyCode(for: "z", command: true), ActionKeyCode.ansiLetters["w"])
        XCTAssertEqual(azerty.keyCode(for: "c", command: true), ActionKeyCode.ansiLetters["c"])
    }

    func testUppercaseLooksUpTheLowercaseLetter() {
        XCTAssertEqual(azerty.keyCode(for: "A", command: false), ActionKeyCode.ansiLetters["q"])
    }

    func testDvorakResolvesByCharacter() {
        // Dvorak "c" is on the QWERTY I key, "o" on the QWERTY S key.
        XCTAssertEqual(dvorak.keyCode(for: "c", command: true), ActionKeyCode.ansiLetters["i"])
        XCTAssertEqual(dvorak.keyCode(for: "o", command: true), ActionKeyCode.ansiLetters["s"])
    }

    func testDvorakQWERTYCommandUsesTheCommandStateForShortcuts() {
        XCTAssertEqual(dvorakQwertyCommand.keyCode(for: "c", command: true), ActionKeyCode.ansiLetters["c"])
        XCTAssertEqual(dvorakQwertyCommand.keyCode(for: "v", command: true), ActionKeyCode.ansiLetters["v"])
        // Control shortcuts follow what the layout types.
        XCTAssertEqual(dvorakQwertyCommand.keyCode(for: "c", command: false), ActionKeyCode.ansiLetters["i"])
    }

    func testKeypadIsNeverChosen() {
        let keypadOnlyZero = ActionKeyLayout { code, _ in code == 0x52 ? "0" : nil }
        XCTAssertNil(keypadOnlyZero.keyCode(for: "0", command: false))
    }

    func testResolverFallsBackToASCIICapableLayoutThenANSI() {
        let cyrillic = layout(swapping: [:], commandLatin: false, plainLatin: false)
        let resolver = ActionKeyResolver(layouts: [cyrillic, azerty])
        XCTAssertEqual(resolver.keyCode(for: "a", modifiers: .command), ActionKeyCode.ansiLetters["q"])
        XCTAssertEqual(ActionKeyResolver.ansi.keyCode(for: "a", modifiers: .command), ActionKeyCode.ansiLetters["a"])
        let empty = ActionKeyResolver(layouts: [cyrillic])
        XCTAssertEqual(empty.keyCode(for: "w", modifiers: .command), ActionKeyCode.ansiLetters["w"])
    }

    func testNonLatinLayoutWithLatinCommandStateUsesIt() {
        // e.g. Russian: types Cyrillic, but its Command state gives QWERTY Latin letters.
        let russian = layout(swapping: [:], commandIsQWERTY: true, plainLatin: false)
        XCTAssertEqual(ActionKeyResolver(layouts: [russian]).keyCode(for: "c", modifiers: .command),
                       ActionKeyCode.ansiLetters["c"])
    }
}

// MARK: - Planner / sequences (ARCH-05, BUG-03)

final class ActionPlannerTests: XCTestCase {
    private let qwerty = ActionKeyResolver.ansi

    func testKeyTapIsDownPauseUpWithTheSameModifiers() {
        XCTAssertEqual(ActionPlanner.command(for: .cmdC, resolver: qwerty),
                       .events([.key(code: 0x08, down: true, modifiers: .command),
                                .pause(ActionSequence.pressHold),
                                .key(code: 0x08, down: false, modifiers: .command)]))
    }

    func testPresetShortcutsFollowTheLayout() {
        let resolver = ActionKeyResolver(layouts: [azerty])
        func code(_ action: RemoteAction) -> UInt16? {
            guard case .events(let events) = ActionPlanner.command(for: action, resolver: resolver),
                  case .key(let code, true, _)? = events.first else { return nil }
            return code
        }
        XCTAssertEqual(code(.cmdA), ActionKeyCode.ansiLetters["q"])      // not Cmd+Q (quit)
        XCTAssertEqual(code(.cmdZ), ActionKeyCode.ansiLetters["w"])      // not Cmd+W (close)
        XCTAssertEqual(code(.cmdW), ActionKeyCode.ansiLetters["z"])
        XCTAssertEqual(code(.cmdShiftZ), ActionKeyCode.ansiLetters["w"])
        XCTAssertEqual(code(.cmdC), ActionKeyCode.ansiLetters["c"])
        XCTAssertEqual(code(.ctrlC), ActionKeyCode.ansiLetters["c"])
    }

    func testCmdShiftZCarriesBothModifiers() {
        guard case .events(let events) = ActionPlanner.command(for: .cmdShiftZ, resolver: qwerty) else {
            return XCTFail("expected events")
        }
        XCTAssertEqual(events.first, .key(code: 0x06, down: true, modifiers: [.command, .shift]))
    }

    func testLearnedShortcutKeepsItsPhysicalKeyCodeOnAnyLayout() {
        let shortcut = ActionShortcut(keyCode: 0x0C, modifiers: .command)   // physical Q key
        let resolver = ActionKeyResolver(layouts: [azerty])
        XCTAssertEqual(ActionPlanner.command(for: .learnedShortcut, resolver: resolver, shortcut: shortcut),
                       .events(ActionSequence.keyTap(0x0C, modifiers: .command)))
        XCTAssertEqual(ActionPlanner.command(for: .learnedShortcut, resolver: resolver), .none)
    }

    func testLearnedFnAloneIsAFlagsChangedPair() {
        let fn = ActionShortcut(keyCode: ActionKeyCode.function, modifiers: .function)
        XCTAssertEqual(ActionPlanner.command(for: .learnedShortcut, resolver: qwerty, shortcut: fn),
                       .events(ActionSequence.functionTap()))
        let fnCmd = ActionShortcut(keyCode: ActionKeyCode.function, modifiers: [.function, .command])
        XCTAssertEqual(ActionPlanner.command(for: .learnedShortcut, resolver: qwerty, shortcut: fnCmd),
                       .events(ActionSequence.keyTap(ActionKeyCode.function, modifiers: [.function, .command])))
    }

    func testModifierTapReleasesWithoutFlags() {
        XCTAssertEqual(ActionPlanner.command(for: .rightCmd, resolver: qwerty),
                       .events([.key(code: ActionKeyCode.rightCommand, down: true, modifiers: .command),
                                .pause(ActionSequence.pressHold),
                                .key(code: ActionKeyCode.rightCommand, down: false, modifiers: [])]))
    }

    func testFunctionKeysUseTheirScatteredKeyCodes() {
        XCTAssertEqual(ActionPlanner.command(for: .f1, resolver: qwerty), .events(ActionSequence.keyTap(0x7A)))
        XCTAssertEqual(ActionPlanner.command(for: .cmdF12, resolver: qwerty),
                       .events(ActionSequence.keyTap(0x6F, modifiers: .command)))
    }

    func testClicksMovesAndAppAreHandedToTheApp() {
        XCTAssertEqual(ActionPlanner.command(for: .leftClick, resolver: qwerty), .click(.left))
        XCTAssertEqual(ActionPlanner.command(for: .rightClick, resolver: qwerty), .click(.right))
        XCTAssertEqual(ActionPlanner.command(for: .cursorLeft, resolver: qwerty), .moveCursor(dx: -1, dy: 0))
        XCTAssertEqual(ActionPlanner.command(for: .openApp, resolver: qwerty), .openApp)
        XCTAssertEqual(ActionPlanner.command(for: .none, resolver: qwerty), .none)
    }

    func testEveryDownHasItsUpInOrder() {
        for action in RemoteAction.allCases {
            let command = ActionPlanner.command(for: action, resolver: qwerty,
                                                shortcut: ActionShortcut(keyCode: 0x00, modifiers: .command),
                                                text: ("hi\nthere", .enter))
            let events: [ActionEvent]
            switch command {
            case .events(let e), .text(let e, _): events = e
            case .click(let button): events = ActionSequence.click(button, count: 1)
            default: continue
            }
            var held: [String] = []
            for event in events {
                switch event {
                case let .key(code, down, _):
                    if down { held.append("k\(code)") } else { XCTAssertEqual(held.popLast(), "k\(code)", "\(action)") }
                case let .text(utf16, down):
                    if down { held.append("t\(utf16)") } else { XCTAssertEqual(held.popLast(), "t\(utf16)", "\(action)") }
                case let .mouse(button, down, _):
                    if down { held.append("m\(button)") } else { XCTAssertEqual(held.popLast(), "m\(button)", "\(action)") }
                case let .flagsChanged(_, modifiers):
                    if !modifiers.isEmpty { held.append("fn") } else { XCTAssertEqual(held.popLast(), "fn", "\(action)") }
                case .pause:
                    break
                }
            }
            XCTAssertTrue(held.isEmpty, "\(action) leaves \(held) pressed")
        }
    }
}

// MARK: - Custom text (BUG-08)

final class ActionTextTests: XCTestCase {
    private func chunks(_ result: ActionTextChunker.Result) -> [String] {
        result.segments.map {
            switch $0 {
            case .chunk(let units): return String(utf16CodeUnits: units, count: units.count)
            case .newline: return "⏎"
            }
        }
    }

    func testEmptyTextHasNoSegments() {
        XCTAssertEqual(ActionTextChunker.split("").segments, [])
        XCTAssertEqual(ActionPlanner.command(for: .customText, resolver: .ansi, text: ("", .none)),
                       .text([], droppedCharacters: 0))
    }

    func testLongTextIsChunkedAtTwentyUnitsAndReassemblesExactly() {
        let text = String(repeating: "abcdefghij", count: 20) + "中文混合测试"
        let result = ActionTextChunker.split(text)
        XCTAssertTrue(result.segments.allSatisfy { if case .chunk(let u) = $0 { return u.count <= 20 } else { return false } })
        XCTAssertEqual(chunks(result).joined(), text)
        XCTAssertEqual(result.segments.count, 11)
    }

    func testSurrogatePairsAndZWJSequencesAreNeverSplit() {
        let family = "👨‍👩‍👧‍👦"                       // 11 UTF-16 units, one Character
        let text = String(repeating: "x", count: 15) + family + "😀😀"
        let pieces = chunks(ActionTextChunker.split(text))
        XCTAssertEqual(pieces, [String(repeating: "x", count: 15), family + "😀😀"])
        XCTAssertEqual(pieces.joined(), text)
    }

    func testCombiningSequencesStayWithTheirBase() {
        let e = "e\u{0301}\u{0323}"                      // e + two combining marks, one Character
        let text = String(repeating: "a", count: 19) + e + "b"
        XCTAssertEqual(chunks(ActionTextChunker.split(text)), [String(repeating: "a", count: 19), e + "b"])
    }

    func testOversizedClusterGoesOutAlone() {
        let zalgo = "a" + String(repeating: "\u{0300}", count: 30)   // one Character, 31 units
        XCTAssertEqual(chunks(ActionTextChunker.split("xy" + zalgo + "z")), ["xy", zalgo, "z"])
    }

    func testNewlinesBecomeReturnTaps() {
        XCTAssertEqual(chunks(ActionTextChunker.split("one\ntwo\r\nthree\r\n")), ["one", "⏎", "two", "⏎", "three", "⏎"])
    }

    func testTextIsCappedAtFourThousandCharacters() {
        let result = ActionTextChunker.split(String(repeating: "😀", count: 4005))
        XCTAssertEqual(result.droppedCharacters, 5)
        XCTAssertEqual(chunks(result).joined().count, 4000)
    }

    func testSuffixKeyComesAfterTheLastChunk() {
        guard case .text(let events, 0) = ActionPlanner.command(for: .customText, resolver: .ansi,
                                                                text: (String(repeating: "a", count: 45), .enter)) else {
            return XCTFail("expected text")
        }
        let textDowns = events.enumerated().filter { if case .text(_, true) = $0.element { return true }; return false }
        XCTAssertEqual(textDowns.count, 3)
        XCTAssertEqual(Array(events.suffix(3)), ActionSequence.keyTap(ActionKeyCode.returnKey))
        XCTAssertLessThan(textDowns.last!.offset, events.count - 3)
    }

    func testSpaceSuffixIsPartOfTheText() {
        XCTAssertEqual(ActionPlanner.command(for: .customText, resolver: .ansi, text: ("hi", .space)),
                       .text(ActionSequence.text([.chunk(Array("hi ".utf16))]), droppedCharacters: 0))
    }
}

// MARK: - Click count (BUG-07)

final class ActionClickCounterTests: XCTestCase {
    private let interval: TimeInterval = 0.5

    func testDoubleAndTripleClick() {
        var counter = ActionClickCounter()
        XCTAssertEqual(counter.press(.left, x: 100, y: 100, at: 10.0, interval: interval), 1)
        XCTAssertEqual(counter.press(.left, x: 101, y: 100, at: 10.3, interval: interval), 2)
        XCTAssertEqual(counter.press(.left, x: 101, y: 101, at: 10.6, interval: interval), 3)
    }

    func testTimeoutResets() {
        var counter = ActionClickCounter()
        _ = counter.press(.left, x: 100, y: 100, at: 10.0, interval: interval)
        XCTAssertEqual(counter.press(.left, x: 100, y: 100, at: 10.51, interval: interval), 1)
        // The interval is read per press (the user can change it in System Settings).
        XCTAssertEqual(counter.press(.left, x: 100, y: 100, at: 11.2, interval: 1.0), 2)
    }

    func testMovementResets() {
        var counter = ActionClickCounter()
        _ = counter.press(.left, x: 100, y: 100, at: 10.0, interval: interval)
        XCTAssertEqual(counter.press(.left, x: 107, y: 100, at: 10.1, interval: interval), 1)
        XCTAssertEqual(counter.press(.left, x: 110, y: 104, at: 10.2, interval: interval), 2)
    }

    func testDragResetAndButtonChangeReset() {
        var counter = ActionClickCounter()
        _ = counter.press(.left, x: 0, y: 0, at: 1.0, interval: interval)
        counter.reset()
        XCTAssertEqual(counter.press(.left, x: 0, y: 0, at: 1.1, interval: interval), 1)
        XCTAssertEqual(counter.press(.right, x: 0, y: 0, at: 1.2, interval: interval), 1)
        XCTAssertEqual(counter.press(.left, x: 0, y: 0, at: 1.3, interval: interval), 1)
    }

    func testClockGoingBackwardsStartsOver() {
        var counter = ActionClickCounter()
        _ = counter.press(.left, x: 0, y: 0, at: 5.0, interval: interval)
        XCTAssertEqual(counter.press(.left, x: 0, y: 0, at: 4.9, interval: interval), 1)
    }
}

// MARK: - Newline mode (FEAT-11)

final class ActionNewlineModeTests: XCTestCase {
    private func events(_ text: String, suffix: ActionTextSuffix, newline: TextNewlineMode) -> [ActionEvent] {
        guard case .text(let events, _) = ActionPlanner.command(for: .customText, resolver: .ansi,
                                                                text: (text, suffix), newline: newline) else {
            XCTFail("expected text"); return []
        }
        return events
    }

    func testReturnModeTypesPlainReturn() {
        XCTAssertEqual(events("a\nb", suffix: .none, newline: .return),
                       ActionSequence.text([.chunk(Array("a".utf16)), .newline, .chunk(Array("b".utf16))]))
        XCTAssertTrue(events("a\nb", suffix: .none, newline: .return).contains(.key(code: ActionKeyCode.returnKey, down: true, modifiers: [])))
    }

    func testShiftReturnModePressesAndReleasesShiftAroundReturn() {
        let e = events("a\nb", suffix: .none, newline: .shiftReturn)
        let expectedNewline: [ActionEvent] = [
            .key(code: ActionKeyCode.shift, down: true, modifiers: .shift),
            .key(code: ActionKeyCode.returnKey, down: true, modifiers: .shift),
            .pause(ActionSequence.pressHold),
            .key(code: ActionKeyCode.returnKey, down: false, modifiers: .shift),
            .key(code: ActionKeyCode.shift, down: false, modifiers: []),
        ]
        XCTAssertEqual(ActionSequence.shiftReturn(), expectedNewline)
        XCTAssertEqual(e, ActionSequence.text([.chunk(Array("a".utf16))]) + expectedNewline + ActionSequence.text([.chunk(Array("b".utf16))]))
    }

    func testEnterSuffixIsNotAffectedByTheNewlineMode() {
        let e = events("a\nb", suffix: .enter, newline: .shiftReturn)
        XCTAssertEqual(Array(e.suffix(3)), ActionSequence.keyTap(ActionKeyCode.returnKey))
    }

    // MARK: Learned lone modifiers (CX-07)

    /// Every learned left / right Command, Shift, Option, Control replays as a modifier press
    /// whose release clears the flags.
    func testLearnedLoneModifiersReleaseTheirFlags() {
        let modifiers: [(UInt16, ActionModifiers)] = [
            (ActionKeyCode.command, .command), (ActionKeyCode.rightCommand, .command),
            (ActionKeyCode.shift, .shift), (ActionKeyCode.rightShift, .shift),
            (ActionKeyCode.option, .option), (ActionKeyCode.rightOption, .option),
            (ActionKeyCode.control, .control), (ActionKeyCode.rightControl, .control),
        ]
        for (code, flag) in modifiers {
            let command = ActionPlanner.command(for: .learnedShortcut, resolver: ActionKeyResolver.ansi,
                                                shortcut: ActionShortcut(keyCode: code, modifiers: flag))
            XCTAssertEqual(command, .events([.key(code: code, down: true, modifiers: flag),
                                             .pause(ActionSequence.pressHold),
                                             .key(code: code, down: false, modifiers: [])]), "key 0x\(String(code, radix: 16))")
        }
    }

    /// Final flags after any learned shortcut are empty (a modifier recorded with others held too).
    func testLearnedModifierWithOtherModifiersEndsWithNoFlags() {
        let command = ActionPlanner.command(for: .learnedShortcut, resolver: ActionKeyResolver.ansi,
                                            shortcut: ActionShortcut(keyCode: ActionKeyCode.rightShift, modifiers: [.command, .shift]))
        guard case .events(let events) = command, case let .key(_, false, final)? = events.last else {
            return XCTFail("\(command)")
        }
        XCTAssertEqual(final, [])
        XCTAssertEqual(events.first, .key(code: ActionKeyCode.rightShift, down: true, modifiers: [.command, .shift]))
    }

    /// A learned ordinary key keeps its modifiers on both edges (the app reads them on keyDown).
    func testLearnedOrdinaryKeyIsUnchanged() {
        let command = ActionPlanner.command(for: .learnedShortcut, resolver: ActionKeyResolver.ansi,
                                            shortcut: ActionShortcut(keyCode: 0x28, modifiers: .command))
        XCTAssertEqual(command, .events(ActionSequence.keyTap(0x28, modifiers: .command)))
    }
}

