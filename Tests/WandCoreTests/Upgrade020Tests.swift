import XCTest
import WandCore

private final class MemoryStore: MappingKeyValueStore {
    var values: [String: Any]
    init(_ values: [String: Any] = [:]) { self.values = values }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

/// R4: upgrading a Wand 0.2.0 install (e5bbbec) to 0.3.0. 0.2.0 wrote no schema version
/// (v0): every button in `buttonMappings` (defaults backfilled, `select` normalised to
/// leftClick), action rawValues, JSONEncoder output for the side tables (no `newlineMode`),
/// side tables keyed by storage key ("double:menu"), the tunables as plain values, and the
/// legacy-domain sentinel. The fixture is written the way that code writes it.
final class Upgrade020Tests: XCTestCase {
    typealias Store = MappingConfigStore

    /// What a 0.2.0 user with a few customisations has in com.wand.app.
    private func defaults020() -> [String: Any] {
        [
            "buttonMappings": [
                "playPause": "enter", "menu": "esc", "select": "leftClick", "volumeUp": "up", "volumeDown": "down",
                "siri": "learnedShortcut", "tv": "customText", "power": "openApp", "mute": "cmdF5",
                "dpadUp": "cursorUp", "dpadDown": "cursorDown", "dpadLeft": "pageUp", "dpadRight": "pageDown",
            ],
            "doubleClickMappings": ["menu": "learnedShortcut", "playPause": "shiftTab", "tv": "customText"],
            // JSONEncoder() of [String: LearnedShortcut] (keyCode, flagsRawValue, label).
            "learnedShortcuts": Data(#"{"siri":{"keyCode":54,"flagsRawValue":1048848,"label":"右 ⌘"},"double:menu":{"keyCode":40,"flagsRawValue":1048576,"label":"⌘K"}}"#.utf8),
            // JSONEncoder() of [String: TextActionSpec] (text, suffix) — no newlineMode in 0.2.0.
            "textActions": Data(#"{"tv":{"text":"\/compact","suffix":"enter"},"double:tv":{"text":"git status","suffix":"none"}}"#.utf8),
            "appActions": ["power": "com.apple.Terminal"],
            "dpadStep": 35.0,
            "tapToClickEnabled": false,
            "legacyDomainMigrated": true,
        ]
    }

    func testV0FromWand020MigratesToV2Losslessly() {
        let store = MemoryStore(defaults020())
        let result = Store.load(from: store)
        XCTAssertEqual(result.storedSchemaVersion, 0)
        XCTAssertEqual(result.problems, [], "nothing dropped or repaired")
        XCTAssertTrue(result.needsSave)

        let g = result.configuration.global
        XCTAssertEqual(g.buttonMappings["siri"], .learnedShortcut)
        XCTAssertEqual(g.buttonMappings["mute"], .cmdF5)
        XCTAssertEqual(g.buttonMappings["dpadLeft"], .pageUp)
        XCTAssertEqual(g.buttonMappings["select"], .leftClick)
        XCTAssertEqual(g.doubleClickMappings, ["menu": .learnedShortcut, "playPause": .shiftTab, "tv": .customText])
        XCTAssertEqual(g.learnedShortcuts["siri"], LearnedShortcut(keyCode: 54, flagsRawValue: 1_048_848, label: "右 ⌘"))
        XCTAssertEqual(g.learnedShortcuts["double:menu"], LearnedShortcut(keyCode: 40, flagsRawValue: 1_048_576, label: "⌘K"))
        XCTAssertEqual(g.textActions["tv"], TextActionSpec(text: "/compact", suffix: .enter, newlineMode: .return))
        XCTAssertEqual(g.textActions["double:tv"], TextActionSpec(text: "git status", suffix: .none))
        XCTAssertEqual(g.appActions, ["power": "com.apple.Terminal"])
        XCTAssertEqual(g.triggerModes, [:], "0.2.0 had taps only")
        XCTAssertEqual(result.configuration.apps, [])
        // Every data-backed item resolves with its data (nothing dangling).
        for target in [MappingTarget.button("siri"), .button("tv"), .button("power"), .doubleClick("menu"), .doubleClick("tv")] {
            XCTAssertTrue(result.configuration.resolve(target).item.isComplete, target.storageKey)
        }

        // The tunables 0.2.0 stored are read as they are.
        let tunables = WandTunables.load(tapToClick: store.values["tapToClickEnabled"] as? Bool, scrollSpeed: store.values["scrollSpeed"] as? String,
                                         dpadStep: store.values["dpadStep"] as? Double, volumeKeys: store.values["remoteVolumeKeys"] as? String)
        XCTAssertEqual(tunables, WandTunables(tapToClick: false, scrollSpeed: .medium, dpadStep: 35, volumeKeys: .mappings))

        // v0 → v2 in one save; a reload is identical and needs nothing more.
        Store.save(result.configuration, to: store)
        XCTAssertEqual(store.values[Store.schemaVersionKey] as? Int, 2)
        XCTAssertNotNil(store.values[Store.Key.profiles])
        let reloaded = Store.load(from: store)
        XCTAssertEqual(reloaded.configuration, result.configuration)
        XCTAssertEqual(reloaded.problems, [])
        XCTAssertFalse(reloaded.needsSave)
        XCTAssertEqual(store.values["dpadStep"] as? Double, 35, "tunables untouched")
        XCTAssertEqual(store.values["tapToClickEnabled"] as? Bool, false)
        XCTAssertEqual(store.values["legacyDomainMigrated"] as? Bool, true)
    }

    /// Going back to 0.2.0 after the upgrade: its reader still finds every global mapping.
    func testWand020CanStillReadTheUpgradedStore() throws {
        let store = MemoryStore(defaults020())
        Store.save(Store.load(from: store).configuration, to: store)

        let actions020: Set<String> = [
            "enter", "tab", "space", "backspace", "delete", "esc", "up", "down", "left", "right",
            "leftCtrl", "rightCtrl", "leftCmd", "rightCmd", "leftOpt", "rightOpt", "leftShift", "rightShift", "fn",
            "leftClick", "rightClick", "cursorUp", "cursorDown", "cursorLeft", "cursorRight", "pageUp", "pageDown",
            "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
            "cmdC", "cmdV", "cmdX", "cmdZ", "cmdShiftZ", "cmdA", "cmdS", "cmdW", "cmdF", "ctrlC", "shiftTab",
            "cmdF1", "cmdF2", "cmdF3", "cmdF4", "cmdF5", "cmdF6", "cmdF7", "cmdF8", "cmdF9", "cmdF10", "cmdF11", "cmdF12",
            "learnedShortcut", "customText", "openApp", "none",
        ]
        let buttons = try XCTUnwrap(store.values["buttonMappings"] as? [String: String])
        XCTAssertEqual(buttons, defaults020()["buttonMappings"] as? [String: String], "same dictionary, same strings")
        XCTAssertTrue(Set(buttons.values).isSubset(of: actions020))
        XCTAssertEqual(store.values["doubleClickMappings"] as? [String: String], defaults020()["doubleClickMappings"] as? [String: String])

        // 0.2.0's own Codable shapes: extra fields (newlineMode) are ignored by JSONDecoder.
        struct Shortcut020: Decodable, Equatable { let keyCode: UInt16; let flagsRawValue: UInt64; let label: String }
        struct Text020: Decodable, Equatable { let text: String; let suffix: String }
        let shortcuts = try JSONDecoder().decode([String: Shortcut020].self, from: try XCTUnwrap(store.values["learnedShortcuts"] as? Data))
        XCTAssertEqual(shortcuts["siri"], Shortcut020(keyCode: 54, flagsRawValue: 1_048_848, label: "右 ⌘"))
        let texts = try JSONDecoder().decode([String: Text020].self, from: try XCTUnwrap(store.values["textActions"] as? Data))
        XCTAssertEqual(texts["tv"], Text020(text: "/compact", suffix: "enter"))
        XCTAssertEqual(store.values["appActions"] as? [String: String], ["power": "com.apple.Terminal"])
    }
}
