import Foundation

/// Siri Remote hardware generation, identified from the HID ProductID.
/// The localized `displayName` lives in the app target (it depends on the app bundle's strings).
public enum AppleRemoteModel: String {
    case a1513, a2540, a2854, unknown

    /// The one table of known Siri Remote / Apple TV Remote product IDs (ARCH-04): both the
    /// model lookup and the detector's matching list come from it.
    public static let productTable: [Int: AppleRemoteModel] = [
        0x0221: .a1513, 0x0255: .a1513, 0x0266: .a1513, 0x0267: .a1513, 0x0269: .a1513,
        0x026D: .a2540, 0x0C4E: .a2540, 0x030D: .a2540,
        0x0314: .a2854, 0x0315: .a2854, 0x0C4F: .a2854, 0x030E: .a2854,
    ]

    public static func identify(productID: Int) -> AppleRemoteModel {
        productTable[productID] ?? .unknown
    }

    /// Product IDs RemoteDetector matches (sorted, for stable logs).
    public static let knownProductIDs: [Int] = productTable.keys.sorted()

    /// Which remote outline the panel draws: the first generation is a different shape.
    public var isFirstGeneration: Bool { self == .a1513 }
}
