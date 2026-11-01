import XCTest
import WandCore

final class AppleRemoteModelTests: XCTestCase {
    func testIdentifyKnownIDs() {
        for id in [0x0221, 0x0255, 0x0266, 0x0267, 0x0269] {
            XCTAssertEqual(AppleRemoteModel.identify(productID: id), .a1513, String(format: "0x%04X", id))
        }
        for id in [0x026D, 0x0C4E, 0x030D] {
            XCTAssertEqual(AppleRemoteModel.identify(productID: id), .a2540, String(format: "0x%04X", id))
        }
        for id in [0x0314, 0x0315, 0x0C4F, 0x030E] {
            XCTAssertEqual(AppleRemoteModel.identify(productID: id), .a2854, String(format: "0x%04X", id))
        }
    }

    func testIdentifyUnknownIDs() {
        for id in [0, -1, 0x004C, 0x0220, 0x026E, 0x0316, 0x0C50, 0xFFFF, Int.max, Int.min] {
            XCTAssertEqual(AppleRemoteModel.identify(productID: id), .unknown, "\(id)")
        }
    }

    func testRawValuesMatchLocalizationKeys() {
        // displayName (app side) reads "model.<rawValue>" from Localizable.strings.
        XCTAssertEqual(AppleRemoteModel.a1513.rawValue, "a1513")
        XCTAssertEqual(AppleRemoteModel.a2540.rawValue, "a2540")
        XCTAssertEqual(AppleRemoteModel.a2854.rawValue, "a2854")
        XCTAssertEqual(AppleRemoteModel.unknown.rawValue, "unknown")
    }

    func testKnownProductIDsAreAllIdentified() {
        for id in AppleRemoteModel.knownProductIDs {
            XCTAssertNotEqual(AppleRemoteModel.identify(productID: id), .unknown, String(format: "0x%04X", id))
        }
        XCTAssertEqual(Set(AppleRemoteModel.knownProductIDs).count, AppleRemoteModel.knownProductIDs.count)
    }

    /// Records current behavior, not intended behavior: `identify` knows 0x0315 (A2854) but the
    /// detector's matching list does not, so a 0x0315 remote is only matched by its product name.
    /// If this is fixed, flip the assertion and drop this note.
    func testKnownProductIDsMissing0x0315IsCurrentBehavior() {
        let identified = (0...0xFFFF).filter { AppleRemoteModel.identify(productID: $0) != .unknown }
        let missing = Set(identified).subtracting(AppleRemoteModel.knownProductIDs)
        XCTAssertEqual(missing, [0x0315])
        XCTAssertFalse(AppleRemoteModel.knownProductIDs.contains(0x0315))
    }
}
