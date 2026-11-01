import XCTest
import WandCore

final class RemoteActionTests: XCTestCase {
    func testEveryCaseRoundTripsThroughRawValue() {
        for action in RemoteAction.allCases {
            XCTAssertEqual(RemoteAction(rawValue: action.rawValue), action)
            XCTAssertEqual(RemoteAction.parse(action.rawValue), action, "parse(\(action.rawValue))")
        }
    }

    func testRawValueIsCaseName() {
        // The case name is the persisted form — renaming a case silently breaks saved mappings.
        XCTAssertEqual(RemoteAction.enter.rawValue, "enter")
        XCTAssertEqual(RemoteAction.cmdShiftZ.rawValue, "cmdShiftZ")
        XCTAssertEqual(RemoteAction.cursorRight.rawValue, "cursorRight")
        XCTAssertEqual(RemoteAction.none.rawValue, "none")
        XCTAssertEqual(RemoteAction.allCases.count, 66)
    }

    func testParseLegacyStrings() {
        let legacy: [String: RemoteAction] = [
            "Enter: Submit prompt": .enter,
            "Tab: Autocomplete / Accept suggestion": .tab,
            "Up: Navigate Up": .up,
            "Down: Navigate Down": .down,
            "Left: Navigate Left": .left,
            "Right: Navigate Right": .right,
            "Esc: Navigate Back": .esc,
            "Control + C: Cancel Prompt": .ctrlC,
            "Mode Switching (Shift + Tab)": .shiftTab,
            "Space: Claude Voice Dictation": .space,
            "Fn: WeChat / 3rd-party Voice Input": .fn,
            "Left Control": .leftCtrl,
            "Right Control": .rightCtrl,
            "Left Command": .leftCmd,
            "Right Command: 3rd-party Voice Dictation": .rightCmd,
            "Left Shift": .leftShift,
            "Right Shift": .rightShift,
            "Right Option: 3rd-party Voice Dictation": .rightOpt,
            "Learned Keyboard Shortcut": .learnedShortcut,
            "Custom Text or Command": .customText,
            "Mouse Click": .leftClick,
            "None": .none,
        ]
        for (raw, expected) in legacy {
            XCTAssertEqual(RemoteAction.parse(raw), expected, "legacy \(raw)")
        }
    }

    func testParseUnknownReturnsNil() {
        XCTAssertNil(RemoteAction.parse(""))
        XCTAssertNil(RemoteAction.parse("Open Remote Panel"))      // removed action
        XCTAssertNil(RemoteAction.parse("/clear"))                 // removed slash command
        XCTAssertNil(RemoteAction.parse("Enter"))                  // case-sensitive
        XCTAssertNil(RemoteAction.parse("ENTER"))
        XCTAssertNil(RemoteAction.parse(" enter"))
    }

    func testCategoryGrouping() {
        let byCategory = Dictionary(grouping: RemoteAction.allCases, by: \.category)
        let fKeys: [RemoteAction] = [.f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12]
        XCTAssertEqual(byCategory[.fKey], fKeys)
        XCTAssertEqual(byCategory[.special], [.customText, .openApp, .none])
        XCTAssertEqual(byCategory[.functionKey]?.count, 27)
        XCTAssertEqual(byCategory[.combo]?.count, 24)
        XCTAssertEqual(RemoteAction.leftClick.category, .functionKey)
        XCTAssertEqual(RemoteAction.cursorUp.category, .functionKey)
        XCTAssertEqual(RemoteAction.pageDown.category, .functionKey)
        XCTAssertEqual(RemoteAction.learnedShortcut.category, .combo)
        XCTAssertEqual(RemoteAction.cmdF12.category, .combo)
        XCTAssertEqual(RemoteAction.shiftTab.category, .combo)
    }

    func testMappingTargetStorageKey() {
        XCTAssertEqual(MappingTarget.button("siri").storageKey, "siri")
        XCTAssertEqual(MappingTarget.doubleClick("siri").storageKey, "double:siri")
        XCTAssertEqual(MappingTarget.button("").storageKey, "")
        XCTAssertEqual(MappingTarget.doubleClick("").storageKey, "double:")
        XCTAssertNotEqual(MappingTarget.button("menu"), MappingTarget.doubleClick("menu"))
        // RemoteInputHandler passes "double:<button>" as the storage key on the double-click path.
        XCTAssertEqual(MappingTarget.doubleClick("playPause").storageKey, "double:" + "playPause")
    }
}
