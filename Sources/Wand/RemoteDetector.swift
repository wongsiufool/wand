//
//  RemoteDetector.swift
//  Wand
//
//  Detects Siri Remote via IOKit HID
//

import Foundation
import IOKit
import IOKit.hid
import WandCore

/// Localized display name; the model enum and product-ID table live in WandCore.
extension AppleRemoteModel {
    /// Localized display name (e.g. "Siri Remote 第三代 A2854" / "Siri Remote 3rd gen A2854").
    var displayName: String { tr("model.\(rawValue)") }
}

/// Append diagnostic line to /tmp/wand.log (unified-log redacts NSLog under hardened runtime).
func rmDebug(_ msg: String) {
    let line = "\(Date()) \(msg)\n"
    if let data = line.data(using: .utf8) {
        let path = "/tmp/wand.log"
        if let fh = FileHandle(forWritingAtPath: path) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

/// Hardware probe line (BUG-02 / NEW-01 / NEW-04 / FEAT-07 investigation). Log-only: nothing
/// reads these back. Grep the log with: grep '🔬 probe' /tmp/wand.log
func rmProbe(_ msg: String) {
    rmDebug("🔬 probe \(msg)")
}

/// Thin IOHIDManager adapter: matches Siri Remote HID interfaces and feeds their arrival /
/// removal to `DeviceLifecycle` (WandCore), which groups them into physical devices (NEW-01),
/// drops deliveries from a stopped session (NEW-02) and drives the staggered seize (NEW-03).
/// Main thread only: the manager is scheduled on the main run loop and every callback is
/// handled synchronously there — no processing queue whose tasks could outlive `stopDetection`.
class RemoteDetector {
    private var manager: IOHIDManager?
    private let lifecycle: DeviceLifecycle
    /// Matched HID interfaces by IORegistry entry ID (main thread only). The input handler
    /// resolves seize requests through it and keeps its own reference to what it opens.
    private var interfaces: [UInt64: IOHIDDevice] = [:]
    /// Registry entry IDs of HID interfaces already probed (main thread only; log dedup only).
    private var probedEntryIDs: Set<UInt64> = []
    
    private let appleVendorID: Int = 0x004C
    
    // Known Siri Remote / Apple TV Remote product IDs: AppleRemoteModel.knownProductIDs (WandCore)

    init(lifecycle: DeviceLifecycle) {
        self.lifecycle = lifecycle
    }

    /// The matched interface with this registry entry ID, if it is still present.
    func hidDevice(for interface: UInt64) -> IOHIDDevice? { interfaces[interface] }
    
    func startDetection() {
        rmDebug(String(format: "🛰 starting HID detection (vendor=0x%X)", appleVendorID))
        let generation = lifecycle.start()
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let manager = manager else {
            rmDebug("⚠️ IOHIDManagerCreate returned nil")
            return
        }

        // Only match Consumer (buttons) and Digitizer (touch) pages.
        // Generic Desktop (0x01) and Apple Vendor (0xFF00) are intentionally
        // excluded — they share HID protocols with Bluetooth mice/keyboards
        // and IOHIDManagerOpen can interfere with those peripherals.
        let matchingDicts: [[String: Any]] = [
            [kIOHIDVendorIDKey: appleVendorID, kIOHIDPrimaryUsagePageKey: 0x0C],   // Consumer Page (buttons)
            [kIOHIDVendorIDKey: appleVendorID, kIOHIDPrimaryUsagePageKey: 0x0D],   // Digitizer / Game Controls (touch)
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matchingDicts as CFArray)

        IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceAddedCallback, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerRegisterDeviceRemovalCallback(manager, deviceRemovedCallback, Unmanaged.passUnretained(self).toOpaque())

        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            rmDebug(String(format: "⚠️ IOHIDManagerOpen failed (IOReturn=0x%X)", openResult))
            return
        }
        rmDebug("🛰 IOHIDManagerOpen success")

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        // Stamped with this session's generation: if detection stops (or restarts) within the
        // 0.5s, the enumeration is dropped instead of reconnecting remotes (NEW-02).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.enumerateAllDevices(generation: generation)
        }
    }
    
    /// Synchronous: every remote is reported disconnected (and its interfaces closed) before
    /// this returns; callbacks and enumerations of the stopped session are dropped afterwards.
    func stopDetection() {
        if let manager = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = nil
        }
        lifecycle.stop()
        interfaces.removeAll()
        probedEntryIDs.removeAll()
    }
    
    private func enumerateAllDevices(generation: Int) {
        guard lifecycle.registry.isCurrent(generation) else {
            rmDebug("🛰 enumeration of a stopped detection session dropped (NEW-02)")
            return
        }
        guard let manager = manager,
              let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            rmDebug("🛰 IOHIDManagerCopyDevices returned nil/empty (TCC block or matching mismatch)")
            return
        }
        rmDebug("🛰 enumeration found \(deviceSet.count) HID device(s) matching filter")
        for device in deviceSet {
            let v = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? -1
            let p = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? -1
            let n = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
            let pup = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? -1
            let pu  = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? Int ?? -1
            let matched = isSiriRemote(device)
            rmDebug(String(format: "🛰 candidate vendor=0x%X product=0x%X usagePage=0x%X usage=0x%X name=%@ matched=%@",
                           v, p, pup, pu, n, matched ? "YES" : "NO"))
            if matched {
                // Interfaces the matching callback already reported are ignored by the registry.
                handleDeviceAdded(device, generation: generation)
            }
        }
    }
    
    private func isSiriRemote(_ device: IOHIDDevice) -> Bool {
        guard let vendorID = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int,
              vendorID == appleVendorID else { return false }
        
        if let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int,
           AppleRemoteModel.knownProductIDs.contains(productID) {
            return true
        }
        
        if let productName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String {
            let name = productName.lowercased()
            return name.contains("remote") || name.contains("siri") || name.contains("apple tv")
        }
        
        return false
    }
    
    /// IOHIDManager matching callback / enumeration (main thread). `generation`: the session
    /// the delivery belongs to — the live one for callbacks, the captured one for enumeration.
    func handleDeviceAdded(_ device: IOHIDDevice, generation: Int? = nil) {
        let generation = generation ?? lifecycle.generation
        guard isSiriRemote(device), lifecycle.registry.isCurrent(generation) else { return }
        probeHIDDevice(device)

        let interface = hidInterfaceID(of: device)
        interfaces[interface] = device
        func prop<T>(_ key: String) -> T? { IOHIDDeviceGetProperty(device, key as CFString) as? T }
        let info = DeviceInterfaceInfo(
            interfaceID: interface,
            vendorID: prop(kIOHIDVendorIDKey) ?? 0,
            productID: prop(kIOHIDProductIDKey) ?? 0,
            productName: prop(kIOHIDProductKey),
            locationID: prop(kIOHIDLocationIDKey),
            serialNumber: prop(kIOHIDSerialNumberKey),
            physicalDeviceUniqueID: prop(kIOHIDPhysicalDeviceUniqueIDKey)
        )
        lifecycle.interfaceAdded(info, generation: generation)
    }
    
    /// IOHIDManager removal callback (main thread). One interface going away disconnects the
    /// remote only if it was that remote's last interface (DeviceRegistry).
    func handleDeviceRemoved(_ device: IOHIDDevice) {
        guard isSiriRemote(device) else { return }
        let interface = interfaces.first(where: { $0.value == device })?.key ?? hidInterfaceID(of: device)
        probedEntryIDs.remove(interface)
        lifecycle.interfaceRemoved(interface, generation: lifecycle.generation)
        interfaces[interface] = nil
    }
}

/// IORegistry entry ID of a HID interface — stable while it exists, and the same ID the
/// NEW-01 probe lines log. Falls back to the object address if the registry lookup fails.
func hidInterfaceID(of device: IOHIDDevice) -> UInt64 {
    var entryID: UInt64 = 0
    let service = IOHIDDeviceGetService(device)
    if service != IO_OBJECT_NULL, IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS {
        return entryID
    }
    return UInt64(UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()))
}

// MARK: - Hardware probe (log only; FEAT-07 battery, NEW-01 device grouping)

extension RemoteDetector {
    fileprivate static func registryEntryID(of device: IOHIDDevice) -> UInt64? {
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return nil }
        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &entryID) == KERN_SUCCESS else { return nil }
        return entryID
    }

    /// Log the identity / grouping / battery properties of one HID interface, once per
    /// interface per connection. Pure reads — never opens or modifies the device.
    fileprivate func probeHIDDevice(_ device: IOHIDDevice) {
        let entryID = Self.registryEntryID(of: device)
        if let entryID = entryID {
            guard !probedEntryIDs.contains(entryID) else { return }
            probedEntryIDs.insert(entryID)
        }

        func prop(_ key: String) -> String {
            guard let value = IOHIDDeviceGetProperty(device, key as CFString) else { return "nil" }
            if let n = value as? NSNumber, CFGetTypeID(value) == CFNumberGetTypeID() {
                return "\(n) (0x\(String(n.int64Value, radix: 16, uppercase: true)))"
            }
            return "\(value)"
        }
        let keys = [kIOHIDProductKey, kIOHIDVendorIDKey, kIOHIDProductIDKey, kIOHIDLocationIDKey,
                    kIOHIDSerialNumberKey, kIOHIDTransportKey,
                    kIOHIDPrimaryUsagePageKey, kIOHIDPrimaryUsageKey,
                    "BatteryPercent", kIOHIDUniqueIDKey, kIOHIDPhysicalDeviceUniqueIDKey]
        let props = keys.map { "\($0)=\(prop($0))" }.joined(separator: " ")
        rmProbe("HID connect entryID=\(entryID.map { String(format: "0x%llX", $0) } ?? "nil") \(props)")

        // Battery info usually lives on an ancestor (the Bluetooth device node), not on the
        // HID interface itself: walk up the service plane and report every key with "battery".
        let service = IOHIDDeviceGetService(device)
        guard service != IO_OBJECT_NULL else { return }
        if let found = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "BatteryPercent" as CFString,
                                                      kCFAllocatorDefault,
                                                      IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) {
            rmProbe("HID battery search BatteryPercent=\(found)")
        } else {
            rmProbe("HID battery search BatteryPercent=nil")
        }
        var entry = service
        IOObjectRetain(entry)
        for depth in 0..<12 {
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &name)
            var unmanaged: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = unmanaged?.takeRetainedValue() as? [String: Any] {
                let battery = dict.filter { $0.key.range(of: "battery", options: .caseInsensitive) != nil }
                if !battery.isEmpty {
                    let desc = battery.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
                    rmProbe("HID battery depth=\(depth) node=\(String(cString: name)) \(desc)")
                }
            }
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard kr == KERN_SUCCESS, parent != IO_OBJECT_NULL else { return }
            entry = parent
        }
        IOObjectRelease(entry)
    }
}

// C callbacks
private func deviceAddedCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context = context else { return }
    let detector = Unmanaged<RemoteDetector>.fromOpaque(context).takeUnretainedValue()
    detector.handleDeviceAdded(device)
}

private func deviceRemovedCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, device: IOHIDDevice) {
    guard let context = context else { return }
    let detector = Unmanaged<RemoteDetector>.fromOpaque(context).takeUnretainedValue()
    detector.handleDeviceRemoved(device)
}
