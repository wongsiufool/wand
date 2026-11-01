import Foundation

// Which MultitouchSupport device the trackpad follows, and when to (re)start it
// (BUG-02 / BUG-05 / NEW-26 / NFR-07).
//
// On-device (Siri Remote 3rd gen A2854, Mac mini, macOS 27.0.1, 2026-11-01): the remote's
// digitizer HID interface (page 0x0D usage 0x01) has LocationID 0xABCECBA8, and its
// MultitouchSupport device reports deviceID 0xABCECBA8 (familyID 145, driverType 4,
// 2775x2775, isBuiltIn=false). A Magic Trackpad is also "not built in", so isBuiltIn cannot
// tell the two apart — the deviceID ↔ LocationID link can.

/// Picks the MultitouchSupport device of a connected remote, by identity only.
public enum TouchDeviceSelector {
    /// How the chosen deviceID matched a remote digitizer LocationID.
    public enum Match: String, Equatable {
        /// All 64 bits equal.
        case fullID
        /// Only the low 32 bits equal (one side sign-extended or carrying extra high bits).
        case low32
    }

    public enum NoneReason: String, Equatable {
        /// No connected remote has a digitizer interface (none connected, or its HID interfaces
        /// have not appeared yet — MultitouchSupport can list the device first).
        case noRemoteDigitizer
        /// No MultitouchSupport device reported a deviceID (MTDeviceGetDeviceID missing / failing).
        case noDeviceIDs
        /// Remotes are connected but no listed device has their LocationID (e.g. only a Magic
        /// Trackpad is listed): touch stays off rather than taking over another trackpad.
        case noMatchingDevice
    }

    public enum Choice: Equatable {
        case selected(index: Int, deviceID: UInt64, match: Match)
        case none(NoneReason)

        public var deviceID: UInt64? {
            if case let .selected(_, id, _) = self { return id }
            return nil
        }
    }

    /// `deviceIDs[i]` is the deviceID of the i-th listed MT device (nil when unreadable).
    /// Full 64-bit matches win over low-32-bit matches. Among several matches (two remotes) the
    /// current device is kept, otherwise the first listed one is taken.
    public static func select(deviceIDs: [UInt64?], remoteDigitizerLocations: Set<UInt64>,
                              current: UInt64? = nil) -> Choice {
        guard !remoteDigitizerLocations.isEmpty else { return .none(.noRemoteDigitizer) }
        guard deviceIDs.contains(where: { $0 != nil }) else { return .none(.noDeviceIDs) }

        func pick(_ matches: [(index: Int, id: UInt64)], _ match: Match) -> Choice? {
            guard let first = matches.first else { return nil }
            let chosen = matches.first { $0.id == current } ?? first
            return .selected(index: chosen.index, deviceID: chosen.id, match: match)
        }
        let listed = deviceIDs.enumerated().compactMap { offset, id in id.map { (index: offset, id: $0) } }

        if let full = pick(listed.filter { remoteDigitizerLocations.contains($0.id) }, .fullID) {
            return full
        }
        let low = Set(remoteDigitizerLocations.map { UInt32(truncatingIfNeeded: $0) })
        if let low32 = pick(listed.filter { low.contains(UInt32(truncatingIfNeeded: $0.id)) }, .low32) {
            return low32
        }
        return .none(.noMatchingDevice)
    }
}

/// Whether to keep, (re)start or stop the trackpad's MultitouchSupport device (BUG-05).
///
/// Idle time is never a reason: a device is restarted only when it is actually invalid —
/// gone from the MT list, `MTDeviceIsRunning` false, the system woke, or it is no longer (or
/// not yet) the device of a connected remote. A remote reconnecting removes and re-adds its
/// digitizer LocationID, which stops and then restarts the device through the same rules.
public enum TouchDeviceReconciler {
    public enum Trigger: String, Equatable {
        /// `TouchHandler.start()`.
        case launch
        /// The 2-second validity check.
        case periodic
        /// The connected remotes' digitizer LocationIDs changed.
        case remotesChanged
        /// NSWorkspace did-wake: MultitouchSupport stops delivering until restarted.
        case wake
        /// A remote button was pressed while there was no running device (the remote woke up).
        case buttonActivity
    }

    /// The device currently started.
    public struct Current: Equatable {
        public var deviceID: UInt64
        /// `MTDeviceIsRunning` (true when the symbol is unavailable).
        public var isRunning: Bool

        public init(deviceID: UInt64, isRunning: Bool) {
            self.deviceID = deviceID
            self.isRunning = isRunning
        }
    }

    public enum Decision: Equatable {
        /// Nothing to do (the current device is fine, or there is none and nothing to start).
        case keep
        /// Start the listed device at `index`, stopping the current one first if any.
        case start(index: Int, deviceID: UInt64, reason: String)
        /// Stop the current device; touch stays off.
        case stop(reason: String)

        public var isKeep: Bool { self == .keep }
    }

    public static func decide(current: Current?, deviceIDs: [UInt64?], remoteDigitizerLocations: Set<UInt64>,
                              trigger: Trigger) -> (decision: Decision, choice: TouchDeviceSelector.Choice) {
        let choice = TouchDeviceSelector.select(deviceIDs: deviceIDs, remoteDigitizerLocations: remoteDigitizerLocations,
                                                current: current?.deviceID)
        guard case let .selected(index, id, match) = choice else {
            guard let current = current else { return (.keep, choice) }
            let why: String
            if case let .none(reason) = choice { why = reason.rawValue } else { why = "?" }
            let listed = deviceIDs.contains(current.deviceID)
            return (.stop(reason: "\(why)\(listed ? "" : ", current device no longer listed")"), choice)
        }
        let how = "matched \(match.rawValue)"
        guard let current = current else {
            return (.start(index: index, deviceID: id, reason: "\(how), no device was running (\(trigger.rawValue))"), choice)
        }
        if current.deviceID != id {
            let listed = deviceIDs.contains(current.deviceID)
            return (.start(index: index, deviceID: id,
                           reason: "\(how), replaces 0x\(String(current.deviceID, radix: 16, uppercase: true))"
                               + (listed ? "" : " (no longer listed)")), choice)
        }
        if !current.isRunning {
            return (.start(index: index, deviceID: id, reason: "\(how), MTDeviceIsRunning=false (\(trigger.rawValue))"), choice)
        }
        if trigger == .wake {
            return (.start(index: index, deviceID: id, reason: "\(how), system woke"), choice)
        }
        return (.keep, choice)
    }
}
