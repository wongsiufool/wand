import Foundation

/// Which remotes are connected, as a set of physical devices each made of HID interfaces
/// (NEW-01 / D3 / NFR-07), and the stop barrier for late detector callbacks (NEW-02).
///
/// Rules:
/// - Interfaces are grouped by `DeviceGroupingStrategy` (`DeviceInterfaceInfo` → `DeviceID`).
/// - A device is connected from its first interface until its *last* interface is removed;
///   removing any other interface only shrinks it. Two remotes of the same model are two devices.
/// - The same interface reported twice (the IOHIDManager matching callback and the startup
///   enumeration both report every device) is ignored, as is the removal of an unknown interface.
/// - Detection runs in sessions: `start()` and `stop()` each open a new generation. Every
///   deferred delivery from the App (a callback hop, the startup enumeration) carries the
///   generation it was issued in; anything from an older generation, or arriving while stopped,
///   is dropped without touching state — so a task queued before `stop()` can never report a
///   remote "connected" afterwards, not even after a quick restart.
/// - `stop()` disconnects every device.
/// - The *primary* device (whose model the menu shows) is the connected one most recently
///   connected or pressed.
/// - `remoteDigitizerLocationIDs` is the LocationID of every digitizer interface of a connected
///   remote: the only MultitouchSupport devices the trackpad may follow (BUG-02).
///
/// Single-threaded (the App drives it from the main thread).
public final class DeviceRegistry {
    public enum Event: Equatable {
        /// First interface of a physical device: the device is connected.
        case deviceConnected(DeviceID)
        /// An interface of a connected device appeared (also sent for the first one, after
        /// `deviceConnected`). The App seizes / opens it.
        case interfaceAdded(DeviceID, interface: UInt64)
        /// An interface went away while other interfaces of its device remain.
        case interfaceRemoved(DeviceID, interface: UInt64)
        /// The device's last interface is gone (or detection stopped).
        case deviceDisconnected(DeviceID)
    }

    public struct Device: Equatable {
        public let id: DeviceID
        /// Interface IDs in arrival order.
        public fileprivate(set) var interfaces: [UInt64]
        public let productID: Int
        public let productName: String?
        public var model: AppleRemoteModel { AppleRemoteModel.identify(productID: productID) }
        /// Recency stamp: bumped on connect and on activity (higher = more recent).
        fileprivate var recency: Int
    }

    /// Connected / model summary for the menu bar.
    public struct Status: Equatable {
        public var connectedCount: Int
        /// The device the menu shows (most recently connected or pressed), nil when none.
        public var primary: DeviceID?
        public var primaryModel: AppleRemoteModel?
        public var isConnected: Bool { connectedCount > 0 }

        public init(connectedCount: Int, primary: DeviceID?, primaryModel: AppleRemoteModel?) {
            self.connectedCount = connectedCount
            self.primary = primary
            self.primaryModel = primaryModel
        }
    }

    public let strategy: DeviceGroupingStrategy
    public private(set) var generation = 0
    public private(set) var isRunning = false
    private var devicesByID: [DeviceID: Device] = [:]
    private var deviceOfInterface: [UInt64: DeviceID] = [:]
    /// Digitizer interface → its LocationID (BUG-02), for interfaces of connected devices.
    private var digitizerLocationOfInterface: [UInt64: UInt64] = [:]
    private var recencyCounter = 0

    /// Diagnostic lines (grouping decisions, dropped stale deliveries).
    public var onDebug: ((String) -> Void)?

    public init(strategy: DeviceGroupingStrategy = .default) {
        self.strategy = strategy
    }

    /// Connected devices, in connection order.
    public var devices: [Device] {
        devicesByID.values.sorted { firstSeen[$0.id, default: 0] < firstSeen[$1.id, default: 0] }
    }
    private var firstSeen: [DeviceID: Int] = [:]

    public func device(_ id: DeviceID) -> Device? { devicesByID[id] }
    public func device(ofInterface interface: UInt64) -> DeviceID? { deviceOfInterface[interface] }

    /// LocationIDs of the digitizer interfaces of every connected remote (BUG-02 / NEW-26):
    /// MultitouchSupport reports the remote's touch surface with deviceID == this LocationID.
    public var remoteDigitizerLocationIDs: Set<UInt64> { Set(digitizerLocationOfInterface.values) }

    /// The remote whose touch interface has this LocationID (the MultitouchSupport deviceID).
    public func device(ofDigitizerLocation location: UInt64) -> DeviceID? {
        digitizerLocationOfInterface.first { $0.value == location }.flatMap { deviceOfInterface[$0.key] }
    }

    public var status: Status {
        let primary = devicesByID.values.max { $0.recency < $1.recency }
        return Status(connectedCount: devicesByID.count, primary: primary?.id, primaryModel: primary?.model)
    }

    // MARK: - Sessions

    /// Begin a detection session. Returns its generation (to stamp deferred deliveries with).
    @discardableResult
    public func start() -> Int {
        generation += 1
        isRunning = true
        return generation
    }

    /// End the session: every device disconnects, and deliveries stamped with any earlier
    /// generation are dropped from now on.
    @discardableResult
    public func stop() -> [Event] {
        generation += 1
        isRunning = false
        let events = devices.map { Event.deviceDisconnected($0.id) }
        devicesByID.removeAll()
        deviceOfInterface.removeAll()
        digitizerLocationOfInterface.removeAll()
        firstSeen.removeAll()
        return events
    }

    /// Whether a delivery stamped `generation` still belongs to the running session.
    public func isCurrent(_ generation: Int) -> Bool {
        isRunning && generation == self.generation
    }

    // MARK: - Interfaces

    public func interfaceAdded(_ info: DeviceInterfaceInfo, generation: Int) -> [Event] {
        guard accept(generation, "add if=0x\(String(info.interfaceID, radix: 16, uppercase: true))") else { return [] }
        guard deviceOfInterface[info.interfaceID] == nil else { return [] }
        let id = strategy.deviceID(for: info)
        onDebug?("NEW-01 group if=0x\(String(info.interfaceID, radix: 16, uppercase: true)) → \(id) (strategy \(strategy.name))")
        deviceOfInterface[info.interfaceID] = id
        if let location = info.digitizerLocationID {
            digitizerLocationOfInterface[info.interfaceID] = location
        }
        if var device = devicesByID[id] {
            device.interfaces.append(info.interfaceID)
            devicesByID[id] = device
            return [.interfaceAdded(id, interface: info.interfaceID)]
        }
        recencyCounter += 1
        firstSeen[id] = recencyCounter
        devicesByID[id] = Device(id: id, interfaces: [info.interfaceID], productID: info.productID,
                                 productName: info.productName, recency: recencyCounter)
        return [.deviceConnected(id), .interfaceAdded(id, interface: info.interfaceID)]
    }

    public func interfaceRemoved(_ interface: UInt64, generation: Int) -> [Event] {
        guard accept(generation, "remove if=0x\(String(interface, radix: 16, uppercase: true))") else { return [] }
        guard let id = deviceOfInterface.removeValue(forKey: interface), var device = devicesByID[id] else { return [] }
        digitizerLocationOfInterface[interface] = nil
        device.interfaces.removeAll { $0 == interface }
        guard device.interfaces.isEmpty else {
            devicesByID[id] = device
            return [.interfaceRemoved(id, interface: interface)]
        }
        devicesByID[id] = nil
        firstSeen[id] = nil
        return [.deviceDisconnected(id)]
    }

    /// A press on `device`: it becomes the primary one. Returns whether the primary changed.
    @discardableResult
    public func noteActivity(_ id: DeviceID) -> Bool {
        guard var device = devicesByID[id] else { return false }
        let before = status.primary
        if before == id { return false }
        recencyCounter += 1
        device.recency = recencyCounter
        devicesByID[id] = device
        return status.primary != before
    }

    private func accept(_ generation: Int, _ what: String) -> Bool {
        if isCurrent(generation) { return true }
        onDebug?("NEW-02 dropped stale \(what) (generation \(generation), current \(self.generation)\(isRunning ? "" : ", stopped"))")
        return false
    }
}
