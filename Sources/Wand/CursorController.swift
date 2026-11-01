//
//  CursorController.swift
//  Wand
//
//  Controls cursor movement and clicking using CGEvent
//

import CoreGraphics
import CoreFoundation
import Foundation
import AppKit
import WandCore

/// Cursor moves, scrolls and the single click implementation (BUG-07): the physical select
/// key, trackpad taps and mapped clicks all come here. Main thread only; the events themselves
/// are posted on the action executor's queue so they stay ordered with key actions (ARCH-05).
class CursorController {
    private let sensitivity: CGFloat = 2.0
    private let acceleration: CGFloat = 1.2
    private let remotePositionCacheInterval: TimeInterval = 0.15
    private let mouseEventSource: CGEventSource? = {
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        return source
    }()
    private var lastPostedCursorPosition: CGPoint?
    private var lastPostedCursorPositionTime: Date = .distantPast
    private let executor: ActionExecutor
    private let clock = SystemClock()
    /// Click count run across clicks and select presses (BUG-07).
    private var clickCounter = ActionClickCounter()
    /// Click count of the select press in progress, carried by its drags and its up.
    private var heldClickCount = 1
    /// Whether the cursor moved while the select key was held (a drag ends the click run).
    private var movedWhileHeld = false

    var isDragging: Bool = false
    var isClickActive: Bool = false
    
    init(executor: ActionExecutor) {
        self.executor = executor
    }

    // MARK: - Helper Functions
    
    /// Active display bounds in the same global display coordinate space used by CGEvent.
    private func activeDisplayBounds() -> [CGRect] {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        let result = displays.withUnsafeMutableBufferPointer { buffer in
            CGGetActiveDisplayList(UInt32(buffer.count), buffer.baseAddress, &displayCount)
        }
        guard result == .success else { return [] }
        return displays.prefix(Int(displayCount)).map { CGDisplayBounds($0) }
    }

    private func boundsContaining(_ point: CGPoint, in bounds: [CGRect]) -> CGRect? {
        bounds.first { frame in
            point.x >= frame.minX &&
            point.x < frame.maxX &&
            point.y >= frame.minY &&
            point.y < frame.maxY
        }
    }

    private func clamp(_ point: CGPoint, to frame: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, frame.minX), frame.maxX - 1),
            y: min(max(point.y, frame.minY), frame.maxY - 1)
        )
    }

    private func currentCursorPosition() -> CGPoint {
        let real = CGEvent(source: nil)?.location

        // The cache smooths our own event stream, but the user may have moved the cursor with
        // the built-in trackpad/mouse since we last posted — if the real cursor has drifted
        // away from what we posted, the cache is stale and must be dropped, or the next remote
        // move would yank the cursor back to the old spot.
        if let cached = lastPostedCursorPosition,
           Date().timeIntervalSince(lastPostedCursorPositionTime) < remotePositionCacheInterval {
            if let real = real, hypot(real.x - cached.x, real.y - cached.y) > 8 {
                return real
            }
            return cached
        }

        if let real = real {
            return real
        }

        // Last-resort Cocoa→Quartz flip. Quartz's origin is anchored to the PRIMARY display
        // (screens.first), not NSScreen.main (the key window's screen).
        let nsLocation = NSEvent.mouseLocation
        if let primary = NSScreen.screens.first {
            return CGPoint(x: nsLocation.x, y: primary.frame.height - nsLocation.y)
        }
        return CGPoint(x: nsLocation.x, y: nsLocation.y)
    }
    
    // MARK: - Cursor Movement
    
    // Returns true if cursor is at an edge of the current screen and would be clamped
    @discardableResult
    func moveCursor(deltaX: CGFloat, deltaY: CGFloat) -> (clampedX: Bool, clampedY: Bool) {
        let scaledDeltaX = deltaX * sensitivity * (abs(deltaX) > 5 ? acceleration : 1.0)
        let scaledDeltaY = deltaY * sensitivity * (abs(deltaY) > 5 ? acceleration : 1.0)

        let beforePosition = currentCursorPosition()
        
        let displays = activeDisplayBounds()
        let currentBounds = boundsContaining(beforePosition, in: displays)
        
        let rawTargetPosition = CGPoint(
            x: beforePosition.x + scaledDeltaX,
            y: beforePosition.y + scaledDeltaY
        )
        
        let targetPosition: CGPoint
        if boundsContaining(rawTargetPosition, in: displays) != nil {
            targetPosition = rawTargetPosition
        } else if let currentBounds = currentBounds {
            targetPosition = clamp(rawTargetPosition, to: currentBounds)
        } else {
            targetPosition = rawTargetPosition
        }

        let clampedX = abs(targetPosition.x - rawTargetPosition.x) > 0.001
        let clampedY = abs(targetPosition.y - rawTargetPosition.y) > 0.001
        
        let eventType: CGEventType = isDragging ? .leftMouseDragged : .mouseMoved
        guard let event = CGEvent(mouseEventSource: mouseEventSource, mouseType: eventType, mouseCursorPosition: targetPosition, mouseButton: .left) else {
            return (clampedX, clampedY)
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(scaledDeltaX.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(scaledDeltaY.rounded()))
        if isDragging {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(heldClickCount))
            movedWhileHeld = true
        }
        executor.post(prepared: [event])
        lastPostedCursorPosition = targetPosition
        lastPostedCursorPositionTime = Date()

        return (clampedX, clampedY)
    }
    
    // MARK: - Clicks (BUG-07)

    /// The click count for a press here and now: continues a double / triple click within the
    /// system double-click interval and a few points of the previous press.
    private func registerPress(_ button: ActionMouseButton, at position: CGPoint) -> Int {
        clickCounter.press(button, x: Double(position.x), y: Double(position.y),
                           at: clock.now, interval: NSEvent.doubleClickInterval)
    }

    /// A complete click (trackpad tap, mapped "left / right click").
    func performClick(_ button: ActionMouseButton = .left) {
        let position = currentCursorPosition()
        let count = registerPress(button, at: position)
        executor.post(ActionSequence.click(button, count: count), at: position)
    }

    /// Select key pressed: button down, counted like a click so a quick double press is a
    /// double click.
    func mouseDown() {
        let position = currentCursorPosition()
        heldClickCount = registerPress(.left, at: position)
        movedWhileHeld = false
        executor.post([.mouse(button: .left, down: true, clickCount: heldClickCount)], at: position)
    }

    /// Select key released. A press that dragged ends the click run.
    func mouseUp() {
        executor.post([.mouse(button: .left, down: false, clickCount: heldClickCount)], at: currentCursorPosition())
        if movedWhileHeld { clickCounter.reset() }
        movedWhileHeld = false
    }

    func scroll(deltaX: Int32, deltaY: Int32) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY, wheel2: deltaX, wheel3: 0) else {
            return
        }
        executor.post(prepared: [event])
    }
}
