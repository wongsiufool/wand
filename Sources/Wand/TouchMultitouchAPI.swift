//
//  TouchMultitouchAPI.swift
//  Wand
//
//  MultitouchSupport entry points resolved at run time (NEW-26)
//

import Foundation
import Darwin
import CMultitouchSupport

/// Every MultitouchSupport function Wand calls, looked up with dlsym instead of linked
/// directly. The framework is private: a symbol missing on some macOS version must neither
/// stop the app from launching (a hard reference fails at load time) nor crash it (calling a
/// missing weak_import symbol jumps to NULL, as `MTDeviceIsBuiltIn` used to). A missing
/// optional function degrades to "unknown"; a missing core function turns touch off, logged.
enum MTAPI {
    typealias CreateListFn = @convention(c) () -> UnsafeRawPointer?
    typealias DeviceStatusFn = @convention(c) (UnsafeRawPointer) -> OSStatus
    typealias StartFn = @convention(c) (UnsafeRawPointer, Int32) -> OSStatus
    typealias BoolFn = @convention(c) (UnsafeRawPointer) -> Bool
    typealias IntOutFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>) -> OSStatus
    typealias DimsFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> OSStatus
    typealias IDFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt64>) -> OSStatus
    typealias RegisterFn = @convention(c) (UnsafeRawPointer, MTFrameCallbackRefconFunction, UnsafeMutableRawPointer?) -> Void
    typealias UnregisterFn = @convention(c) (UnsafeRawPointer, MTFrameCallbackRefconFunction) -> Void

    private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)

    private static func sym<T>(_ name: String, as _: T.Type) -> T? {
        let p = handle.flatMap { dlsym($0, name) } ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)   // RTLD_DEFAULT
        return p.map { unsafeBitCast($0, to: T.self) }
    }

    // Core: without these there is no trackpad.
    static let createList = sym("MTDeviceCreateList", as: CreateListFn.self)
    static let start = sym("MTDeviceStart", as: StartFn.self)
    static let stop = sym("MTDeviceStop", as: DeviceStatusFn.self)
    static let registerCallback = sym("MTRegisterContactFrameCallbackWithRefcon", as: RegisterFn.self)
    static let unregisterCallback = sym("MTUnregisterContactFrameCallback", as: UnregisterFn.self)
    /// BUG-02 identity: without it no device can be matched to a remote, so touch stays off.
    static let getDeviceID = sym("MTDeviceGetDeviceID", as: IDFn.self)

    // Optional.
    static let isRunning = sym("MTDeviceIsRunning", as: BoolFn.self)
    static let isBuiltIn = sym("MTDeviceIsBuiltIn", as: BoolFn.self)
    static let isOpaqueSurface = sym("MTDeviceIsOpaqueSurface", as: BoolFn.self)
    static let getFamilyID = sym("MTDeviceGetFamilyID", as: IntOutFn.self)
    static let getDriverType = sym("MTDeviceGetDriverType", as: IntOutFn.self)
    static let getSensorSurfaceDimensions = sym("MTDeviceGetSensorSurfaceDimensions", as: DimsFn.self)

    /// Names of the core functions this system lacks (empty when touch can work).
    static var missingCore: [String] {
        var missing: [String] = []
        if createList == nil { missing.append("MTDeviceCreateList") }
        if start == nil { missing.append("MTDeviceStart") }
        if stop == nil { missing.append("MTDeviceStop") }
        if registerCallback == nil { missing.append("MTRegisterContactFrameCallbackWithRefcon") }
        if unregisterCallback == nil { missing.append("MTUnregisterContactFrameCallback") }
        if getDeviceID == nil { missing.append("MTDeviceGetDeviceID") }
        return missing
    }

    static func ref(_ device: MTDevice) -> UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())
    }

    /// The current device list (empty when unavailable).
    static func deviceList() -> [MTDevice] {
        guard let createList = createList, let raw = createList() else { return [] }
        let array = Unmanaged<CFArray>.fromOpaque(raw).takeRetainedValue()
        return array as [MTDevice]
    }

    static func deviceID(of device: MTDevice) -> UInt64? {
        guard let fn = getDeviceID else { return nil }
        var id: UInt64 = 0
        return fn(ref(device), &id) == 0 ? id : nil
    }

    /// nil when `MTDeviceIsRunning` is unavailable.
    static func isRunning(_ device: MTDevice) -> Bool? {
        isRunning.map { $0(ref(device)) }
    }

    /// Probe line for one device (BUG-02).
    static func describe(_ device: MTDevice) -> String {
        let r = ref(device)
        func bool(_ fn: BoolFn?) -> String { fn.map { $0(r) ? "true" : "false" } ?? "n/a" }
        func int(_ fn: IntOutFn?) -> String {
            guard let fn = fn else { return "n/a" }
            var v: Int32 = 0
            let st = fn(r, &v)
            return st == 0 ? "\(v)" : "err(\(st))"
        }
        var dims = "n/a"
        if let fn = getSensorSurfaceDimensions {
            var w: Int32 = 0, h: Int32 = 0
            let st = fn(r, &w, &h)
            dims = st == 0 ? "\(w)x\(h)" : "err(\(st))"
        }
        var deviceID = "n/a"
        if let fn = getDeviceID {
            var id: UInt64 = 0
            let st = fn(r, &id)
            deviceID = st == 0 ? String(format: "0x%llX", id) : "err(\(st))"
        }
        return "isBuiltIn=\(bool(isBuiltIn)) isOpaqueSurface=\(bool(isOpaqueSurface)) "
            + "familyID=\(int(getFamilyID)) driverType=\(int(getDriverType)) "
            + "sensorSurface=\(dims) deviceID=\(deviceID)"
    }
}
