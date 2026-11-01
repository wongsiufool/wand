import Foundation

/// Siri Remote hardware generation, identified from the HID ProductID.
/// The localized `displayName` lives in the app target (it depends on the app bundle's strings).
public enum AppleRemoteModel: String {
    case a1513, a2540, a2854, unknown

    public static func identify(productID: Int) -> AppleRemoteModel {
        switch productID {
        case 0x0221, 0x0255, 0x0266, 0x0267, 0x0269: return .a1513
        case 0x026D, 0x0C4E, 0x030D: return .a2540
        case 0x0314, 0x0315, 0x0C4F, 0x030E: return .a2854
        default: return .unknown
        }
    }

    /// Known Siri Remote / Apple TV Remote product IDs, used by RemoteDetector to match devices.
    /// Note: does not include 0x0315 even though `identify` maps it to `.a2854` — kept as-is
    /// (a 0x0315 device only matches via its product name); see WandCoreTests.
    public static let knownProductIDs: [Int] = [
        0x0221, 0x0255, 0x0266, 0x0267, 0x0269,
        0x026D, 0x0314, 0x0C4E, 0x0C4F, 0x030D, 0x030E
    ]
}
