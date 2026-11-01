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

    // MARK: Keyboard while a remote is connected (remote seized → it sends no media events)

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

    // MARK: Remote reaching both paths (seize failed → opened unseized, BUG-01 acceptance 3)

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
}
