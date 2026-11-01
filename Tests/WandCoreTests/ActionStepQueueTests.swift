import XCTest
import WandCore

/// CX-08: "Open App" is part of the action order — text before it is fully posted first, text
/// after it waits until the app is open.
final class ActionStepQueueTests: XCTestCase {
    /// Worker and main thread run by hand; timeouts are collected.
    private var worker: [() -> Void] = []
    private var main: [() -> Void] = []
    private var timeouts: [() -> Void] = []
    private var log: [String] = []

    private func makeQueue() -> ActionStepQueue {
        let queue = ActionStepQueue(mainStepTimeout: 3,
                                    runWorker: { [unowned self] in self.worker.append($0) },
                                    runMain: { [unowned self] in self.main.append($0) },
                                    scheduleOnMain: { [unowned self] _, action in self.timeouts.append(action) })
        queue.onTimeout = { [unowned self] in self.log.append("timeout \($0)") }
        return queue
    }

    /// Run whatever is runnable until nothing is left (worker first, like a free background queue).
    private func drain() {
        while !worker.isEmpty || !main.isEmpty {
            if !worker.isEmpty { worker.removeFirst()() } else { main.removeFirst()() }
        }
    }

    private func text(_ name: String) -> ActionStepQueue.Step { .work { [unowned self] in self.log.append(name) } }

    func testTextOpenAppTextStaysInOrder() {
        let queue = makeQueue()
        var finishOpen: (() -> Void)?
        queue.submit(text("text A"))
        queue.submit(.main(label: "open Notes") { [unowned self] done in
            self.log.append("open Notes")
            finishOpen = done
        })
        queue.submit(text("text B"))
        drain()
        XCTAssertEqual(log, ["text A", "open Notes"], "text B waits for the app to be open")
        XCTAssertFalse(queue.isIdle)
        finishOpen?()
        drain()
        XCTAssertEqual(log, ["text A", "open Notes", "text B"])
        XCTAssertTrue(queue.isIdle)
    }

    /// The open step does not start while the earlier text is still being posted.
    func testOpenAppWaitsForEarlierTextToFinish() {
        let queue = makeQueue()
        queue.submit(text("long text"))
        queue.submit(.main(label: "open") { [unowned self] done in self.log.append("open"); done() })
        XCTAssertTrue(main.isEmpty, "nothing on main until the text step ran")
        worker.removeFirst()()
        XCTAssertEqual(log, ["long text"])
        main.removeFirst()()
        XCTAssertEqual(log, ["long text", "open"])
    }

    func testTimeoutLetsTheQueueContinueAndALateCompletionIsIgnored() {
        let queue = makeQueue()
        var finishOpen: (() -> Void)?
        queue.submit(.main(label: "open Slow") { done in finishOpen = done })
        queue.submit(text("after"))
        drain()
        XCTAssertEqual(log, [])
        timeouts.removeFirst()()
        drain()
        XCTAssertEqual(log, ["timeout open Slow", "after"])
        queue.submit(.main(label: "second") { [unowned self] _ in self.log.append("second") })
        drain()
        finishOpen?()                       // the first step's late completion
        queue.submit(text("third"))
        drain()
        XCTAssertEqual(log, ["timeout open Slow", "after", "second"], "the late completion did not end the second step")
    }

    func testCompletionThenTimeoutDoesNotSkipAStep() {
        let queue = makeQueue()
        queue.submit(.main(label: "open") { done in done() })
        queue.submit(.main(label: "other") { [unowned self] _ in self.log.append("other started") })
        drain()
        timeouts.first?()                  // the first step's timeout fires after it completed
        XCTAssertEqual(log, ["other started"])
        XCTAssertFalse(queue.isIdle)
    }
}
