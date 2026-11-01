import XCTest
import WandCore

/// CX-15 / SEC-02: per-event probe lines are trace lines, and an hour of default use stays
/// within the log's hourly byte budget.
final class LogBudgetTests: XCTestCase {
    func testPerEventProbesAreTraceAndSummariesStayProbe() {
        for line in ["BUG-01 media mute down 4.2ms after HID (HID first) → consume",
                     "BUG-01 tap mute down stateID=1 pid=0 flags=0x100 → consume",
                     "BUG-01 fields mute remote #1: 41=1",
                     "NEW-06 mirror menu down from hid(if=0x1 C/0) +1.0ms after the press edge",
                     "BUG-09 unknown Apple vendor usage 0x3 value=1 ignored"] {
            XCTAssertEqual(LogPolicy.probeLevel(of: line), .trace, line)
        }
        for line in ["NEW-01 group if=0x10003EA99 → pdu:A7CB", "HID connect entryID=0x1 Product=x",
                     "BUG-05 trackpad started deviceID=0xABCECBA8 session=1 status=0 (launch)",
                     "NEW-04 first press after connect NOT swallowed (policy off): menu"] {
            XCTAssertEqual(LogPolicy.probeLevel(of: line), .probe, line)
        }
    }

    /// One hour: a remote press every 3 s (each reported on 3 interfaces, media buttons also as
    /// a media mirror), a keyboard media key every minute, the remote reconnecting 4 times.
    /// Only lines written with the default switches count (probe on, debug off).
    func testAnHourOfDefaultUseFitsTheBudget() {
        let h = InputHarness.connected()
        var standard: [String] = []
        h.pipeline.onDebug = { standard.append($0) }
        let buttons = ["menu", "playPause", "volumeUp", "select", "siri", "mute", "tv"]
        let mediaButtons: Set<String> = ["playPause", "volumeUp", "mute"]
        var t = 0.0
        var i = 0
        while t < 3600 {
            let button = buttons[i % buttons.count]
            h.at(t)
            for iface: UInt64 in [1, 2, 3] { h.hid(button, .down, iface: iface) }
            if mediaButtons.contains(button) { _ = h.media(button, .down) }
            h.at(t + 0.08)
            for iface: UInt64 in [1, 2, 3] { h.hid(button, .up, iface: iface) }
            if mediaButtons.contains(button) { _ = h.media(button, .up) }
            if i % 20 == 0 {
                h.at(t + 1); _ = h.media("volumeDown", .down)
                h.at(t + 1.1); _ = h.media("volumeDown", .up)
            }
            if i % 300 == 299 {
                h.at(t + 1.5)
                h.pipeline.remoteDisconnected()
                h.pipeline.connectionStarted()
            }
            t += 3
            i += 1
        }
        h.at(3700)

        // Each written line: "2026-11-01 07:44:47 +0000 " + optional "🔬 probe " + text + "\n".
        let stamp = 26
        let probePrefix = "🔬 probe ".utf8.count
        let written = h.probes.filter { LogPolicy.isEnabled(LogPolicy.probeLevel(of: $0), debugLogging: nil, probeLogging: nil) }
        let bytes = written.reduce(0) { $0 + stamp + probePrefix + $1.utf8.count + 1 }
            + standard.reduce(0) { $0 + stamp + $1.utf8.count + 1 }
        let traceOnly = h.probes.count - written.count
        XCTAssertGreaterThan(traceOnly, 1000, "the load really produced per-event lines")
        XCTAssertLessThan(bytes, LogPolicy.hourlyByteBudget, "\(bytes) bytes in an hour")
        // For the record: what the same hour cost before the per-event lines became trace.
        let before = h.probes.reduce(0) { $0 + stamp + probePrefix + $1.utf8.count + 1 }
        print("log budget: default \(bytes) B/h, with per-event probes \(before) B/h, budget \(LogPolicy.hourlyByteBudget)")
    }
}
