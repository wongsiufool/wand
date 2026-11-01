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
    private var devices: [IOHIDDevice] = []

    /// Serial queue to stagger HID device seizes. Seizing multiple interfaces of the
    /// same Bluetooth peripheral in rapid succession can crash the BT HID stack.
    private let seizeQueue = DispatchQueue(label: "com.wand.seize")
    /// Devices waiting to be seized, protected by seizeQueue (serial).
    private var pendingDevices: [IOHIDDevice] = []
    private var seizeTimerActive = false
    /// Bumped on each disconnect (on seizeQueue). Delayed seizes capture it at dispatch and
    /// abort if it changed — a disconnect mid-delay must not resurrect the interface.
    private var connectionGeneration = 0

    /// Called on any button activity; use to trigger trackpad re-scan after remote wake.
    var onButtonActivity: (() -> Void)?

    /// Dedup (mirrored interfaces + media-key path), NEW-04 connect filter, double-click and
    /// select click/drag — shared with the media-key tap, owned by the app delegate.
    private let pipeline: InputPipeline

    init(cursorController: CursorController, menuBarManager: MenuBarManager, pipeline: InputPipeline) {
        self.cursorController = cursorController
        self.menuBarManager = menuBarManager
        self.pipeline = pipeline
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
            let single = InputBinding(action: manager?.getMapping(for: button) ?? .none, storageKey: button)
            let doubleAction = manager?.getDoubleClickMapping(for: button) ?? .none
            let double = doubleAction == .none
                ? nil
                : InputBinding(action: doubleAction, storageKey: MappingTarget.doubleClick(button).storageKey)
            return (single, double)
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
            rmDebug("🖱 Select pressed → mouseDown")
            cursor.mouseDown()
        }
        pipeline.onSelectUp = {
            cursor.isDragging = false
            rmDebug("🖱 Select released → mouseUp")
            cursor.mouseUp()
        }
        pipeline.onClickActiveChanged = { active in
            cursor.isClickActive = active
        }
    }
    
    func setRemoteDevice(_ device: IOHIDDevice?) {
        guard let device = device else {
            // Cancel pending seizes and drain queue. Bumping the generation also invalidates
            // any seize already dispatched into its 150ms delay — it re-checks on wake.
            seizeQueue.async { [weak self] in
                guard let self = self else { return }
                self.connectionGeneration += 1
                self.pendingDevices.removeAll()
                self.seizeTimerActive = false
            }
            // Held buttons get a synthesized up (a drag is released), parked double-click singles
            // are dropped, held media-key events are handed back to the system.
            pipeline.remoteDisconnected()
            // The synthesized ups above don't reach the volume guard; release its held keys too.
            VolumeRevertGuard.shared.disarm()
            for d in devices {
                IOHIDDeviceRegisterInputValueCallback(d, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
                IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            devices.removeAll()
            return
        }

        guard !devices.contains(where: { $0 == device }) else { return }

        // Stagger seizing: multiple HID interfaces from the same Bluetooth peripheral
        // arrive in rapid succession. Seizing them all synchronously can overwhelm the
        // macOS Bluetooth HID stack and crash the controller. Queue each seize with a
        // 150ms gap so the stack has time to settle between each one.
        seizeQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingDevices.append(device)
            if !self.seizeTimerActive {
                self.seizeTimerActive = true
                self.drainNext()
            }
        }
    }

    /// Pick the next device from the pending queue and seize it with a 150ms delay.
    /// The captured generation invalidates the delayed seize if a disconnect happened while
    /// it was waiting — otherwise it would seize an interface the UI already considers gone.
    private func drainNext() {
        guard !pendingDevices.isEmpty else {
            seizeTimerActive = false
            return
        }
        let device = pendingDevices.removeFirst()
        let gen = connectionGeneration
        seizeQueue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self = self else { return }
            if self.connectionGeneration == gen {
                self.seizeDeviceNow(device)
            }
            self.drainNext()
        }
    }

    /// Actually perform the IOHIDDeviceOpen+seize (called from the seize queue).
    private func seizeDeviceNow(_ device: IOHIDDevice) {
        let vendor = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0

        // Seize device to prevent system from handling events
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))

        if openResult == kIOReturnSuccess {
            rmDebug(String(format: "🔒 SEIZED HID device (vendor=0x%X product=0x%X)",
                          vendor, product))
            DispatchQueue.main.async { [weak self] in
                self?.attachSeizedDevice(device)
            }
        } else {
            rmDebug(String(format: "⚠️ FAILED to seize HID device (IOReturn=0x%X) — opening unseized", openResult))
            if IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
                DispatchQueue.main.async { [weak self] in
                    self?.attachSeizedDevice(device)
                }
            }
        }
    }

    /// Register callbacks for an opened interface (main thread). The connection (and with it the
    /// NEW-04 first-press filter) starts only at the FIRST interface — the remote mirrors buttons
    /// across ~6 interfaces seized 150ms apart, and re-arming on each one would swallow a real
    /// keypress made up to ~1s after connect.
    private func attachSeizedDevice(_ device: IOHIDDevice) {
        IOHIDDeviceRegisterInputValueCallback(device, inputValueCallback, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let isFirstInterface = devices.isEmpty
        devices.append(device)
        if isFirstInterface { pipeline.connectionStarted() }
    }

    func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        let identified = HIDButtonMap.buttonName(page: usagePage, usage: usage)
        rmDebug(String(format: "🎮 HID event: page=0x%X usage=0x%X value=%d → %@",
                       usagePage, usage, intValue, identified ?? "<unmapped>"))
        guard let buttonName = identified else { return }

        onButtonActivity?()

        // Each (interface, element) is its own source: the pipeline collapses the remote's
        // mirrored reports into one logical press (NEW-06) and acts on it.
        let source = InputSource.hid(interface: Self.interfaceID(of: element), usagePage: usagePage, usage: usage)
        let disposition = pipeline.handleHID(source: source, button: buttonName, phase: intValue == 1 ? .down : .up)

        // Volume keys on the Siri Remote also travel over BT AVRCP absolute-volume, which
        // coreaudiod honors below cghidEventTap. The revert guard stays armed while the key is
        // held (NEW-10) so the CoreAudio listener snaps the level back to the pre-press value.
        if buttonName == "volumeUp" || buttonName == "volumeDown" {
            let direction: VolumeDirection = buttonName == "volumeUp" ? .up : .down
            if disposition == .logicalDown { VolumeRevertGuard.shared.remoteButtonPressed(direction) }
            if disposition == .logicalUp { VolumeRevertGuard.shared.remoteButtonReleased(direction) }
        }
    }

    /// IORegistry entry ID of the interface an element belongs to — stable while it is open,
    /// and the same ID the NEW-01 probe lines log.
    private static func interfaceID(of element: IOHIDElement) -> UInt64 {
        let device = IOHIDElementGetDevice(element)
        var entryID: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &entryID) == KERN_SUCCESS {
            return entryID
        }
        return UInt64(UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()))
    }
}

// C callback
private func inputValueCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard let context = context else { return }
    Unmanaged<RemoteInputHandler>.fromOpaque(context).takeUnretainedValue().handleInputValue(value)
}
