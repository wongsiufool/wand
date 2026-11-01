import XCTest
import WandCore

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

/// FEAT-02: per-app profiles (D6 per-item overrides, D7 app > device > global), schema v2.
final class MappingProfilesTests: XCTestCase {
    typealias Store = MappingConfigStore
    private let terminal = "com.apple.Terminal", keynote = "com.apple.iWork.Keynote"

    private func config() -> MappingConfiguration {
        var c = MappingConfiguration()
        c.global.doubleClickMappings["playPause"] = .shiftTab
        c.addApp(terminal, name: "Terminal")
        c.addApp(keynote, name: "Keynote")
        c.setOverride(MappingItem(action: .right), for: .button("playPause"), app: keynote)
        c.setOverride(MappingItem(action: .customText, text: TextActionSpec(text: "ls", suffix: .enter)),
                      for: .button("playPause"), app: terminal)
        c.setOverride(MappingItem(action: .rightCmd, mode: .hold), for: .button("siri"), app: terminal)
        return c
    }

    // MARK: Resolution (D7)

    func testAppOverridesItemByItemAndInheritsTheRest() {
        let c = config()
        XCTAssertEqual(c.resolve(.button("playPause"), app: keynote).item.action, .right)
        XCTAssertEqual(c.resolve(.button("playPause"), app: keynote).source, .app(bundleID: keynote))
        XCTAssertEqual(c.resolve(.doubleClick("playPause"), app: keynote).item.action, .shiftTab, "double click is inherited")
        XCTAssertEqual(c.resolve(.doubleClick("playPause"), app: keynote).source, .global)
        XCTAssertEqual(c.resolve(.button("menu"), app: keynote).item.action, .esc)
        XCTAssertEqual(c.resolve(.button("playPause")).item.action, .enter, "no app: global")
        XCTAssertEqual(c.resolve(.button("playPause"), app: "com.unknown").item.action, .enter)
    }

    func testOverrideCarriesItsModeAndData() {
        let c = config()
        let text = c.resolve(.button("playPause"), app: terminal).item
        XCTAssertEqual(text.text, TextActionSpec(text: "ls", suffix: .enter), "side tables are per profile (D6)")
        XCTAssertNil(c.global.textActions["playPause"], "the global table is untouched")
        XCTAssertEqual(c.resolve(.button("siri"), app: terminal).item.effectiveMode, .hold)
        XCTAssertEqual(c.resolve(.button("siri"), app: keynote).item.effectiveMode, .tap, "trigger modes are per profile too")
    }

    func testAppBeatsDeviceBeatsGlobal() {
        var c = config()
        c.devices["serial-1"] = ["button:playPause".replacingOccurrences(of: "button:", with: ""): MappingItem(action: .space),
                                 "menu": MappingItem(action: .tab)]
        XCTAssertEqual(c.resolve(.button("playPause"), app: keynote, device: "serial-1").item.action, .right)
        XCTAssertEqual(c.resolve(.button("menu"), app: keynote, device: "serial-1").item.action, .tab)
        XCTAssertEqual(c.resolve(.button("menu"), app: keynote, device: "serial-1").source, .device("serial-1"))
        XCTAssertEqual(c.resolve(.button("tv"), app: keynote, device: "serial-1").source, .global)
    }

    func testEditingOverrides() {
        var c = config()
        c.setOverride(MappingItem(action: .learnedShortcut), for: .button("tv"), app: keynote)
        XCTAssertNil(c.app(keynote)?.overrides["tv"], "an incomplete item is not stored")
        c.setOverride(MappingItem(action: .cmdC, text: TextActionSpec(text: "x", suffix: .none)), for: .button("tv"), app: keynote)
        XCTAssertNil(c.app(keynote)?.overrides["tv"]?.text, "leftover data is trimmed")
        c.setOverride(nil, for: .button("playPause"), app: keynote)
        XCTAssertEqual(c.resolve(.button("playPause"), app: keynote).item.action, .enter, "reverted to global")
        c.revertAll(app: terminal)
        XCTAssertEqual(c.app(terminal)?.overrides, [:])
        c.addApp("com.copy", name: "Copy", copyingFrom: keynote)
        XCTAssertEqual(c.app("com.copy")?.overrides, c.app(keynote)?.overrides)
        c.addApp(keynote, name: "again")
        XCTAssertEqual(c.apps.filter { $0.bundleID == keynote }.count, 1, "no duplicate profiles")
        c.removeApp(keynote)
        XCTAssertNil(c.app(keynote))
    }

    // MARK: Which profile is active

    func testActiveProfileFallsBackToGlobal() {
        let apps = config().apps
        XCTAssertEqual(ActiveProfile.bundleID(frontmost: keynote, own: "com.wand.app", profiles: apps), keynote)
        XCTAssertNil(ActiveProfile.bundleID(frontmost: "com.wand.app", own: "com.wand.app", profiles: apps), "Wand's panel in front")
        XCTAssertNil(ActiveProfile.bundleID(frontmost: nil, own: "com.wand.app", profiles: apps), "no bundle id / nothing in front")
        XCTAssertNil(ActiveProfile.bundleID(frontmost: "", own: "com.wand.app", profiles: apps))
        XCTAssertNil(ActiveProfile.bundleID(frontmost: "com.apple.Safari", own: "com.wand.app", profiles: apps), "no profile")
    }

    // MARK: Schema v2

    func testV1StoreUpgradesLosslessly() {
        let v1: [String: Any] = [
            "mappingSchemaVersion": 1,
            "buttonMappings": ["menu": "esc", "siri": "learnedShortcut", "tv": "customText"],
            "doubleClickMappings": ["menu": "cmdC"],
            "learnedShortcuts": json(["siri": ["keyCode": 54, "flagsRawValue": 1_048_576, "label": "右 ⌘"]]),
            "textActions": json(["tv": ["text": "/compact", "suffix": "enter", "newlineMode": "shiftReturn"]]),
            "appActions": [String: String](),
            "triggerModes": ["siri": "hold"],
        ]
        let store = MemoryStore(v1)
        let result = Store.load(from: store)
        XCTAssertEqual(result.storedSchemaVersion, 1)
        XCTAssertEqual(result.problems, [])
        XCTAssertTrue(result.needsSave)
        XCTAssertEqual(result.configuration.apps, [])
        let before = result.configuration.global
        Store.save(result.configuration, to: store)
        XCTAssertEqual(store.values["mappingSchemaVersion"] as? Int, 2)
        // Every v1 key keeps its value, so a v1 build still reads the same global layer.
        XCTAssertEqual((store.values["buttonMappings"] as? [String: String])?["siri"], "learnedShortcut")
        XCTAssertEqual(store.values["doubleClickMappings"] as? [String: String], ["menu": "cmdC"])
        XCTAssertEqual(store.values["triggerModes"] as? [String: String], ["siri": "hold"])
        let reloaded = Store.load(from: store)
        XCTAssertEqual(reloaded.configuration.global, before)
        XCTAssertFalse(reloaded.needsSave)
    }

    func testProfilesRoundTripWithOverridesOnly() {
        let store = MemoryStore()
        let c = config()
        Store.save(c, to: store)
        let reloaded = Store.load(from: store).configuration
        XCTAssertEqual(reloaded, c)
        XCTAssertEqual(reloaded.apps.map(\.bundleID), [terminal, keynote], "sidebar order kept")
        // D6: the JSON holds overrides only — nothing inherited is copied in.
        let object = try! JSONSerialization.jsonObject(with: store.values[Store.Key.profiles] as! Data) as! [String: Any]
        let apps = object["apps"] as! [[String: Any]]
        XCTAssertEqual((apps[1]["overrides"] as! [String: Any]).keys.sorted(), ["playPause"])
        let item = (apps[0]["overrides"] as! [String: [String: Any]])["siri"]!
        XCTAssertEqual(item["action"] as? String, "rightCmd")
        XCTAssertEqual(item["mode"] as? String, "hold")
        XCTAssertNil((apps[1]["overrides"] as! [String: [String: Any]])["playPause"]!["mode"], "tap is not written")
    }

    func testBadProfileEntriesAreDroppedOneByOne() {
        let store = MemoryStore([
            "mappingSchemaVersion": 2,
            Store.Key.profiles: json([
                "apps": [
                    ["bundleID": terminal, "name": "Terminal", "overrides": [
                        "menu": ["action": "tab"],
                        "tv": ["action": "noSuchAction"],
                        "siri": ["action": "learnedShortcut"],
                        "power": "garbage",
                    ]],
                    ["name": "no id"],
                    ["bundleID": terminal, "name": "dup"],
                ],
                "devices": ["serial-1": ["menu": ["action": "esc", "mode": "hold"]]],
            ]),
        ])
        let result = Store.load(from: store)
        let app = result.configuration.app(terminal)
        XCTAssertEqual(app?.overrides, ["menu": MappingItem(action: .tab)])
        XCTAssertEqual(result.configuration.apps.count, 1)
        XCTAssertEqual(result.configuration.devices["serial-1"]?["menu"], MappingItem(action: .esc, mode: .hold))
        XCTAssertEqual(result.problems.count, 5, result.problems.joined(separator: "\n"))
        XCTAssertTrue(result.needsSave)
    }

    func testProfilesThatAreNotJSONResetAlone() {
        let store = MemoryStore(["buttonMappings": ["menu": "tab"], Store.Key.profiles: "nope"])
        let result = Store.load(from: store)
        XCTAssertEqual(result.configuration.apps, [])
        XCTAssertEqual(result.configuration.global.buttonMappings["menu"], .tab, "the global layer survives")
        XCTAssertEqual(result.problems.count, 1)
    }

    func testGlobalItemReadsEveryTable() {
        var layer = MappingLayer()
        layer.buttonMappings["tv"] = .openApp
        layer.appActions["tv"] = "com.apple.Notes"
        layer.triggerModes["tv"] = .hold
        let item = layer.item(for: .button("tv"))
        XCTAssertEqual(item, MappingItem(action: .openApp, mode: .hold, appBundleID: "com.apple.Notes"))
        XCTAssertEqual(item.effectiveMode, .tap, "apps cannot be held")
    }

    func testSetItemWritesTheGlobalTables() {
        var layer = MappingLayer()
        layer.setItem(MappingItem(action: .customText, text: TextActionSpec(text: "hi", suffix: .none)), for: .button("tv"))
        layer.setItem(MappingItem(action: .rightCmd, mode: .hold), for: .doubleClick("tv"))
        XCTAssertEqual(layer.item(for: .button("tv")).text?.text, "hi")
        XCTAssertEqual(layer.triggerModes["double:tv"], .hold)
        layer.setItem(MappingItem(action: .enter), for: .button("tv"))
        XCTAssertEqual(layer.buttonMappings["tv"], .enter)
        XCTAssertEqual(layer.textActions["tv"]?.text, "hi", "kept for re-picking")
        layer.setItem(MappingItem(action: .esc), for: .doubleClick("tv"))
        XCTAssertNil(layer.triggerModes["double:tv"])
    }

    /// Switching costs one resolution per press (the frontmost app is read at the press): far
    /// below the 200 ms budget even with many profiles full of overrides.
    func testResolutionIsCheapWithManyProfiles() {
        var c = MappingConfiguration()
        let buttons = ["playPause", "menu", "tv", "siri", "volumeUp", "volumeDown", "mute", "power", "dpadUp", "dpadDown"]
        for i in 0..<50 {
            c.addApp("app.\(i)", name: "App \(i)")
            for b in buttons { c.setOverride(MappingItem(action: .cmdC, mode: .hold), for: .button(b), app: "app.\(i)") }
        }
        let start = Date()
        for i in 0..<1000 { _ = c.bindings(for: buttons[i % buttons.count], app: "app.\(i % 50)") }
        let perPress = Date().timeIntervalSince(start) / 1000
        XCTAssertLessThan(perPress, 0.002, "per press: \(perPress * 1000) ms")
    }

    func testOverriddenButtonsCountsKeysNotTriggers() {
        var c = config()
        c.setOverride(MappingItem(action: .esc), for: .doubleClick("playPause"), app: keynote)
        c.setOverride(MappingItem(action: .tab), for: .doubleClick("menu"), app: keynote)
        XCTAssertEqual(c.app(keynote)?.overriddenButtons, ["playPause", "menu"])
    }
}
