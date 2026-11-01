import Foundation

/// Hands MultitouchSupport frames from the framework's callback thread to a single serial
/// queue that owns all touch state (BUG-04).
///
/// Threading contract:
/// - `deliver` may be called from any thread (the MT callback thread). It never blocks and
///   never waits for the main thread: it only enqueues onto `queue`.
/// - `beginSession` / `endSession` / `updateConfiguration` / `noteButtonActivity` are called
///   from one owner thread (the main thread in the App). They only enqueue too.
/// - The gesture engine and the generation bookkeeping are touched on `queue` only, and
///   `onOutput` / `onProbe` run there; the App hops outputs to the main thread asynchronously.
/// - Execution barrier (CX-09): every output carries its session's generation, and the owner
///   thread checks `isCurrent(_:)` right before acting on it. An output already queued for the
///   main thread when the device is stopped or restarted is dropped there, not executed.
///
/// Generations: every device start opens a session with a new generation, which the callback
/// registered for that start carries. `endSession` closes it, so a callback that arrives after
/// the device was stopped — or after it was restarted — is dropped instead of moving the cursor
/// or completing a tap with stale state.
public final class TouchFrameRouter {
    private let queue: DispatchQueue
    private let onOutput: (TouchOutput, _ generation: Int) -> Void
    private let onProbe: (String) -> Void
    /// Probe threshold: a frame after this long without one is logged (BUG-05 remote sleep).
    private let resumeProbeGap: TimeInterval

    // Owner thread only.
    private var issuedGeneration = 0
    private var currentGeneration: Int?

    // `queue` only.
    private let engine: TouchGestureEngine
    private var activeGeneration: Int?
    private var sessionStart: TimeInterval = 0
    private var lastFrameTime: TimeInterval?
    private var droppedFrames = 0
    private var lastButtonProbe: TimeInterval = -.infinity

    public init(configuration: TouchGestureConfiguration = TouchGestureConfiguration(),
                queue: DispatchQueue,
                resumeProbeGap: TimeInterval = 30,
                onOutput: @escaping (TouchOutput, _ generation: Int) -> Void,
                onProbe: @escaping (String) -> Void = { _ in }) {
        self.queue = queue
        self.engine = TouchGestureEngine(configuration: configuration)
        self.resumeProbeGap = resumeProbeGap
        self.onOutput = onOutput
        self.onProbe = onProbe
    }

    /// Owner thread. Opens a session for a device being started at `now`; the returned
    /// generation is what its frame callback must pass to `deliver`.
    public func beginSession(now: TimeInterval) -> Int {
        issuedGeneration += 1
        let generation = issuedGeneration
        currentGeneration = generation
        queue.async { [self] in
            activeGeneration = generation
            engine.reset()
            sessionStart = now
            lastFrameTime = nil
        }
        return generation
    }

    /// Owner thread. The device was stopped: its session's frames are dropped from now on.
    public func endSession() {
        currentGeneration = nil
        queue.async { [self] in
            if let generation = activeGeneration, droppedFrames > 0 {
                onProbe("BUG-04 session \(generation) ended; \(droppedFrames) stale frame(s) dropped so far")
            }
            activeGeneration = nil
            engine.reset()
        }
    }

    /// Any thread. Never blocks.
    public func deliver(_ frame: TouchFrame, generation: Int) {
        queue.async { [self] in
            guard generation == activeGeneration else {
                droppedFrames += 1
                return
            }
            probeResume(frame, generation: generation)
            for output in engine.process(frame) { onOutput(output, generation) }
        }
    }

    /// Owner thread. Whether an output of `generation` may still take effect: its session is
    /// the open one (not stopped, not replaced by a restart).
    public func isCurrent(_ generation: Int) -> Bool {
        generation == currentGeneration
    }

    /// Owner thread.
    public func updateConfiguration(_ change: @escaping (inout TouchGestureConfiguration) -> Void) {
        queue.async { [self] in change(&engine.configuration) }
    }

    /// Owner thread. A remote button was pressed at `now`: logs how long the trackpad has
    /// been silent, at most once a minute (BUG-05: does the remote's trackpad come back by
    /// itself after the remote slept?).
    public func noteButtonActivity(now: TimeInterval, deviceRunning: Bool?) {
        queue.async { [self] in
            guard now - lastButtonProbe >= 60 else { return }
            let silence = lastFrameTime.map { now - $0 } ?? now - sessionStart
            guard silence >= resumeProbeGap else { return }
            lastButtonProbe = now
            let running = deviceRunning.map { $0 ? "running" : "not running" } ?? "no device"
            onProbe(String(format: "BUG-05 button pressed after %.1fs without touch frames (device %@, session %@)",
                           silence, running, activeGeneration.map(String.init) ?? "none"))
        }
    }

    /// Blocks the calling thread until everything enqueued so far has run. Tests only — the
    /// App never calls it (the MT callback thread must not wait on anything).
    public func flush() {
        queue.sync {}
    }

    /// Frames dropped as stale so far. Reads through `queue`, tests only.
    public var droppedFrameCount: Int { queue.sync { droppedFrames } }

    // MARK: - Probes (queue)

    private func probeResume(_ frame: TouchFrame, generation: Int) {
        defer { lastFrameTime = frame.time }
        guard let last = lastFrameTime else {
            onProbe(String(format: "BUG-05 first frame of session %d, %.2fs after start", generation, frame.time - sessionStart))
            return
        }
        let gap = frame.time - last
        if gap >= resumeProbeGap {
            onProbe(String(format: "BUG-05 frames resumed after %.1fs of silence (session %d, started %.0fs ago)",
                           gap, generation, frame.time - sessionStart))
        }
    }
}
