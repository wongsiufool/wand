import Foundation

// 物理设备身份（NEW-01 / 决策 D3 / NFR-07）。
// One Siri Remote shows up as several HID interfaces (buttons, touch, …). Everything that is
// about "the remote" — connected / disconnected, press dedup, the model shown in the menu —
// is per physical device, so interfaces are grouped into devices by a replaceable strategy.

/// One physical remote. The raw value says which property it was derived from
/// (`loc:` / `pdu:` / `sn:` / `if:`), so log lines show the grouping basis.
public struct DeviceID: Hashable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }

    /// Used by callers that do not track devices (the single-remote pipeline API, tests).
    public static let unspecified = DeviceID("unspecified")

    public var description: String { rawValue }

    public static func < (lhs: DeviceID, rhs: DeviceID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The identity properties of one HID interface, read once when IOKit matches it.
/// Missing properties are nil; empty strings and a zero location are treated as missing.
public struct DeviceInterfaceInfo: Equatable {
    /// IORegistry entry ID of the interface (stable while it exists, unique system-wide).
    public var interfaceID: UInt64
    public var vendorID: Int
    public var productID: Int
    public var productName: String?
    /// `kIOHIDLocationIDKey`.
    public var locationID: Int?
    /// `kIOHIDSerialNumberKey`.
    public var serialNumber: String?
    /// `kIOHIDPhysicalDeviceUniqueIDKey`.
    public var physicalDeviceUniqueID: String?
    /// `kIOHIDPrimaryUsagePageKey` (0x0C consumer buttons, 0x0D digitizer).
    public var primaryUsagePage: Int?
    /// `kIOHIDPrimaryUsageKey`.
    public var primaryUsage: Int?

    public init(interfaceID: UInt64, vendorID: Int, productID: Int, productName: String? = nil,
                locationID: Int? = nil, serialNumber: String? = nil, physicalDeviceUniqueID: String? = nil,
                primaryUsagePage: Int? = nil, primaryUsage: Int? = nil) {
        self.interfaceID = interfaceID
        self.vendorID = vendorID
        self.productID = productID
        self.productName = productName
        self.locationID = locationID
        self.serialNumber = serialNumber
        self.physicalDeviceUniqueID = physicalDeviceUniqueID
        self.primaryUsagePage = primaryUsagePage
        self.primaryUsage = primaryUsage
    }

    public var model: AppleRemoteModel { AppleRemoteModel.identify(productID: productID) }

    /// HID Digitizer usage page: the remote's touch surface interface.
    public static let digitizerUsagePage = 0x0D

    /// The interface's LocationID as the unsigned 64-bit value MultitouchSupport's deviceID is
    /// compared with (BUG-02), when this is a digitizer interface with a nonzero location.
    /// On-device (A2854, 2026-11-01): digitizer LocationID 0xABCECBA8 == MT deviceID 0xABCECBA8.
    public var digitizerLocationID: UInt64? {
        guard primaryUsagePage == Self.digitizerUsagePage, let location = locationID, location != 0 else { return nil }
        return UInt64(UInt(bitPattern: location))
    }
}

/// How HID interfaces are grouped into physical devices. The rule is a value that can be
/// swapped without touching the registry (`NEW-01 group` logs the key each interface got).
///
/// On-device probe (Siri Remote 3rd gen A2854, Bluetooth LE, 2026-11-01): its 4 HID interfaces
/// each have a different LocationID (0xABCECBA8 / A9 / AC / AE) but share PhysicalDeviceUniqueID
/// and SerialNumber, so LocationID must not be the first key.
public struct DeviceGroupingStrategy {
    public let name: String
    private let rule: (DeviceInterfaceInfo) -> DeviceID?

    /// `rule` returns nil when the interface lacks the property; the interface then becomes a
    /// device of its own (`perInterface`), never merged with an unrelated one.
    public init(name: String, rule: @escaping (DeviceInterfaceInfo) -> DeviceID?) {
        self.name = name
        self.rule = rule
    }

    public func deviceID(for info: DeviceInterfaceInfo) -> DeviceID {
        rule(info) ?? Self.perInterfaceID(info)
    }

    /// `kIOHIDLocationIDKey`. Per interface, not per device, on a Bluetooth LE Siri Remote
    /// (see above); only a last-resort key.
    public static let locationID = DeviceGroupingStrategy(name: "locationID") { info in
        guard let location = info.locationID, location != 0 else { return nil }
        return DeviceID(String(format: "loc:0x%llX", UInt64(UInt(bitPattern: location))))
    }

    public static let physicalDeviceUniqueID = DeviceGroupingStrategy(name: "physicalDeviceUniqueID") { info in
        nonEmpty(info.physicalDeviceUniqueID).map { DeviceID("pdu:\($0)") }
    }

    /// Serial numbers are only unique per product, so the key includes vendor and product.
    public static let serialNumber = DeviceGroupingStrategy(name: "serialNumber") { info in
        nonEmpty(info.serialNumber).map {
            DeviceID(String(format: "sn:%X:%X:", info.vendorID, info.productID) + $0)
        }
    }

    /// Every interface is its own device (the last-resort fallback).
    public static let perInterface = DeviceGroupingStrategy(name: "perInterface") { perInterfaceID($0) }

    /// The first rule that yields a key wins.
    public static func firstAvailable(_ strategies: [DeviceGroupingStrategy]) -> DeviceGroupingStrategy {
        DeviceGroupingStrategy(name: strategies.map(\.name).joined(separator: ">")) { info in
            for strategy in strategies {
                if let id = strategy.rule(info) { return id }
            }
            return nil
        }
    }

    /// PhysicalDeviceUniqueID, then serial number, then LocationID, then one device per interface.
    public static let `default` = firstAvailable([.physicalDeviceUniqueID, .serialNumber, .locationID])

    private static func perInterfaceID(_ info: DeviceInterfaceInfo) -> DeviceID {
        DeviceID(String(format: "if:0x%llX", info.interfaceID))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
