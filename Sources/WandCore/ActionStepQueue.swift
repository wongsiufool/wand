import Foundation

/// The single order in which Wand's actions take effect (ARCH-05, CX-08). Steps run one at a
/// time, in submission order:
///
/// - `.work`: synthetic events, run on the worker (a serial background queue in the App), so
///   the main thread never sleeps between a key's down and up.
/// - `.main`: work that must happen on the main thread and finishes asynchronously, such as
///   opening / activating an app. The queue waits for its completion (or `mainStepTimeout`)
///   before the next step, so text typed after "Open App" goes to that app, and text typed
///   before it is fully posted before the app switch.
///
/// Thread-safe; the runners and the timeout scheduler are injected (tests drive them by hand).
public final class ActionStepQueue {
    public typealias Runner = (@escaping () -> Void) -> Void

    public enum Step {
        case work(() -> Void)
        /// `body` is called on the main runner with a completion to call when it is done.
        case main(label: String, body: (_ done: @escaping () -> Void) -> Void)
    }

    public let mainStepTimeout: TimeInterval
    /// A main step that hit its timeout (for the log).
    public var onTimeout: ((String) -> Void)?

    private let runWorker: Runner
    private let runMain: Runner
    private let scheduleOnMain: (TimeInterval, @escaping () -> Void) -> Void
    private let lock = NSLock()
    private var pending: [Step] = []
    private var busy = false
    /// Bumped per step, so a late completion or timeout of an earlier step is ignored.
    private var stepID = 0

    public init(mainStepTimeout: TimeInterval = 3,
                runWorker: @escaping Runner,
                runMain: @escaping Runner,
                scheduleOnMain: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        self.mainStepTimeout = mainStepTimeout
        self.runWorker = runWorker
        self.runMain = runMain
        self.scheduleOnMain = scheduleOnMain
    }

    /// Nothing running and nothing queued.
    public var isIdle: Bool {
        lock.lock(); defer { lock.unlock() }
        return !busy && pending.isEmpty
    }

    public func submit(_ step: Step) {
        lock.lock()
        pending.append(step)
        let start = !busy
        if start { busy = true }
        lock.unlock()
        if start { runNext() }
    }

    private func runNext() {
        lock.lock()
        guard !pending.isEmpty else {
            busy = false
            lock.unlock()
            return
        }
        let step = pending.removeFirst()
        stepID += 1
        let id = stepID
        lock.unlock()

        switch step {
        case .work(let work):
            runWorker { [weak self] in
                work()
                self?.finish(id)
            }
        case let .main(label, body):
            runMain { [weak self] in
                guard let self = self else { return }
                body { [weak self] in self?.finish(id) }
                self.scheduleOnMain(self.mainStepTimeout) { [weak self] in
                    guard let self = self, self.finish(id) else { return }
                    self.onTimeout?(label)
                }
            }
        }
    }

    /// End step `id` once; false when it had already ended (completion vs timeout).
    @discardableResult
    private func finish(_ id: Int) -> Bool {
        lock.lock()
        guard id == stepID, busy else {
            lock.unlock()
            return false
        }
        stepID += 1            // a second finish of the same step is now stale
        lock.unlock()
        runNext()
        return true
    }
}
