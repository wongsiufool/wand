import XCTest
@testable import WandCore

/// FEAT-02 in the pipeline: each press takes a full snapshot of its bindings from the profile
/// in effect at that moment. Rules when the frontmost app changes (the App then calls
/// `configurationChanged`):
/// - a click already fired stays fired; the next press resolves for the new app;
/// - a single click parked for double-click resolution is dropped, never run in the new app
///   (NEW-07); the next press starts a fresh cycle with the new app's bindings;
/// - a held key stays held until its remote key is released, and the release lets go of what
///   the press pressed (FEAT-01 ledger): a push-to-talk hold survives a focus change;
/// - without a change event, a parked click runs its own snapshot (action and data).
final class InputProfileTests: XCTestCase {
    private let terminal = "com.apple.Terminal", keynote = "com.apple.iWork.Keynote"

    private func harness() -> InputHarness {
        var c = MappingConfiguration()
        c.addApp(terminal, name: "Terminal")
        c.addApp(keynote, name: "Keynote")
        c.setOverride(MappingItem(action: .customText, text: TextActionSpec(text: "ls", suffix: .enter)),
                      for: .button("playPause"), app: terminal)
        c.setOverride(MappingItem(action: .right), for: .button("playPause"), app: keynote)
        c.setOverride(MappingItem(action: .rightCmd, mode: .hold), for: .button("siri"), app: terminal)
        c.global.doubleClickMappings["tv"] = .cmdW
        c.setOverride(MappingItem(action: .esc), for: .doubleClick("tv"), app: keynote)
        let h = InputHarness.connected()
        h.configuration = c
        return h
    }

    private func switchTo(_ h: InputHarness, _ app: String?) {
        h.frontmost = app
        h.pipeline.configurationChanged(reason: "frontmost app changed")
    }

    func testEachPressUsesTheProfileInFrontAtThatPress() {
        let h = harness()
        h.frontmost = terminal
        h.press("playPause", at: 0, ifaces: [1])
        switchTo(h, keynote)
        h.press("playPause", at: 1, ifaces: [1])
        switchTo(h, "com.apple.Safari")
        h.press("playPause", at: 2, ifaces: [1])
        XCTAssertEqual(h.performed, ["playPause=customText", "playPause=right", "playPause=enter"])
        XCTAssertEqual(h.performedItems[0].text, TextActionSpec(text: "ls", suffix: .enter), "the data travels with the press")
    }

    func testWandInFrontUsesGlobal() {
        let h = harness()
        h.frontmost = "com.wand.app"
        h.press("playPause", at: 0, ifaces: [1])
        XCTAssertEqual(h.performed, ["playPause=enter"])
    }

    func testParkedClickIsDroppedWhenTheFrontmostAppChanges() {
        let h = harness()
        h.frontmost = keynote
        h.press("tv", at: 0, ifaces: [1])          // parked: tv has a double click
        switchTo(h, terminal)
        h.at(1)
        XCTAssertEqual(h.performed, [], "not run in the new app")
        h.press("tv", at: 1.0, ifaces: [1])
        h.press("tv", at: 1.1, ifaces: [1])
        XCTAssertEqual(h.performed, ["double:tv=cmdW"], "a fresh cycle with Terminal's (inherited) double click")
    }

    func testParkedClickRunsItsOwnSnapshot() {
        let h = harness()
        h.frontmost = keynote
        h.press("tv", at: 0, ifaces: [1])
        h.frontmost = terminal                     // no change event: the snapshot decides
        h.press("tv", at: 0.1, ifaces: [1])
        XCTAssertEqual(h.performed, ["double:tv=esc"], "Keynote's double click, taken at the first press")
    }

    func testHoldSurvivesAFocusChangeAndReleasesWhatItPressed() {
        let h = harness()
        h.frontmost = terminal
        h.at(0); h.hid("siri", .down)
        XCTAssertEqual(h.holdLog, ["begin:siri=rightCmd"])
        switchTo(h, keynote)                       // e.g. a dictation window takes focus
        XCTAssertEqual(h.pipeline.heldCount, 1, "still held")
        h.at(3); h.hid("siri", .up)
        XCTAssertEqual(h.holdLog, ["begin:siri=rightCmd", "end:unspecified/siri"])
        h.press("siri", at: 4, ifaces: [1])
        XCTAssertEqual(h.performed, ["siri=space"], "Keynote inherits the global tap")
    }

    func testHoldModeIsPerProfile() {
        let h = harness()
        h.frontmost = keynote
        h.at(0); h.hid("siri", .down)
        h.at(0.1); h.hid("siri", .up)
        XCTAssertEqual(h.holdLog, [])
        XCTAssertEqual(h.performed, ["siri=space"])
    }
}
