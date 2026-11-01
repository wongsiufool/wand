import XCTest
import WandCore

/// NEW-03: staggered seize with a single drain chain, no duplicate requests, and no
/// registration of an interface whose remote left while it was being opened.
final class DeviceSeizeQueueTests: XCTestCase {
    private let a = DeviceID("loc:0xA")
    private let b = DeviceID("loc:0xB")

    private final class Rig {
        let clock = ManualClock()
        let scheduler: InputManualScheduler
        let queue: DeviceSeizeQueue
        private(set) var actions: [DeviceSeizeQueue.Action] = []
        private(set) var openTimes: [TimeInterval] = []

        init() {
            scheduler = InputManualScheduler(clock: clock)
            queue = DeviceSeizeQueue(spacing: 0.15, scheduler: scheduler)
            queue.perform = { [unowned self] action in
                if case .open = action { self.openTimes.append(self.clock.now) }
                self.actions.append(action)
            }
        }

        var lastOpenTicket: Int? {
            for action in actions.reversed() { if case let .open(_, ticket) = action { return ticket } }
            return nil
        }

        func at(_ t: TimeInterval) { scheduler.advance(to: t) }

        /// Advance to `t`, completing each open as soon as it is issued.
        func drain(to t: TimeInterval) {
            while clock.now < t - 1e-9 {
                let before = actions.count
                at(min(t, clock.now + 0.01))
                if actions.count > before, case let .open(_, ticket)? = actions.last {
                    queue.openCompleted(ticket: ticket, success: true)
                }
            }
        }
    }

    func testInterfacesAreOpenedOneAtATimeSpacingApart() {
        let rig = Rig()
        for iface: UInt64 in [1, 2, 3] { rig.queue.enqueue(interface: iface, device: a) }
        rig.drain(to: 1)
        XCTAssertEqual(rig.actions, [
            .open(interface: 1, ticket: 1), .attach(interface: 1, device: a, firstOfDevice: true),
            .open(interface: 2, ticket: 2), .attach(interface: 2, device: a, firstOfDevice: false),
            .open(interface: 3, ticket: 3), .attach(interface: 3, device: a, firstOfDevice: false),
        ])
        XCTAssertEqual(rig.openTimes.count, 3)
        zip(rig.openTimes, rig.openTimes.dropFirst()).forEach { XCTAssertGreaterThanOrEqual($1 - $0, 0.15 - 1e-9) }
        XCTAssertTrue(rig.queue.isIdle)
    }

    /// The next slot waits for the previous open to report back (the open runs off-main).
    func testNextSlotWaitsForTheOpenInFlight() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.queue.enqueue(interface: 2, device: a)
        rig.at(1.0)                                         // open 1 never reports back meanwhile
        XCTAssertEqual(rig.actions, [.open(interface: 1, ticket: 1)])
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.at(1.149)
        XCTAssertEqual(rig.actions.count, 2)
        rig.at(1.15)
        XCTAssertEqual(rig.actions.last, .open(interface: 2, ticket: 2))
    }

    // MARK: Opened, then the remote left before attach

    func testOpenCompletingAfterDisconnectIsClosedNotAttached() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.at(0.15)
        XCTAssertEqual(rig.actions, [.open(interface: 1, ticket: 1)])
        rig.queue.deviceDisconnected(a)                     // remote gone while IOHIDDeviceOpen runs
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.at(1)
        XCTAssertEqual(rig.actions, [.open(interface: 1, ticket: 1), .close(interface: 1)])
        XCTAssertEqual(rig.queue.attachedInterfaces, [])
    }

    func testOpenCompletingAfterInterfaceRemovalIsClosed() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.at(0.15)
        rig.queue.interfaceRemoved(1)
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.at(1)
        XCTAssertEqual(rig.actions.last, .close(interface: 1))
        XCTAssertEqual(rig.queue.attachedInterfaces, [])
    }

    func testFailedOpenAfterDisconnectNeedsNoClose() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.at(0.15)
        rig.queue.deviceDisconnected(a)
        rig.queue.openCompleted(ticket: 1, success: false)
        rig.at(1)
        XCTAssertEqual(rig.actions, [.open(interface: 1, ticket: 1)])
    }

    /// Only the disconnected remote's in-flight open is voided.
    func testDisconnectOfAnotherRemoteDoesNotVoidAnOpen() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.at(0.15)
        rig.queue.deviceDisconnected(b)
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.at(1)
        XCTAssertEqual(rig.actions.last, .attach(interface: 1, device: a, firstOfDevice: true))
    }

    // MARK: Duplicates

    func testDuplicateRequestsAreIgnoredWhilePendingOpeningOrAttached() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.queue.enqueue(interface: 1, device: a)          // pending
        rig.queue.enqueue(interface: 2, device: a)
        rig.queue.enqueue(interface: 2, device: a)
        rig.at(0.15)
        rig.queue.enqueue(interface: 1, device: a)          // opening
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.queue.enqueue(interface: 1, device: a)          // attached
        rig.drain(to: 2)
        XCTAssertEqual(rig.openTimes.count, 2)
        XCTAssertEqual(rig.queue.attachedInterfaces, [1, 2])
    }

    /// Re-requesting an interface whose voided open is still in flight queues a fresh open,
    /// which runs only after the stale one has been closed.
    func testReconnectWhileAVoidedOpenIsInFlight() {
        let rig = Rig()
        rig.queue.enqueue(interface: 1, device: a)
        rig.at(0.15)
        rig.queue.deviceDisconnected(a)
        rig.queue.enqueue(interface: 1, device: a)
        rig.queue.openCompleted(ticket: 1, success: true)
        rig.drain(to: 1)
        XCTAssertEqual(rig.actions, [
            .open(interface: 1, ticket: 1), .close(interface: 1),
            .open(interface: 1, ticket: 2), .attach(interface: 1, device: a, firstOfDevice: true),
        ])
    }

    // MARK: Old vs new drain chain

    /// Disconnect mid-drain, reconnect at once: the old code's abandoned chain woke up and kept
    /// draining the *new* queue next to the new chain, so seizes came closer than 150ms.
    func testDisconnectAndQuickReconnectKeepOneChain() {
        let rig = Rig()
        for iface: UInt64 in [1, 2, 3] { rig.queue.enqueue(interface: iface, device: a) }
        rig.drain(to: 0.2)                                  // 1 attached, 2 waiting for its slot
        rig.queue.deviceDisconnected(a)
        rig.at(0.21)
        for iface: UInt64 in [11, 12, 13] { rig.queue.enqueue(interface: iface, device: a) }
        rig.drain(to: 2)
        let opened = rig.actions.compactMap { action -> UInt64? in
            if case let .open(interface, _) = action { return interface } else { return nil }
        }
        XCTAssertEqual(opened, [1, 11, 12, 13])
        zip(rig.openTimes, rig.openTimes.dropFirst()).forEach {
            XCTAssertGreaterThanOrEqual($1 - $0, 0.15 - 1e-9, "two seizes \(($1 - $0) * 1000)ms apart")
        }
        XCTAssertEqual(rig.queue.attachedInterfaces, [11, 12, 13])
    }

    func testDisconnectDuringAnOpenThenReconnectKeepsSpacing() {
        let rig = Rig()
        for iface: UInt64 in [1, 2] { rig.queue.enqueue(interface: iface, device: a) }
        rig.at(0.15)                                        // open 1 in flight
        rig.queue.deviceDisconnected(a)
        for iface: UInt64 in [11, 12] { rig.queue.enqueue(interface: iface, device: a) }
        rig.at(0.2)
        rig.queue.openCompleted(ticket: 1, success: true)  // stale: closed; chain moves on
        rig.drain(to: 2)
        XCTAssertEqual(rig.actions.prefix(2), [.open(interface: 1, ticket: 1), .close(interface: 1)])
        XCTAssertEqual(rig.openTimes.count, 3)
        zip(rig.openTimes, rig.openTimes.dropFirst()).forEach { XCTAssertGreaterThanOrEqual($1 - $0, 0.15 - 1e-9) }
    }

    // MARK: closeAll

    func testCloseAllClosesAttachedAndVoidsInFlight() {
        let rig = Rig()
        for iface: UInt64 in [1, 2, 3] { rig.queue.enqueue(interface: iface, device: a) }
        rig.drain(to: 0.2)
        rig.at(0.3)                                         // open 2 in flight
        XCTAssertEqual(rig.lastOpenTicket, 2)
        rig.queue.closeAll()
        XCTAssertEqual(rig.actions.last, .close(interface: 1))
        rig.queue.openCompleted(ticket: 2, success: true)
        XCTAssertEqual(rig.actions.last, .close(interface: 2))
        rig.at(5)
        XCTAssertEqual(rig.openTimes.count, 2, "pending 3 dropped, no new slot armed")
        XCTAssertEqual(rig.queue.attachedInterfaces, [])
    }
}
