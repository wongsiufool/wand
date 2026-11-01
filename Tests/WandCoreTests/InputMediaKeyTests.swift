import XCTest
import WandCore

/// BUG-01 / NEW-05: media keys from the Mac keyboard pass through untouched; the remote's media
/// keys only run their mapping (once), whichever path — HID or the event tap — arrives first.
final class InputMediaKeyTests: XCTestCase {
    private let hold = InputTuning.mediaHoldWindow

    // MARK: No remote

    func testNoRemoteEverythingPasses() {
        let h = InputHarness()          // never connected
        XCTAssertEqual(h.media("volumeUp", .down), .pass)
        XCTAssertEqual(h.media("volumeUp", .down, repeat: true), .pass)
        XCTAssertEqual(h.media("volumeUp", .up), .pass)
        XCTAssertEqual(h.media("playPause", .down), .pass)
        XCTAssertEqual(h.media("playPause", .up), .pass)
        h.at(1)
        XCTAssertEqual(h.performed, [])
    }

    func testAfterDisconnectEverythingPassesAgain() {
        let h = InputHarness.connected()
        h.press("volumeUp", at: 0)
        h.pipeline.remoteDisconnected()
        h.at(0.1)
        XCTAssertEqual(h.media("volumeUp", .down), .pass)
        XCTAssertEqual(h.media("volumeUp", .up), .pass)
        XCTAssertEqual(h.performed, ["volumeUp=up"])
    }

    // MARK: Keyboard while a remote is connected and the remote sends HID only

    func testKeyboardMediaKeyIsHandedBackAfterTheHoldWindow() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("volumeUp", .down)
        XCTAssertEqual(h.fate(down), "held")
        h.at(hold - 0.001)
        XCTAssertEqual(h.fate(down), "held")
        h.at(hold)
        XCTAssertEqual(h.fate(down), "reinject")
        h.at(0.3)
        XCTAssertEqual(h.media("volumeUp", .up), .pass)
        XCTAssertEqual(h.performed, [])
    }

    func testKeyboardQuickTapIsReinjectedDownThenUp() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("playPause", .down)
        h.at(0.03)
        let up = h.media("playPause", .up)
        h.at(1)
        XCTAssertEqual(h.fate(down), "reinject")
        XCTAssertEqual(h.fate(up), "reinject")
        guard case .hold(let t1) = down, case .hold(let t2) = up else { return XCTFail() }
        XCTAssertEqual(h.resolutions.map(\.ticket), [t1, t2], "re-injected in arrival order")
        XCTAssertEqual(h.performed, [])
    }

    func testKeyboardLongPressRepeatsAndReleasePass() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("volumeDown", .down)
        var later: [InputMediaKeyArbiter.Verdict] = []
        for i in 0..<5 {
            h.at(0.5 + Double(i) * 0.08)
            later.append(h.media("volumeDown", .down, repeat: true))
        }
        h.at(1.2)
        later.append(h.media("volumeDown", .up))
        XCTAssertEqual(h.fate(down), "reinject")
        XCTAssertEqual(later.map(h.fate), Array(repeating: "pass", count: 6))
        XCTAssertEqual(h.performed, [])
    }

    func testKeyboardAndRemoteUsedTogether() {
        let h = InputHarness.connected()
        h.press("volumeUp", at: 0)                         // remote, seized: HID only
        h.at(0.01)
        let otherKey = h.media("volumeDown", .down)        // keyboard, different key, same moment
        h.at(0.5)
        let sameKeyLater = h.media("volumeUp", .down)      // keyboard, same key, well after
        h.at(2)
        XCTAssertEqual(h.fate(otherKey), "reinject")
        XCTAssertEqual(h.fate(sameKeyLater), "reinject")
        XCTAssertEqual(h.performed, ["volumeUp=up"])
    }

    /// The window can only correlate: one remote HID edge vouches for at most one media event,
    /// so a second same-key media press right after is not swallowed with it.
    func testOneHIDEdgeVouchesForOneMediaEvent() {
        let h = InputHarness.connected()
        h.at(0); h.hid("volumeUp", .down)
        h.at(0.01)
        XCTAssertEqual(h.media("volumeUp", .down), .consume)
        h.at(0.02); h.hid("volumeUp", .up)
        h.at(0.03); XCTAssertEqual(h.media("volumeUp", .up), .consume)
        h.at(0.06)
        let second = h.media("volumeUp", .down)
        h.at(1)
        XCTAssertEqual(h.fate(second), "reinject")
    }

    // MARK: Remote reaching both paths (its media mirror; seen on device even when seized)

    func testHIDFirstThenMediaFiresOnceAndConsumesBoth() {
        let h = InputHarness.connected()
        h.at(0); h.hid("volumeUp", .down, iface: 1); h.hid("volumeUp", .down, iface: 2)
        h.at(0.012)
        let down = h.media("volumeUp", .down)
        h.at(0.1); h.hid("volumeUp", .up, iface: 1); h.hid("volumeUp", .up, iface: 2)
        h.at(0.11)
        let up = h.media("volumeUp", .up)
        h.at(1)
        XCTAssertEqual(h.fate(down), "consume")
        XCTAssertEqual(h.fate(up), "consume")
        XCTAssertEqual(h.performed, ["volumeUp=up"])
    }

    func testMediaFirstThenHIDFiresOnceAndConsumesBoth() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("playPause", .down)
        h.at(0.015); h.hid("playPause", .down)
        XCTAssertEqual(h.fate(down), "consume")
        h.at(0.09)
        let up = h.media("playPause", .up)
        h.at(0.1); h.hid("playPause", .up)
        h.at(1)
        XCTAssertEqual(h.fate(up), "consume")
        XCTAssertEqual(h.performed, ["playPause=enter"])
    }

    /// Media release arriving before the HID release of the same press, while the down is held.
    func testQuickRemoteTapMediaFirstBothEventsConsumed() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("playPause", .down)
        h.at(0.02)
        let up = h.media("playPause", .up)
        h.at(0.03); h.hid("playPause", .down)
        h.at(0.04); h.hid("playPause", .up)
        h.at(1)
        XCTAssertEqual([h.fate(down), h.fate(up)], ["consume", "consume"])
        XCTAssertEqual(h.performed, ["playPause=enter"])
    }

    func testBothOrdersOverManyPressesNeverDoubleFire() {
        let h = InputHarness.connected()
        var verdicts: [InputMediaKeyArbiter.Verdict] = []
        for i in 0..<10 {
            let t = Double(i) * 0.5
            let lag = 0.002 + Double(i) * 0.006                 // 2 … 56 ms
            if i % 2 == 0 {
                h.at(t); h.hid("volumeDown", .down, iface: 1); h.hid("volumeDown", .down, iface: 2)
                h.at(t + lag); verdicts.append(h.media("volumeDown", .down))
                h.at(t + 0.1); h.hid("volumeDown", .up, iface: 2); h.hid("volumeDown", .up, iface: 1)
                h.at(t + 0.1 + lag); verdicts.append(h.media("volumeDown", .up))
            } else {
                h.at(t); verdicts.append(h.media("volumeDown", .down))
                h.at(t + lag); h.hid("volumeDown", .down, iface: 2); h.hid("volumeDown", .down, iface: 1)
                h.at(t + 0.1); verdicts.append(h.media("volumeDown", .up))
                h.at(t + 0.1 + lag); h.hid("volumeDown", .up, iface: 1); h.hid("volumeDown", .up, iface: 2)
            }
        }
        h.at(10)
        XCTAssertEqual(h.performed, Array(repeating: "volumeDown=down", count: 10))
        XCTAssertEqual(verdicts.map(h.fate), Array(repeating: "consume", count: 20))
    }

    /// NEW-05: HID A, HID B, media A — a single "last processed button" slot loses A.
    func testInterleavedButtonsDoNotBypassDedup() {
        let h = InputHarness.connected()
        h.at(0); h.hid("volumeUp", .down)
        h.at(0.005); h.hid("playPause", .down)
        h.at(0.01)
        let a = h.media("volumeUp", .down)
        let b = h.media("playPause", .down)
        h.at(1)
        XCTAssertEqual([h.fate(a), h.fate(b)], ["consume", "consume"])
        XCTAssertEqual(h.performed, ["volumeUp=up", "playPause=enter"])
    }

    func testRemoteLongPressUnseizedConsumesRepeats() {
        let h = InputHarness.connected()
        h.at(0); h.hid("volumeUp", .down)
        h.at(0.005)
        var verdicts = [h.media("volumeUp", .down)]
        for i in 0..<8 {
            h.at(0.5 + Double(i) * 0.08)
            verdicts.append(h.media("volumeUp", .down, repeat: true))
        }
        h.at(1.5); h.hid("volumeUp", .up)
        h.at(1.505); verdicts.append(h.media("volumeUp", .up))
        h.at(3)
        XCTAssertEqual(verdicts.map(h.fate), Array(repeating: "consume", count: 10))
        XCTAssertEqual(h.performed, ["volumeUp=up"])
    }

    /// Trade-off (documented): a media event the remote's HID never confirms is not the
    /// remote's as far as Wand can tell — it goes to the system, and no mapping runs from it.
    func testMediaWithoutHIDNeverRunsAMapping() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("playPause", .down)
        h.at(1)
        XCTAssertEqual(h.fate(down), "reinject")
        XCTAssertEqual(h.performed, [])
    }

    /// NEW-05: the media path used to fire the single action directly, skipping double-click.
    func testMediaFirstPressesStillGoThroughDoubleClick() {
        let h = InputHarness.connected()
        h.doubles["playPause"] = .tab
        var verdicts: [InputMediaKeyArbiter.Verdict] = []
        for start in [0.0, 0.15] {
            h.at(start); verdicts.append(h.media("playPause", .down))
            h.at(start + 0.01); h.hid("playPause", .down)
            h.at(start + 0.05); verdicts.append(h.media("playPause", .up))
            h.at(start + 0.06); h.hid("playPause", .up)
        }
        h.at(1)
        XCTAssertEqual(h.performed, ["double:playPause=tab"])
        XCTAssertEqual(verdicts.map(h.fate), Array(repeating: "consume", count: 4))
    }

    func testDisconnectHandsHeldEventsBack() {
        let h = InputHarness.connected()
        h.at(0)
        let down = h.media("mute", .down)
        h.at(0.01)
        h.pipeline.remoteDisconnected()
        XCTAssertEqual(h.fate(down), "reinject")
        XCTAssertEqual(h.media("mute", .up), .pass)
        h.at(1)
        XCTAssertEqual(h.resolutions.count, 1, "the cancelled hold timer must not resolve it twice")
    }

    // MARK: Same key on the keyboard and the remote at the same time (CX-01)

    /// Events that reached the system (passed, or held and re-injected), in decision order.
    private func toSystem(_ h: InputHarness, _ events: [(String, InputMediaKeyArbiter.Verdict)]) -> [String] {
        events.filter { ["pass", "reinject"].contains(h.fate($0.1)) }.map(\.0)
    }

    /// Remote HID only (no mirror), keyboard same key 60 ms later — outside the 50 ms window, the
    /// keyboard press (down and up) reaches the system. (It used to be eaten up to 200 ms.)
    func testHIDOnlyRemoteThenKeyboardSameKeyAfterTheWindowPasses() {
        let h = InputHarness.connected()
        h.at(0); h.hid("playPause", .down)
        h.at(0.06); let down = h.media("playPause", .down)
        h.at(0.08); h.hid("playPause", .up)
        h.at(0.2); let up = h.media("playPause", .up)
        h.at(1)
        XCTAssertEqual(toSystem(h, [("down", down), ("up", up)]), ["down", "up"])
        XCTAssertEqual(h.performed, ["playPause=enter"])
    }

    /// Known limit, pinned: HID only, keyboard same key inside the window → consumed.
    func testHIDOnlyRemoteThenKeyboardSameKeyInsideTheWindowIsTheKnownLimit() {
        let h = InputHarness.connected()
        h.at(0); h.hid("playPause", .down)
        h.at(0.01)
        XCTAssertEqual(h.media("playPause", .down), .consume)
    }

    /// Remote press with its mirror, keyboard same key 5 ms after the HID edge (before the
    /// mirror): one event of each identical pair is consumed, so the system still gets exactly
    /// one down and one up — the keyboard's press, whichever copy carries it.
    func testRemoteWithMirrorAndKeyboardSameKeyInsideTheWindow() {
        let h = InputHarness.connected()
        var events: [(String, InputMediaKeyArbiter.Verdict)] = []
        h.at(0); h.hid("playPause", .down)
        h.at(0.005); events.append(("down", h.media("playPause", .down)))   // keyboard
        h.at(0.010); events.append(("down", h.media("playPause", .down)))   // remote mirror
        h.at(0.3); events.append(("up", h.media("playPause", .up)))         // keyboard release
        h.at(0.5); h.hid("playPause", .up)
        h.at(0.51); events.append(("up", h.media("playPause", .up)))        // remote mirror
        h.at(2)
        XCTAssertEqual(toSystem(h, events), ["down", "up"])
        XCTAssertEqual(h.performed, ["playPause=enter"])
    }

    /// Reverse order: keyboard first (held), then the remote's HID edge and mirror.
    func testKeyboardFirstThenRemoteSameKey() {
        let h = InputHarness.connected()
        var events: [(String, InputMediaKeyArbiter.Verdict)] = []
        h.at(0); events.append(("down", h.media("mute", .down)))            // keyboard: held
        h.at(0.02); h.hid("mute", .down)                                    // claims it
        h.at(0.03); events.append(("down", h.media("mute", .down)))         // remote mirror
        h.at(0.12); h.hid("mute", .up)
        h.at(0.13); events.append(("up", h.media("mute", .up)))             // remote mirror
        h.at(0.4); events.append(("up", h.media("mute", .up)))              // keyboard release
        h.at(2)
        XCTAssertEqual(toSystem(h, events), ["down", "up"])
    }

    /// Both held for a while: the keyboard's repeats and release always reach the system; the
    /// remote's mirror press and release are consumed.
    func testOverlappingLongPressesOfTheSameKey() {
        let h = InputHarness.connected()
        var keyboard: [InputMediaKeyArbiter.Verdict] = []
        var remote: [InputMediaKeyArbiter.Verdict] = []
        h.at(0); keyboard.append(h.media("volumeUp", .down))
        h.at(0.5); keyboard.append(h.media("volumeUp", .down, repeat: true))
        h.at(0.6); h.hid("volumeUp", .down)
        h.at(0.61); remote.append(h.media("volumeUp", .down))
        h.at(0.7); keyboard.append(h.media("volumeUp", .down, repeat: true))   // both holding
        h.at(0.9); h.hid("volumeUp", .up)
        h.at(0.91); remote.append(h.media("volumeUp", .up))
        h.at(1.0); keyboard.append(h.media("volumeUp", .down, repeat: true))
        h.at(1.2); keyboard.append(h.media("volumeUp", .up))
        h.at(3)
        XCTAssertEqual(keyboard.map(h.fate), ["reinject", "pass", "pass", "pass", "pass"])
        XCTAssertEqual(remote.map(h.fate), ["consume", "consume"])
    }

    /// Both holding; the keyboard lets go first: with no remote HID up edge its release is held
    /// briefly and handed back; the remote's later release is still consumed.
    func testOverlapKeyboardReleasesFirst() {
        let h = InputHarness.connected()
        h.at(0); h.hid("volumeDown", .down)
        h.at(0.01); let remoteDown = h.media("volumeDown", .down)
        h.at(0.2); let keyDown = h.media("volumeDown", .down)
        h.at(0.4); let keyUp = h.media("volumeDown", .up)
        h.at(0.6); h.hid("volumeDown", .up)
        h.at(0.61); let remoteUp = h.media("volumeDown", .up)
        h.at(2)
        XCTAssertEqual([remoteDown, keyDown, keyUp, remoteUp].map(h.fate), ["consume", "reinject", "reinject", "consume"])
    }

    /// The remote's mirror release before its HID up edge: the late edge is absorbed and cannot
    /// vouch for a keyboard release right after.
    func testLateHIDUpEdgeAfterAConsumedReleaseVouchesForNothing() {
        let h = InputHarness.connected()
        h.at(0); h.hid("mute", .down)
        h.at(0.01); _ = h.media("mute", .down)
        h.at(0.1); XCTAssertEqual(h.media("mute", .up), .consume)       // mirror up first
        h.at(0.11); h.hid("mute", .up)                                  // its HID edge, late
        h.at(0.12); let keyboardDown = h.media("mute", .down)
        h.at(0.13); let keyboardUp = h.media("mute", .up)
        h.at(1)
        XCTAssertEqual([keyboardDown, keyboardUp].map(h.fate), ["reinject", "reinject"])
    }
}

