import XCTest
import WandCore

/// In-memory stand-in for UserDefaults.
private final class MemoryStore: MappingKeyValueStore {
    var values: [String: Any]
    init(_ values: [String: Any] = [:]) { self.values = values }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

private func json(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

/// NEW-12: versioned mapping configuration with per-entry corruption isolation.
final class MappingConfigTests: XCTestCase {
    typealias Store = MappingConfigStore

    // MARK: Upgrade from the unversioned format

    func testPreVersioningConfigLoadsUnchangedAndIsStampedCurrent() {
        let store = MemoryStore([
            "buttonMappings": ["menu": "esc", "siri": "learnedShortcut", "tv": "customText", "power": "openApp"],
            "doubleClickMappings": ["menu": "cmdC"],
            "learnedShortcuts": json(["siri": ["keyCode": 12, "flagsRawValue": 1_048_576, "label": "⌘Q"]]),
            "textActions": json(["tv": ["text": "hello", "suffix": "enter"]]),
            "appActions": ["power": "com.apple.Safari"],
        ])
        let result = Store.load(from: store)
        let layer = result.configuration.global
        XCTAssertEqual(result.storedSchemaVersion, 0)
        XCTAssertEqual(result.problems, [])
        XCTAssertTrue(result.needsSave, "version bump")
        XCTAssertEqual(layer.buttonMappings["menu"], .esc)
        XCTAssertEqual(layer.buttonMappings["siri"], .learnedShortcut)
        XCTAssertEqual(layer.buttonMappings["tv"], .customText)
        XCTAssertEqual(layer.buttonMappings["power"], .openApp)
        XCTAssertEqual(layer.buttonMappings["select"], .leftClick)
        XCTAssertEqual(layer.buttonMappings["dpadUp"], .cursorUp, "defaults backfilled")
        XCTAssertEqual(layer.doubleClickMappings, ["menu": .cmdC])
        XCTAssertEqual(layer.learnedShortcuts["siri"], LearnedShortcut(keyCode: 12, flagsRawValue: 1_048_576, label: "⌘Q"))
        XCTAssertEqual(layer.textActions["tv"], TextActionSpec(text: "hello", suffix: .enter))
        XCTAssertEqual(layer.appActions, ["power": "com.apple.Safari"])

        Store.save(result.configuration, to: store)
        XCTAssertEqual(store.values[Store.schemaVersionKey] as? Int, Store.currentSchemaVersion)
        let reloaded = Store.load(from: store)
        XCTAssertEqual(reloaded.configuration, result.configuration)
        XCTAssertEqual(reloaded.storedSchemaVersion, Store.currentSchemaVersion)
        XCTAssertFalse(reloaded.needsSave)
    }

    func testFreshInstallGetsDefaults() {
        let result = Store.load(from: MemoryStore())
        XCTAssertEqual(result.configuration.global, MappingLayer())
        XCTAssertTrue(result.needsSave)
    }

    func testSavedFormatIsThePreVersioningFormat() {
        // An older Wand reads the same keys: action rawValues and JSON side tables.
        let store = MemoryStore()
        var layer = MappingLayer()
        layer.learnedShortcuts = ["siri": LearnedShortcut(keyCode: 1, flagsRawValue: 2, label: "x")]
        Store.save(MappingConfiguration(global: layer), to: store)
        XCTAssertEqual((store.values["buttonMappings"] as? [String: String])?["menu"], "esc")
        let object = try! JSONSerialization.jsonObject(with: store.values["learnedShortcuts"] as! Data) as! [String: [String: Any]]
        XCTAssertEqual(object["siri"]?["keyCode"] as? Int, 1)
        XCTAssertEqual(object["siri"]?["label"] as? String, "x")
    }

    func testPreReorgRawValuesAreMigrated() {
        // Old rawValues (see RemoteAction.parse) converge to the new ones and are rewritten.
        let store = MemoryStore(["buttonMappings": ["menu": "Esc: Navigate Back", "tv": "Control + C: Cancel Prompt"],
                                 Store.schemaVersionKey: 1])
        let result = Store.load(from: store)
        XCTAssertEqual(result.configuration.global.buttonMappings["menu"], .esc)
        XCTAssertEqual(result.configuration.global.buttonMappings["tv"], .ctrlC)
        XCTAssertEqual(result.problems, [])
        XCTAssertTrue(result.needsSave)
    }

    // MARK: Corruption isolation

    func testOneBadEntryDropsOnlyThatEntry() {
        let store = MemoryStore([
            Store.schemaVersionKey: 1,
            "buttonMappings": ["menu": "esc", "tv": 42, "siri": "noSuchAction"] as [String: Any],
            "doubleClickMappings": ["menu": "cmdC", "tv": ["nested"]] as [String: Any],
            "learnedShortcuts": json(["menu": ["keyCode": 1, "flagsRawValue": 0, "label": "A"],
                                      "tv": ["keyCode": "oops"],
                                      "siri": ["keyCode": 70000, "flagsRawValue": 0, "label": "too big"]]),
            "textActions": json(["menu": ["text": "ok", "suffix": "none"], "tv": ["text": "x", "suffix": "tab"]]),
            "appActions": ["menu": "com.apple.Notes", "tv": 7, "siri": ""] as [String: Any],
        ])
        let result = Store.load(from: store)
        let layer = result.configuration.global
        XCTAssertEqual(layer.buttonMappings["menu"], .esc)
        XCTAssertEqual(layer.buttonMappings["tv"], .ctrlC, "bad entry → default")
        XCTAssertEqual(layer.buttonMappings["siri"], .space, "unknown action → default")
        XCTAssertEqual(layer.doubleClickMappings, ["menu": .cmdC])
        XCTAssertEqual(Array(layer.learnedShortcuts.keys), ["menu"])
        XCTAssertEqual(Array(layer.textActions.keys), ["menu"])
        XCTAssertEqual(layer.appActions, ["menu": "com.apple.Notes"])
        XCTAssertEqual(Set(result.problems), [
            "buttonMappings[tv]: not a string, dropped",
            "buttonMappings[siri]: unknown action \"noSuchAction\", dropped",
            "doubleClickMappings[tv]: not a string, dropped",
            "learnedShortcuts[tv]: undecodable, dropped",
            "learnedShortcuts[siri]: undecodable, dropped",
            "textActions[tv]: undecodable, dropped",
            "appActions[tv]: not a string, dropped",
            "appActions[siri]: empty bundle id dropped",
        ])
        XCTAssertTrue(result.needsSave)
    }

    func testBrokenJSONLosesOnlyItsOwnTable() {
        let store = MemoryStore([
            Store.schemaVersionKey: 1,
            "buttonMappings": ["menu": "cmdV"],
            "learnedShortcuts": Data("{not json".utf8),
            "textActions": json(["menu": ["text": "kept", "suffix": "space"]]),
            "appActions": "not a dictionary",
        ])
        let result = Store.load(from: store)
        XCTAssertEqual(result.configuration.global.buttonMappings["menu"], .cmdV)
        XCTAssertEqual(result.configuration.global.learnedShortcuts, [:])
        XCTAssertEqual(result.configuration.global.textActions["menu"]?.text, "kept")
        XCTAssertEqual(result.configuration.global.appActions, [:])
        XCTAssertTrue(result.problems.contains("learnedShortcuts: not a JSON object, table reset"))
        XCTAssertTrue(result.problems.contains("appActions: not a dictionary (String), table reset"))
    }

    func testButtonTableOfTheWrongTypeFallsBackToDefaults() {
        let result = Store.load(from: MemoryStore(["buttonMappings": ["esc", "enter"]]))
        XCTAssertEqual(result.configuration.global.buttonMappings, MappingResolver.defaultButtonMappings)
        XCTAssertEqual(result.problems.first?.hasPrefix("buttonMappings: not a dictionary"), true)
    }

    // MARK: Dangling data-backed actions

    func testActionWithoutItsDataIsResetToNone() {
        let store = MemoryStore([
            Store.schemaVersionKey: 1,
            "buttonMappings": ["siri": "learnedShortcut", "tv": "customText", "power": "openApp", "menu": "openApp"],
            "doubleClickMappings": ["menu": "customText", "tv": "customText"],
            "textActions": json(["double:tv": ["text": "x", "suffix": "none"]]),
            "appActions": ["menu": "com.apple.Notes"],
        ])
        let result = Store.load(from: store)
        let layer = result.configuration.global
        XCTAssertEqual(layer.buttonMappings["siri"], RemoteAction.none)
        XCTAssertEqual(layer.buttonMappings["tv"], RemoteAction.none)
        XCTAssertEqual(layer.buttonMappings["power"], RemoteAction.none)
        XCTAssertEqual(layer.buttonMappings["menu"], .openApp, "has its data")
        XCTAssertEqual(layer.doubleClickMappings["menu"], RemoteAction.none)
        XCTAssertEqual(layer.doubleClickMappings["tv"], .customText, "double-click data is under double:tv")
        XCTAssertTrue(result.problems.contains("buttonMappings[siri]: learnedShortcut has no data → none"))
        XCTAssertTrue(result.problems.contains("doubleClickMappings[menu]: customText has no data → none"))
    }

    // MARK: Schema versions

    func testNewerSchemaIsReadAndItsVersionKept() {
        let store = MemoryStore([Store.schemaVersionKey: 7, "buttonMappings": ["menu": "tab"]])
        let result = Store.load(from: store)
        XCTAssertEqual(result.storedSchemaVersion, 7)
        XCTAssertEqual(result.configuration.global.buttonMappings["menu"], .tab)
        XCTAssertTrue(result.problems.first?.contains("newer") == true)
        Store.saveButtonMappings(result.configuration.global.buttonMappings, to: store)
        XCTAssertEqual(store.values[Store.schemaVersionKey] as? Int, 7, "never lowered")
    }

    func testEachTableSaveStampsTheVersion() {
        let store = MemoryStore()
        Store.saveAppActions(["menu": "com.apple.Notes"], to: store)
        XCTAssertEqual(store.values[Store.schemaVersionKey] as? Int, Store.currentSchemaVersion)
    }

    // MARK: Old bundle id (com.mavrick.app)

    func testLegacyDomainCarryOverCopiesOnlyMissingKeysOnce() {
        let current = MemoryStore(["buttonMappings": ["menu": "tab"]])
        let legacy = MemoryStore(["buttonMappings": ["menu": "esc"], "appActions": ["tv": "com.apple.Notes"], "dpadStep": 30.0])
        XCTAssertEqual(Set(Store.migrateLegacyDomain(into: current, from: legacy)), ["appActions", "dpadStep"])
        XCTAssertEqual((current.values["buttonMappings"] as? [String: String])?["menu"], "tab", "newer value kept")
        XCTAssertEqual(current.values["legacyDomainMigrated"] as? Bool, true)
        legacy.values["textActions"] = json([:])
        XCTAssertEqual(Store.migrateLegacyDomain(into: current, from: legacy), [], "sentinel: runs once")
    }

    func testLegacyDomainAbsentStillLeavesNothingToDo() {
        let current = MemoryStore()
        XCTAssertEqual(Store.migrateLegacyDomain(into: current, from: nil), [])
    }
}

/// BUG-10: status model, issue attribution and retry decisions.
final class PermissionStatusTests: XCTestCase {
    private func status(ax: Bool = true, im: PermissionAccess = .granted, tap: Bool = true, hid: Bool? = true) -> PermissionStatus {
        PermissionStatus(accessibility: ax, inputMonitoring: im, eventTapRunning: tap, hidOpen: hid)
    }

    func testHealthy() {
        XCTAssertTrue(status().isHealthy)
        XCTAssertEqual(status().summary, "AX=granted IM=granted tap=running hid=open")
    }

    func testTapFailureIsNotBlamedOnInputMonitoringByDefault() {
        XCTAssertEqual(status(tap: false).issues, [.eventTapNotRunning(cause: .unknown)])
        XCTAssertEqual(status(ax: false, tap: false).issues, [.accessibilityMissing, .eventTapNotRunning(cause: .accessibility)])
        XCTAssertEqual(status(im: .denied, tap: false, hid: false).issues,
                       [.inputMonitoringMissing(.denied), .eventTapNotRunning(cause: .inputMonitoring), .hidNotOpen(cause: .inputMonitoring)])
        XCTAssertEqual(status(hid: false).issues, [.hidNotOpen(cause: .unknown)])
    }

    func testPendingHIDIsNotAnIssue() {
        XCTAssertTrue(status(hid: nil).isHealthy)
    }

    func testChangesAreReportedOnceAndRetriesRepeatWhileDown() {
        var logic = PermissionMonitorLogic()
        let down = status(im: .unknown, tap: false, hid: false)
        XCTAssertEqual(logic.sample(down), [.statusChanged(down), .retryEventTap, .retryHID])
        XCTAssertEqual(logic.sample(down), [.retryEventTap, .retryHID], "no duplicate change, retry again")
        let up = status()
        XCTAssertEqual(logic.sample(up), [.statusChanged(up)])
        XCTAssertEqual(logic.sample(up), [])
    }

    func testRevocationIsAChange() {
        var logic = PermissionMonitorLogic()
        _ = logic.sample(status())
        let revoked = status(ax: false)
        XCTAssertEqual(logic.sample(revoked), [.statusChanged(revoked)])
    }

    func testHIDIsNotRetriedWhileInputMonitoringIsDenied() {
        var logic = PermissionMonitorLogic()
        XCTAssertEqual(logic.sample(status(im: .denied, hid: false)).filter { $0 == .retryHID }, [])
        XCTAssertEqual(logic.sample(status(im: .granted, hid: false)).filter { $0 == .retryHID }, [.retryHID])
    }
}

/// FEAT-11: newline mode of custom text (decision D4).
final class TextNewlineModeTests: XCTestCase {
    typealias Store = MappingConfigStore

    func testEntriesWrittenBeforeFEAT11DecodeAsReturn() {
        let store = MemoryStore([Store.schemaVersionKey: 1,
                                 "textActions": json(["menu": ["text": "a\nb", "suffix": "none"]])])
        let result = Store.load(from: store)
        XCTAssertEqual(result.configuration.global.textActions["menu"], TextActionSpec(text: "a\nb", suffix: .none, newlineMode: .return))
        XCTAssertEqual(result.problems, [])
    }

    func testUnknownModeFallsBackToReturnAndKeepsTheText() {
        let store = MemoryStore([Store.schemaVersionKey: 1, "textActions": json([
            "menu": ["text": "keep me", "suffix": "enter", "newlineMode": "ctrlReturn"],
            "tv": ["text": "also kept", "suffix": "none", "newlineMode": 3],
            "siri": ["text": "fine", "suffix": "none", "newlineMode": "shiftReturn"],
        ])])
        let result = Store.load(from: store)
        let texts = result.configuration.global.textActions
        XCTAssertEqual(texts["menu"], TextActionSpec(text: "keep me", suffix: .enter, newlineMode: .return))
        XCTAssertEqual(texts["tv"]?.text, "also kept")
        XCTAssertEqual(texts["tv"]?.newlineMode, .return)
        XCTAssertEqual(texts["siri"]?.newlineMode, .shiftReturn)
        XCTAssertEqual(Set(result.problems), [
            "textActions[menu]: unknown newlineMode \"ctrlReturn\" → return",
            "textActions[tv]: unknown newlineMode \"3\" → return",
        ])
    }

    func testSaveAndReloadRoundTrips() {
        let store = MemoryStore()
        var layer = MappingLayer()
        layer.buttonMappings["menu"] = .customText
        layer.textActions = ["menu": TextActionSpec(text: "line 1\nline 2", suffix: .space, newlineMode: .shiftReturn)]
        Store.save(MappingConfiguration(global: layer), to: store)
        let object = try! JSONSerialization.jsonObject(with: store.values["textActions"] as! Data) as! [String: [String: Any]]
        XCTAssertEqual(object["menu"]?["newlineMode"] as? String, "shiftReturn")
        let reloaded = Store.load(from: store)
        XCTAssertEqual(reloaded.configuration.global.textActions, layer.textActions)
        XCTAssertEqual(reloaded.problems, [])
    }

    func testOlderReaderShapeStillDecodes() {
        // What a pre-FEAT-11 Wand would decode: the extra key is ignored by synthesized Codable.
        struct OldSpec: Decodable { let text: String; let suffix: String }
        let data = try! JSONEncoder().encode(TextActionSpec(text: "x", suffix: .none, newlineMode: .shiftReturn))
        XCTAssertEqual(try JSONDecoder().decode(OldSpec.self, from: data).text, "x")
    }
}

/// ARCH-03: the defaults are defined once; first launch and "Reset to Defaults" agree.
final class FactoryDefaultsTests: XCTestCase {
    func testFirstLaunchEqualsFactory() {
        let result = MappingConfigStore.load(from: UserDefaults(suiteName: "wand.test.factory.\(UUID().uuidString)")!)
        XCTAssertEqual(result.configuration.global, MappingLayer.factory)
        XCTAssertEqual(WandTunables.load(tapToClick: nil, scrollSpeed: nil, dpadStep: nil), WandTunables.factory)
    }

    func testFactoryValues() {
        XCTAssertEqual(MappingLayer.factory.buttonMappings, MappingResolver.defaultButtonMappings)
        XCTAssertTrue(MappingLayer.factory.doubleClickMappings.isEmpty)
        XCTAssertEqual(MappingLayer.factoryAction(for: .button("siri")), .space)
        XCTAssertEqual(MappingLayer.factoryAction(for: .doubleClick("siri")), RemoteAction.none)
        XCTAssertEqual(WandTunables.factory, WandTunables(tapToClick: true, scrollSpeed: .medium, dpadStep: 20))
    }

    func testTunablesLoadClampsAndRejectsBadValues() {
        let t = WandTunables.load(tapToClick: false, scrollSpeed: "Warp", dpadStep: 500)
        XCTAssertFalse(t.tapToClick)
        XCTAssertEqual(t.scrollSpeed, .medium)
        XCTAssertEqual(t.dpadStep, 80)
        XCTAssertEqual(WandTunables.load(tapToClick: nil, scrollSpeed: "Fast", dpadStep: 1).dpadStep, 5)
        // FEAT-10: the volume-key mode, default "mappings" (unknown values too).
        XCTAssertEqual(WandTunables.factory.volumeKeys, .mappings)
        XCTAssertEqual(WandTunables.load(tapToClick: nil, scrollSpeed: nil, dpadStep: nil, volumeKeys: "system").volumeKeys, .system)
        XCTAssertEqual(WandTunables.load(tapToClick: nil, scrollSpeed: nil, dpadStep: nil, volumeKeys: "loud").volumeKeys, .mappings)
    }
}
