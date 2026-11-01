import XCTest
import WandCore

final class HIDButtonMapTests: XCTestCase {
    private func name(_ page: UInt32, _ usage: UInt32) -> String? {
        HIDButtonMap.buttonName(page: page, usage: usage)
    }

    func testGenericDesktopPage() {
        XCTAssertEqual(name(0x01, 0x86), "menu")
        XCTAssertEqual(name(0x01, 0x40), "menu")
        XCTAssertNil(name(0x01, 0x30))   // X axis
        XCTAssertNil(name(0x01, 0x00))
    }

    func testConsumerPage() {
        let expected: [UInt32: String] = [
            0x04: "siri", 0x60: "tv", 0x80: "select", 0x41: "select",
            0x42: "dpadUp", 0x43: "dpadDown", 0x44: "dpadLeft", 0x45: "dpadRight",
            0xCD: "playPause", 0xE9: "volumeUp", 0xEA: "volumeDown",
            0xB5: "nextTrack", 0xB6: "prevTrack", 0x223: "tv", 0x224: "back",
            0x40: "menu", 0x30: "power", 0x20: "mute", 0xE2: "mute",
        ]
        for (usage, button) in expected {
            XCTAssertEqual(name(0x0C, usage), button, String(format: "0x0C/0x%X", usage))
        }
        for usage: UInt32 in [0x00, 0x01, 0x46, 0xB7, 0xCC, 0xE8, 0x225, 0xFFFF] {
            XCTAssertNil(name(0x0C, usage), String(format: "0x0C/0x%X", usage))
        }
    }

    func testButtonPage() {
        XCTAssertEqual(name(0x09, 0x01), "select")
        XCTAssertNil(name(0x09, 0x02))
        XCTAssertNil(name(0x09, 0x00))
    }

    func testTelephonyPage() {
        XCTAssertEqual(name(0x0B, 0x21), "siri")
        XCTAssertEqual(name(0x0B, 0x2F), "siri")
        XCTAssertNil(name(0x0B, 0x20))
    }

    func testAppleVendorPageExplicitUsages() {
        XCTAssertEqual(name(0xFF00, 0x01), "siri")
        XCTAssertEqual(name(0xFF00, 0x02), "siri")
        XCTAssertEqual(name(0xFF00, 0x03), "siri")
    }

    /// Records current behavior (BUG-09): every Apple vendor page usage is treated as the Siri
    /// button, including usages that are not buttons at all. Update when BUG-09 is fixed.
    func testAppleVendorPageWildcardIsCurrentBehaviorBug09() {
        for usage: UInt32 in [0x00, 0x04, 0x0B, 0x23, 0xFF, 0xFFFF, UInt32.max] {
            XCTAssertEqual(name(0xFF00, usage), "siri", String(format: "0xFF00/0x%X", usage))
        }
    }

    func testUnknownPages() {
        for page: UInt32 in [0x00, 0x02, 0x07, 0x0D, 0x0F, 0xFF01, 0xFF0C, UInt32.max] {
            for usage: UInt32 in [0x01, 0x40, 0x80, 0xCD] {
                XCTAssertNil(name(page, usage), String(format: "0x%X/0x%X", page, usage))
            }
        }
    }
}
