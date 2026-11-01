import XCTest
import WandCore

final class MappingResolverTests: XCTestCase {
    private let defaults = MappingResolver.defaultButtonMappings

    func testDefaultTable() {
        XCTAssertEqual(defaults, [
            "playPause": .enter, "menu": .esc, "select": .leftClick,
            "volumeUp": .up, "volumeDown": .down, "siri": .space,
            "tv": .ctrlC, "power": .none, "mute": .none,
            "dpadUp": .cursorUp, "dpadDown": .cursorDown,
            "dpadLeft": .cursorLeft, "dpadRight": .cursorRight,
        ])
    }

    func testNothingSavedUsesDefaults() {
        XCTAssertEqual(MappingResolver.resolveButtonMappings(saved: nil), defaults)
    }

    func testEmptySavedBackfillsDefaults() {
        XCTAssertEqual(MappingResolver.resolveButtonMappings(saved: [:]), defaults)
    }

    func testPartialSavedKeepsSavedAndBackfillsRest() {
        let resolved = MappingResolver.resolveButtonMappings(saved: ["siri": "f5", "tv": "none"])
        var expected = defaults
        expected["siri"] = .f5
        expected["tv"] = RemoteAction.none
        XCTAssertEqual(resolved, expected)
    }

    func testLegacyValuesMigrate() {
        let resolved = MappingResolver.resolveButtonMappings(saved: [
            "playPause": "Enter: Submit prompt",
            "siri": "Fn: WeChat / 3rd-party Voice Input",
            "menu": "None",
        ])
        XCTAssertEqual(resolved["playPause"], .enter)
        XCTAssertEqual(resolved["siri"], .fn)
        XCTAssertEqual(resolved["menu"], RemoteAction.none)
        XCTAssertEqual(resolved["volumeUp"], .up)   // backfilled
    }

    func testUnrecognizedValuesDropAndFallBackToDefault() {
        let resolved = MappingResolver.resolveButtonMappings(saved: [
            "siri": "Open Remote Panel",   // removed action
            "tv": "garbage",
            "menu": "",
        ])
        XCTAssertEqual(resolved, defaults)
    }

    func testUnrecognizedValueOnNonDefaultButtonIsDropped() {
        let resolved = MappingResolver.resolveButtonMappings(saved: ["back": "garbage"])
        XCTAssertNil(resolved["back"])
        XCTAssertEqual(resolved, defaults)
    }

    func testExtraButtonsAreKept() {
        // Buttons outside the default table (e.g. "back", "nextTrack") survive if parseable.
        let resolved = MappingResolver.resolveButtonMappings(saved: ["back": "esc", "nextTrack": "Right: Navigate Right"])
        XCTAssertEqual(resolved["back"], .esc)
        XCTAssertEqual(resolved["nextTrack"], .right)
        XCTAssertEqual(resolved.count, defaults.count + 2)
    }

    func testSelectIsForcedToLeftClick() {
        for raw in ["enter", "none", "Mouse Click", "rightClick", "garbage"] {
            let resolved = MappingResolver.resolveButtonMappings(saved: ["select": raw])
            XCTAssertEqual(resolved["select"], .leftClick, raw)
        }
    }

    func testResolveIsIdempotentOnItsOwnOutput() {
        let first = MappingResolver.resolveButtonMappings(saved: ["siri": "Space: Claude Voice Dictation", "x": "bad"])
        let second = MappingResolver.resolveButtonMappings(saved: first.mapValues(\.rawValue))
        XCTAssertEqual(first, second)
    }

    func testDoubleClickResolution() {
        XCTAssertEqual(MappingResolver.resolveDoubleClickMappings(saved: [:]), [:])
        let resolved = MappingResolver.resolveDoubleClickMappings(saved: [
            "siri": "cmdC",
            "menu": "Esc: Navigate Back",
            "tv": "garbage",
            "select": "enter",   // not forced for double-click
        ])
        XCTAssertEqual(resolved, ["siri": .cmdC, "menu": .esc, "select": .enter])
    }
}
