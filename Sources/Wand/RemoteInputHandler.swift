//
//  RemoteInputHandler.swift
//  Wand
//
//  Processes HID input events from Siri Remote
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
    
    // First press after connection: do not perform action (sound already played at connect).
    private var isFirstPressAfterConnection = false
    
    // Click/drag state
    private var isSelectPressed = false
    
    // Prevent double-processing with MediaKeyInterceptor
    static var lastProcessedButton: String?
    static var lastProcessedTime: UInt64 = 0

    /// Last observed pressed/released state per button. The Siri Remote mirrors each logical
    /// button across multiple HID interfaces (6 seized here), so every physical press/release
    /// fires the callback N times. This collapses dup events to a single state transition.
    private var buttonState: [String: Bool] = [:]
    private var pendingSingleClicks: [String: DispatchWorkItem] = [:]
    private let doubleClickInterval: TimeInterval = 0.32
    
    init(cursorController: CursorController, menuBarManager: MenuBarManager) {
        self.cursorController = cursorController
        self.menuBarManager = menuBarManager
    }

    deinit {
        releaseSelectIfNeeded(reason: "handler deinit")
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
            releaseSelectIfNeeded(reason: "device removed")
            buttonState.removeAll()
            // A single click parked awaiting double-click resolution must not fire after
            // the remote is gone.
            for (_, work) in pendingSingleClicks { work.cancel() }
            pendingSingleClicks.removeAll()
            for d in devices {
                IOHIDDeviceRegisterInputValueCallback(d, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(d, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
                IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            devices.removeAll()
            isFirstPressAfterConnection = false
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

    /// Register callbacks for an opened interface (main thread). The first-press guard is armed
    /// only for the FIRST interface of a connection — the remote mirrors buttons across ~6
    /// interfaces seized 150ms apart, and re-arming on each one would swallow a real keypress
    /// made up to ~1s after connect.
    private func attachSeizedDevice(_ device: IOHIDDevice) {
        IOHIDDeviceRegisterInputValueCallback(device, inputValueCallback, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let isFirstInterface = devices.isEmpty
        devices.append(device)
        if isFirstInterface { isFirstPressAfterConnection = true }
    }

    private func releaseSelectIfNeeded(reason: String) {
        guard isSelectPressed else { return }
        rmDebug("🖱 Select release fallback (\(reason))")
        isSelectPressed = false
        cursorController.isDragging = false
        cursorController.isClickActive = false
        cursorController.mouseUp()
    }
    
    func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let intValue = IOHIDValueGetIntegerValue(value)

        let identified = identifyButton(page: usagePage, usage: usage)
        rmDebug(String(format: "🎮 HID event: page=0x%X usage=0x%X value=%d → %@",
                       usagePage, usage, intValue, identified ?? "<unmapped>"))
        guard let buttonName = identified else { return }

        onButtonActivity?()

        // Collapse mirrored-interface duplicates: only proceed on a real state transition.
        let isPressed = (intValue == 1)
        if buttonState[buttonName] == isPressed {
            return
        }
        buttonState[buttonName] = isPressed

        // Volume keys on the Siri Remote also travel over BT AVRCP absolute-volume, which
        // coreaudiod honors below cghidEventTap. Arm the revert guard on every press so the
        // CoreAudio listener snaps the level back to the pre-press value.
        if isPressed && (buttonName == "volumeUp" || buttonName == "volumeDown") {
            VolumeRevertGuard.shared.armFromRemoteButton()
        }

        // First key-down after connection: skip so the connect handshake doesn't fire an action.
        if intValue == 1 && isFirstPressAfterConnection {
            isFirstPressAfterConnection = false
            rmProbe(String(format: "NEW-04 swallowed first press after connect: button=%@ page=0x%X usage=0x%X",
                           buttonName, usagePage, usage))
            return
        }

        // Select is the trackpad click — handled separately for click/drag semantics.
        if buttonName == "select" {
            handleSelectButton(pressed: intValue == 1)
            return
        }

        let pressed = (intValue == 1)

        // Debounce only on press — actions fire on press, release does nothing.
        if pressed {
            RemoteInputHandler.lastProcessedButton = buttonName
            RemoteInputHandler.lastProcessedTime = mach_absolute_time()
        }

        let action = menuBarManager?.getMapping(for: buttonName) ?? RemoteAction.none
        if pressed {
            print("🔘 Button pressed: \(buttonName) → \(action.rawValue)")
        }
        executeAction(action, button: buttonName, pressed: pressed)
    }
    
    private func handleSelectButton(pressed: Bool) {
        if pressed && !isSelectPressed {
            isSelectPressed = true
            cursorController.isClickActive = true
            cursorController.isDragging = true
            rmDebug("🖱 Select pressed → mouseDown")
            cursorController.mouseDown()
        } else if !pressed && isSelectPressed {
            isSelectPressed = false
            cursorController.isDragging = false
            rmDebug("🖱 Select released → mouseUp")
            cursorController.mouseUp()
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.cursorController.isClickActive = false
            }
        }
    }

    // MARK: - Button Identification
    
    private func identifyButton(page: UInt32, usage: UInt32) -> String? {
        HIDButtonMap.buttonName(page: page, usage: usage)
    }
    
    // MARK: - Action Execution
    
    private func executeAction(_ action: RemoteAction, button: String, pressed: Bool, bypassDouble: Bool = false) {
        if !bypassDouble, pressed,
           let manager = menuBarManager,
           manager.getDoubleClickMapping(for: button) != .none {
            if let pending = pendingSingleClicks.removeValue(forKey: button) {
                pending.cancel()
                let doubleAction = manager.getDoubleClickMapping(for: button)
                executeAction(doubleAction, button: "double:\(button)", pressed: true, bypassDouble: true)
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingSingleClicks.removeValue(forKey: button)
                self.executeAction(action, button: button, pressed: true, bypassDouble: true)
            }
            pendingSingleClicks[button] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleClickInterval, execute: work)
            return
        }
        // Every action is a single tap now, fired on press only.
        guard pressed else { return }
        // Click goes through the shared cursor state so it stays consistent with the trackpad path.
        if action == .leftClick {
            cursorController.performClick()
            return
        }
        // `button` is already the MappingTarget.storageKey ("siri", "double:siri"), which is
        // what execute needs to resolve the data-backed actions.
        menuBarManager?.execute(action, storageKey: button)
    }
}

// C callback
private func inputValueCallback(context: UnsafeMutableRawPointer?, result: IOReturn, sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
    guard let context = context else { return }
    Unmanaged<RemoteInputHandler>.fromOpaque(context).takeUnretainedValue().handleInputValue(value)
}
