//
//  RemoteInputHandler.swift
//  Wand
//
//  Processes HID input events from Siri Remote. Thin adapter: IOHIDValue → InputPipeline
//  (WandCore), pipeline outputs → cursor / mapped actions.
//

import IOKit
import IOKit.hid
import Foundation
import Carbon.HIToolbox
import AppKit
import WandCore

class RemoteInputHandler {
    private let cursorController: CursorController
    private weak var menuBarManager: MenuBarManager?
    /// Device lifecycle (WandCore): decides which interfaces to open / attach / close.
    private weak var lifecycle: DeviceLifecycle?
    /// Resolves an interface ID to the matched IOHIDDevice (RemoteDetector).
    private let resolveInterface: (UInt64) -> IOHIDDevice?

    /// Serial queue for the blocking IOHIDDeviceOpen calls. The 150ms stagger between seizes
    /// (seizing several interfaces of one Bluetooth peripheral at once can crash the BT HID
    /// stack) and every decision around it live in DeviceSeizeQueue (WandCore, main thread).
    private let seizeQueue = DispatchQueue(label: "com.wand.seize")
    /// Interfaces this handler opened and has not closed yet (main thread only).
    private var openInterfaces: [UInt64: IOHIDDevice] = [:]
    /// Interfaces with input callbacks registered, and the physical remote each belongs to.
    private var attachedDevices: [UInt64: DeviceID] = [:]

    /// Called with the button's storage key for every press the pipeline accepts (after the
    /// connect filter); the onboarding "buttons readable" check.
    var onButtonAccepted: ((String, DeviceID) -> Void)?

    /// Called on any button activity; use to trigger trackpad re-scan after remote wake.
    var onButtonActivity: (() -> Void)?

    /// Dedup (mirrored interfaces + media-key path), NEW-04 connect filter, double-click and
    /// select click/drag — shared with the media-key tap, owned by the app delegate.
    private let pipeline: InputPipeline

    init(cursorController: CursorController, menuBarManager: MenuBarManager, pipeline: InputPipeline,
         lifecycle: DeviceLifecycle, resolveInterface: @escaping (UInt64) -> IOHIDDevice?) {
        self.cursorController = cursorController
        self.menuBarManager = menuBarManager
        self.pipeline = pipeline
        self.lifecycle = lifecycle
        self.resolveInterface = resolveInterface
        wirePipelineOutputs()
    }

    deinit {
        // Releases a drag in progress (mouseUp). The outputs capture the cursor controller, not
        // self, so they still work while self is being torn down.
        pipeline.remoteDisconnected()
    }

    private func wirePipelineOutputs() {
        let cursor = cursorController
        pipeline.bindingLookup = { [weak manager = menuBarManager] button in
            let single = InputBinding(action: manager?.getMapping(for: button) ?? .none, storageKey: button,
                                      mode: manager?.triggerMode(for: .button(button)) ?? .tap)
            let doubleAction = manager?.getDoubleClickMapping(for: button) ?? .none
            let double = doubleAction == .none
                ? nil
                : InputBinding(action: doubleAction, storageKey: MappingTarget.doubleClick(button).storageKey,
                               mode: manager?.triggerMode(for: .doubleClick(button)) ?? .tap)
            return (single, double)
        }
        // FEAT-01: held (or repeated) from press to release.
        pipeline.onHoldBegin = { [weak manager = menuBarManager] binding, holder in
            rmTrace("🔘 hold begins: \(binding.storageKey) → \(binding.action.rawValue) (\(holder))")
            manager?.beginHold(binding.action, storageKey: binding.storageKey, holder: holder)
        }
        pipeline.onHoldEnd = { [weak manager = menuBarManager] holder in
            rmTrace("🔘 hold ends: \(holder)")
            manager?.endHold(holder)
        }
        pipeline.onPerform = { [weak manager = menuBarManager] binding in
            print("🔘 Button pressed: \(binding.storageKey) → \(binding.action.rawValue)")
            // Click goes through the shared cursor state so it stays consistent with the trackpad path.
            if binding.action == .leftClick {
                cursor.performClick()
                return
            }
            // storageKey is the MappingTarget.storageKey ("siri", "double:siri"), which is what
            // execute needs to resolve the data-backed actions.
            manager?.execute(binding.action, storageKey: binding.storageKey)
        }
        pipeline.onSelectDown = {
            cursor.isDragging = true
            rmTrace("🖱 Select pressed → mouseDown")
            cursor.mouseDown()
        }
        pipeline.onSelectUp = {
            cursor.isDragging = false
            rmTrace("🖱 Select released → mouseUp")
            cursor.mouseUp()
        }
        pipeline.onClickActiveChanged = { active in
            cursor.isClickActive = active
        }
    }
    
    // MARK: - Seize actions (from DeviceLifecycle, main thread)

    func perform(_ action: DeviceSeizeQueue.Action) {
        switch action {
        case let .open(interface, ticket):
            open(interface, ticket: ticket)
        case let .attach(interface, device, _):
            guard let hid = openInterfaces[interface] else { return }
            IOHIDDeviceRegisterInputValueCallback(hid, inputValueCallback, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(hid, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            attachedDevices[interface] = device
        case let .close(interface):
            guard let hid = openInterfaces.removeValue(forKey: interface) else { return }
            if attachedDevices.removeValue(forKey: interface) != nil {
                IOHIDDeviceRegisterInputValueCallback(hid, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(hid, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            }
            IOHIDDeviceClose(hid, IOOptionBits(kIOHIDOptionsTypeNone))
            rmDebug(String(format: "🔓 closed HID interface 0x%llX", interface))
        }
    }

    /// IOHIDDeviceOpen + seize off the main thread; the result goes back to the lifecycle on
    /// main, which attaches it — or closes it if its remote left meanwhile (NEW-03).
    private func open(_ interface: UInt64, ticket: Int) {
        guard let hid = resolveInterface(interface) else {
            DispatchQueue.main.async { [weak self] in self?.lifecycle?.openCompleted(ticket: ticket, success: false) }
            return
        }
        seizeQueue.async { [weak self] in
            let vendor = IOHIDDeviceGetProperty(hid, kIOHIDVendorIDKey as CFString) as? Int ?? 0
            let product = IOHIDDeviceGetProperty(hid, kIOHIDProductIDKey as CFString) as? Int ?? 0
            // Seize device to prevent system from handling events
            var opened = IOHIDDeviceOpen(hid, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) == kIOReturnSuccess
            if opened {
                rmDebug(String(format: "🔒 SEIZED HID device 0x%llX (vendor=0x%X product=0x%X)", interface, vendor, product))
            } else {
                rmDebug(String(format: "⚠️ FAILED to seize HID device 0x%llX — opening unseized", interface))
                opened = IOHIDDeviceOpen(hid, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess
            }
            DispatchQueue.main.async {
                guard let self = self, let lifecycle = self.lifecycle else {
                    if opened { IOHIDDeviceClose(hid, IOOptionBits(kIOHIDOptionsTypeNone)) }
                    return
                }
                if opened { self.openInterfaces[interface] = hid }
                lifecycle.openCompleted(ticket: ticket, success: opened)
            }
        }
    }

    func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        let identified = HIDButtonMap.buttonName(page: usagePage, usage: usage)
        rmTrace(String(format: "🎮 HID event: page=0x%X usage=0x%X value=%d → %@",
                       usagePage, usage, intValue, identified ?? "<unmapped>"))
        guard let buttonName = identified else {
            // BUG-09: unknown Apple vendor usages no longer count as the Siri button.
            if usagePage == 0xFF00 {
                rmProbe(String(format: "BUG-09 unknown Apple vendor usage 0x%X value=%d ignored", usage, intValue))
            }
            return
        }
        // Reports of an interface that is no longer attached (closed after its remote left)
        // must not open a press.
        let interface = hidInterfaceID(of: IOHIDElementGetDevice(element))
        guard let device = attachedDevices[interface] else { return }

        onButtonActivity?()

        // Each (interface, element) is its own source: the pipeline collapses the remote's
        // mirrored reports into one logical press per physical remote (NEW-06, NEW-01).
        let source = InputSource.hid(interface: interface, usagePage: usagePage, usage: usage)
        let disposition = pipeline.handleHID(source: source, button: buttonName,
                                             phase: intValue == 1 ? .down : .up, device: device,
                                             time: EventClock.time(ofTicks: IOHIDValueGetTimeStamp(value)))
        if disposition == .logicalDown {
            lifecycle?.noteActivity(device)
            onButtonAccepted?(buttonName, device)
        }

    }
}

// C callback
private func inputValueCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard let context = context else { return }
    Unmanaged<RemoteInputHandler>.fromOpaque(context).takeUnretainedValue().handleInputValue(value)
}

/// Event timestamps (mach ticks) on the pipeline's clock (`SystemClock`), CX-10 / ARCH-07.
enum EventClock {
    /// nil when the stamp is unusable (the pipeline then uses the time of the callback).
    static func time(ofTicks ticks: UInt64) -> TimeInterval? {
        EventTimestampConverter.systemTime(ofTicks: ticks)
    }
}
