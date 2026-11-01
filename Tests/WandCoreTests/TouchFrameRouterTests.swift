import XCTest
import WandCore

/// Thread-safe recorder (outputs arrive on the router's queue / the fake main queue).
final class TouchLockedLog<T> {
    private let lock = NSLock()
    private var items: [T] = []
    func append(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

/// A stand-in for a MultitouchSupport device: frame callbacks run on the device's own thread,
/// and `stop()` blocks until a callback in flight has returned — the worst case for
/// MTDeviceStop, and the one that turns a callback waiting on the main thread into a deadlock.
final class FakeMTDevice {
    private let callbackQueue = DispatchQueue(label: "fake.mt.callback")
    private let idle = DispatchSemaphore(value: 1)

    /// Run `callback` on the device thread. `gate`, if given, is waited on inside the callback
    /// (to hold it in flight).
    func fire(gate: DispatchSemaphore? = nil, entered: DispatchSemaphore? = nil, _ callback: @escaping () -> Void) {
        callbackQueue.async { [idle] in
            idle.wait()
            entered?.signal()
            gate?.wait()
            callback()
            idle.signal()
        }
    }

    /// MTDeviceStop: returns once no callback is running.
    func stop() {
        idle.wait()
        idle.signal()
    }

    func drain() { callbackQueue.sync {} }
}

/// BUG-04: touch state lives on one queue; the callback thread only enqueues; late callbacks
/// of a stopped (or restarted) device are dropped by generation. Every wait has a timeout, so
/// a deadlock fails the test instead of hanging it.
final class TouchFrameRouterTests: XCTestCase {
    private let timeout: TimeInterval = 2

    private func one(_ x: Float, _ t: TimeInterval) -> TouchFrame {
        TouchFrame(contacts: [TouchContact(x: x, y: 0.5)], time: t)
    }

    private func makeRouter(main: DispatchQueue, log: TouchLockedLog<TouchOutput>) -> TouchFrameRouter {
        TouchFrameRouter(queue: DispatchQueue(label: "test.touch"), onOutput: { output, _ in
            main.async { log.append(output) }   // as the App does: async hop to main
        })
    }

    func testStopWhileACallbackIsInFlightDoesNotDeadlock() {
        let main = DispatchQueue(label: "fake.main")
        let log = TouchLockedLog<TouchOutput>()
        let router = makeRouter(main: main, log: log)
        let device = FakeMTDevice()
        let generation = main.sync { router.beginSession(now: 0) }
        device.fire { router.deliver(self.one(0.5, 0.01), generation: generation) }

        // Hold the next callback in flight, then stop the device from "main" meanwhile.
        let gate = DispatchSemaphore(value: 0), entered = DispatchSemaphore(value: 0)
        device.fire(gate: gate, entered: entered) { router.deliver(self.one(0.51, 0.02), generation: generation) }
        XCTAssertEqual(entered.wait(timeout: .now() + timeout), .success)
        let stopped = expectation(description: "stop returned")
        main.async {
            gate.signal()          // let the callback finish while main is inside stop
            device.stop()          // waits for the callback (MTDeviceStop)
            router.endSession()
            stopped.fulfill()
        }
        wait(for: [stopped], timeout: timeout)

        // A callback arriving after the stop is dropped.
        device.fire { router.deliver(self.one(0.9, 0.03), generation: generation) }
        device.drain()
        router.flush()
        main.sync {}
        XCTAssertEqual(log.all.count, 1, "the in-flight frame moved the cursor once; the late one did nothing")
        XCTAssertEqual(router.droppedFrameCount, 1)
    }

    func testLateFramesOfAnOldGenerationAreDroppedAfterRestart() {
        let main = DispatchQueue(label: "fake.main")
        let log = TouchLockedLog<TouchOutput>()
        let router = makeRouter(main: main, log: log)
        let g1 = router.beginSession(now: 0)
        router.deliver(one(0.5, 0.01), generation: g1)       // session 1 touch starts
        router.endSession()
        let g2 = router.beginSession(now: 1)                 // device restarted
        XCTAssertNotEqual(g1, g2)
        router.deliver(one(0.6, 1.01), generation: g1)       // late callback of the old device
        router.deliver(one(0.7, 1.02), generation: g2)       // new session: reference only
        router.deliver(one(0.71, 1.03), generation: g2)
        router.flush()
        main.sync {}
        XCTAssertEqual(router.droppedFrameCount, 1)
        guard log.all.count == 1, case let .moveCursor(dx, _) = log.all[0] else {
            return XCTFail("exactly one move, from session 2: \(log.all)")
        }
        XCTAssertEqual(dx, (Double(Float(0.71)) - Double(Float(0.7))) * 500, accuracy: 1e-9,
                       "the stale 0.6 frame never became session 2's reference")
    }

    func testStopEndsATouchWithoutATap() {
        let main = DispatchQueue(label: "fake.main")
        let log = TouchLockedLog<TouchOutput>()
        let router = makeRouter(main: main, log: log)
        let g1 = router.beginSession(now: 0)
        router.deliver(one(0.5, 0.01), generation: g1)
        router.endSession()
        let g2 = router.beginSession(now: 0.05)
        router.deliver(TouchFrame(contacts: [], time: 0.06), generation: g2)   // lift seen by the new session
        router.flush()
        main.sync {}
        XCTAssertTrue(log.all.isEmpty, "a touch interrupted by a restart is not a tap")
    }

    func testCallbackNeverWaitsForABusyMainThread() {
        // Main is blocked (e.g. inside MTDeviceStop or a modal alert); frames keep flowing and
        // the callback returns immediately.
        let main = DispatchQueue(label: "fake.main")
        let log = TouchLockedLog<TouchOutput>()
        let router = makeRouter(main: main, log: log)
        let g = router.beginSession(now: 0)
        let release = DispatchSemaphore(value: 0)
        main.async { release.wait() }
        let device = FakeMTDevice()
        let returned = expectation(description: "callbacks returned")
        returned.expectedFulfillmentCount = 20
        for i in 0..<20 {
            device.fire {
                router.deliver(self.one(0.5 + Float(i) * 0.001, Double(i) * 0.015), generation: g)
                returned.fulfill()
            }
        }
        wait(for: [returned], timeout: timeout)
        release.signal()
        router.flush()
        main.sync {}
        XCTAssertEqual(log.all.count, 19)
    }

    func testConcurrentDeliveryAndRestartsStress() {
        // Run under `swift test --sanitize=thread`: no data race between callback threads,
        // the owner's start/stop and the touch queue.
        let main = DispatchQueue(label: "fake.main")
        let log = TouchLockedLog<TouchOutput>()
        let router = makeRouter(main: main, log: log)
        var generation = router.beginSession(now: 0)
        let current = TouchLockedLog<Int>()
        current.append(generation)
        let done = expectation(description: "callbacks done")
        done.expectedFulfillmentCount = 4
        for thread in 0..<4 {
            DispatchQueue.global().async {
                for i in 0..<300 {
                    let g = current.all.last ?? 0
                    router.deliver(TouchFrame(contacts: i % 7 == 6 ? [] : [TouchContact(x: Float(i % 50) / 100, y: Float(thread) / 10)],
                                              time: Double(i) / 66), generation: g)
                }
                done.fulfill()
            }
        }
        for _ in 0..<20 {
            router.endSession()
            generation = router.beginSession(now: 0)
            current.append(generation)
            router.updateConfiguration { $0.scrollScale = 150 }
        }
        wait(for: [done], timeout: 10)
        router.flush()
        main.sync {}
    }

    func testProbesFirstFrameAndResumeAfterSilence() {
        let probes = TouchLockedLog<String>()
        let router = TouchFrameRouter(queue: DispatchQueue(label: "test.touch"), resumeProbeGap: 30,
                                      onOutput: { _, _ in }, onProbe: { probes.append($0) })
        let g = router.beginSession(now: 100)
        router.deliver(one(0.5, 100.4), generation: g)
        router.deliver(TouchFrame(contacts: [], time: 100.5), generation: g)
        router.deliver(one(0.5, 200), generation: g)                  // touched again 99.5 s later
        router.noteButtonActivity(now: 260, deviceRunning: true)      // 60 s silent
        router.noteButtonActivity(now: 270, deviceRunning: true)      // rate limited
        router.flush()
        let lines = probes.all
        XCTAssertEqual(lines.count, 3, "\(lines)")
        XCTAssertTrue(lines[0].contains("first frame of session \(g), 0.40s after start"))
        XCTAssertTrue(lines[1].contains("frames resumed after 99.5s"))
        XCTAssertTrue(lines[2].contains("button pressed after 60.0s without touch frames (device running"))
    }

    // MARK: Execution barrier (CX-09)

    /// Main thread blocked: the old session produces a tap that sits in the main queue; the
    /// device is stopped (and restarted) before main gets to it — the tap must not execute.
    func testOutputQueuedBeforeStopIsNotExecuted() {
        let main = DispatchQueue(label: "fake.main")
        let executed = TouchLockedLog<TouchOutput>()
        let produced = TouchLockedLog<TouchOutput>()
        var routerRef: TouchFrameRouter?
        let mainBlocked = DispatchSemaphore(value: 0)
        main.async { mainBlocked.wait() }             // main is busy
        let router = TouchFrameRouter(queue: DispatchQueue(label: "test.touch"), onOutput: { output, generation in
            produced.append(output)
            main.async {
                // As TouchHandler.perform: check on the owner thread right before acting.
                guard routerRef?.isCurrent(generation) == true else { return }
                executed.append(output)
            }
        })
        routerRef = router
        // The owner thread is `main` here; run owner calls on it via sync once it is free,
        // except these setup calls, made before main runs anything else of ours.
        let old = router.beginSession(now: 0)
        router.deliver(one(0.5, 0.00), generation: old)   // tap: down…
        router.deliver(TouchFrame(contacts: [], time: 0.05), generation: old)   // …up
        router.flush()                                   // the tap is now queued on main
        router.endSession()                              // stop, while main is still blocked
        let new = router.beginSession(now: 1)            // and restart
        mainBlocked.signal()
        main.sync {}
        XCTAssertFalse(produced.all.isEmpty, "the old session did produce output")
        XCTAssertTrue(executed.all.isEmpty, "stale output executed: \(executed.all)")
        XCTAssertFalse(router.isCurrent(old))
        XCTAssertTrue(router.isCurrent(new))
    }

    func testOutputOfTheCurrentSessionStillExecutes() {
        let main = DispatchQueue(label: "fake.main")
        let executed = TouchLockedLog<TouchOutput>()
        var routerRef: TouchFrameRouter?
        let router = TouchFrameRouter(queue: DispatchQueue(label: "test.touch"), onOutput: { output, generation in
            main.async {
                guard routerRef?.isCurrent(generation) == true else { return }
                executed.append(output)
            }
        })
        routerRef = router
        let generation = router.beginSession(now: 0)
        router.deliver(one(0.5, 0.00), generation: generation)
        router.deliver(TouchFrame(contacts: [], time: 0.05), generation: generation)
        router.flush()
        main.sync {}
        XCTAssertFalse(executed.all.isEmpty)
    }
}

