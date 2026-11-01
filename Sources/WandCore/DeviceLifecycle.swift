import Foundation

/// Device lifecycle from IOKit matching to the input pipeline, as one single-threaded state
/// machine (NEW-01 / NEW-02 / NEW-03 / NEW-13). The App feeds it IOHIDManager callbacks and
/// open results and performs the `DeviceSeizeQueue.Action`s it emits; it owns no IOKit object.
///
///     IOHIDManager add / remove ─▶ DeviceRegistry (grouping, generation barrier)
///         deviceConnected / interfaceAdded ─▶ DeviceSeizeQueue (staggered open) ─▶ attach
///         first attach of a device ─▶ pipeline.connectionStarted(device:)
///         interfaceRemoved ─▶ pipeline.interfaceRemoved(_:device:) + close it
///         deviceDisconnected ─▶ pipeline.remoteDisconnected(device:) + close its interfaces
///
/// `shutdown()` (quit) is synchronous end to end: when it returns, the mouse button of a drag
/// in progress has been released and every opened interface has been told to close — nothing
/// is left to an async hop that a terminating process never runs.
public final class DeviceLifecycle {
    public let registry: DeviceRegistry
    public let seizer: DeviceSeizeQueue
    private let pipeline: InputPipeline
    private var lastStatus: DeviceRegistry.Status?
    private var lastDigitizerLocations: Set<UInt64> = []

    /// Seize-queue side effects for the App to perform (open off-main, attach, close).
    public var perform: ((DeviceSeizeQueue.Action) -> Void)?
    /// Connected count / primary model changed (menu bar status).
    public var onStatusChanged: ((DeviceRegistry.Status) -> Void)?
    /// The digitizer LocationIDs of the connected remotes changed (BUG-02): a remote's touch
    /// interface appeared or went away. The trackpad re-selects its MultitouchSupport device.
    public var onRemoteDigitizersChanged: ((Set<UInt64>) -> Void)?
    /// A remote left; `releasedUps` are the presses its disconnect ended (volume guard cleanup).
    public var onDeviceDisconnected: ((DeviceID, _ releasedUps: [InputLogicalEvent]) -> Void)?
    public var onDebug: ((String) -> Void)? {
        didSet {
            registry.onDebug = onDebug
            seizer.onDebug = onDebug
        }
    }

    public init(strategy: DeviceGroupingStrategy = .default, seizeSpacing: TimeInterval = 0.15,
                scheduler: InputScheduler, pipeline: InputPipeline) {
        registry = DeviceRegistry(strategy: strategy)
        seizer = DeviceSeizeQueue(spacing: seizeSpacing, scheduler: scheduler)
        self.pipeline = pipeline
        seizer.perform = { [weak self] action in self?.handle(action) }
    }

    /// The generation to stamp deferred deliveries with.
    public var generation: Int { registry.generation }
    public var status: DeviceRegistry.Status { registry.status }
    public var remoteDigitizerLocationIDs: Set<UInt64> { registry.remoteDigitizerLocationIDs }

    /// The device an attached interface belongs to (for the pipeline's `device:` argument).
    public func device(ofInterface interface: UInt64) -> DeviceID? {
        seizer.attachedDevice(of: interface) ?? registry.device(ofInterface: interface)
    }

    // MARK: - Detection

    @discardableResult
    public func start() -> Int {
        let generation = registry.start()
        publishStatus()
        return generation
    }

    /// Detection stopped: every remote disconnects, synchronously; late deliveries are dropped.
    public func stop() {
        apply(registry.stop())
        seizer.closeAll()
        publishStatus()
        publishDigitizers()
    }

    /// Quit: release input state first (a drag's mouseUp), then stop and close everything.
    public func shutdown() {
        let ups = pipeline.remoteDisconnected()
        if !ups.isEmpty { onDeviceDisconnected?(.unspecified, ups) }
        stop()
    }

    public func interfaceAdded(_ info: DeviceInterfaceInfo, generation: Int) {
        apply(registry.interfaceAdded(info, generation: generation))
    }

    public func interfaceRemoved(_ interface: UInt64, generation: Int) {
        apply(registry.interfaceRemoved(interface, generation: generation))
    }

    /// The off-main open of `ticket` finished.
    public func openCompleted(ticket: Int, success: Bool) {
        seizer.openCompleted(ticket: ticket, success: success)
    }

    /// A press on this remote: it becomes the one whose model the menu shows.
    public func noteActivity(_ device: DeviceID) {
        if registry.noteActivity(device) { publishStatus() }
    }

    // MARK: - Internals

    private func apply(_ events: [DeviceRegistry.Event]) {
        guard !events.isEmpty else { return }
        for event in events {
            switch event {
            case .deviceConnected:
                break
            case let .interfaceAdded(device, interface):
                seizer.enqueue(interface: interface, device: device)
            case let .interfaceRemoved(device, interface):
                // Presses only this interface was holding end first (CX-04), then it closes.
                pipeline.interfaceRemoved(interface, device: device)
                seizer.interfaceRemoved(interface)
            case let .deviceDisconnected(device):
                // Input state first (mouseUp of a drag), then close the interfaces.
                let ups = pipeline.remoteDisconnected(device: device)
                seizer.deviceDisconnected(device)
                onDeviceDisconnected?(device, ups)
            }
        }
        publishStatus()
        publishDigitizers()
    }

    private func handle(_ action: DeviceSeizeQueue.Action) {
        perform?(action)
        if case let .attach(_, device, first) = action, first {
            pipeline.connectionStarted(device: device)
        }
    }

    private func publishStatus() {
        let status = registry.status
        guard status != lastStatus else { return }
        lastStatus = status
        onStatusChanged?(status)
    }

    private func publishDigitizers() {
        let locations = registry.remoteDigitizerLocationIDs
        guard locations != lastDigitizerLocations else { return }
        lastDigitizerLocations = locations
        onRemoteDigitizersChanged?(locations)
    }
}
