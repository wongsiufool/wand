import XCTest
import WandCore

/// Interface info for a simulated remote: `location` groups interfaces into one physical device.
func remoteInterface(_ interface: UInt64, location: Int? = 0x1000, product: Int = 0x0314,
                     serial: String? = nil, pdu: String? = nil) -> DeviceInterfaceInfo {
    DeviceInterfaceInfo(interfaceID: interface, vendorID: 0x4C, productID: product, productName: "Siri Remote",
                        locationID: location, serialNumber: serial, physicalDeviceUniqueID: pdu)
}

/// `DeviceLifecycle` + `InputPipeline` on the virtual clock / scheduler, with the App's IO side
/// simulated: opens are recorded and complete only when the test says so (they run off the
/// main thread in the App), attach / close are applied to a fake "open interfaces" table.
final class DeviceHarness {
    let input: InputHarness
    let lifecycle: DeviceLifecycle
    var clock: ManualClock { input.clock }
    var pipeline: InputPipeline { input.pipeline }

    /// Every IO action, in order, as text: "open 0x11", "attach 0x11", "close 0x11".
    private(set) var io: [String] = []
    /// (time, interface) of every open issued.
    private(set) var openTimes: [(time: TimeInterval, interface: UInt64)] = []
    /// Opens issued and not yet completed, oldest first.
    private(set) var inFlight: [(ticket: Int, interface: UInt64)] = []
    /// Interfaces the fake IO layer currently has open / attached.
    private(set) var openInterfaces: Set<UInt64> = []
    private(set) var attachedInterfaces: Set<UInt64> = []
    private(set) var statuses: [DeviceRegistry.Status] = []
    private(set) var disconnects: [(DeviceID, [InputLogicalEvent])] = []

    init(strategy: DeviceGroupingStrategy = .default, swallow: InputConnectSwallowPolicy = .disabled) {
        var config = InputPipeline.Configuration()
        config.connectSwallow = swallow
        input = InputHarness(configuration: config)
        lifecycle = DeviceLifecycle(strategy: strategy, seizeSpacing: 0.15, scheduler: input.scheduler, pipeline: input.pipeline)
        lifecycle.perform = { [unowned self] in self.apply($0) }
        lifecycle.onStatusChanged = { [unowned self] in self.statuses.append($0) }
        lifecycle.onDeviceDisconnected = { [unowned self] in self.disconnects.append(($0, $1)) }
        lifecycle.start()
    }

    private func apply(_ action: DeviceSeizeQueue.Action) {
        switch action {
        case let .open(interface, ticket):
            io.append(String(format: "open 0x%llX", interface))
            openTimes.append((clock.now, interface))
            inFlight.append((ticket, interface))
        case let .attach(interface, _, _):
            XCTAssertTrue(openInterfaces.contains(interface), "attach of an interface that is not open")
            io.append(String(format: "attach 0x%llX", interface))
            attachedInterfaces.insert(interface)
        case let .close(interface):
            io.append(String(format: "close 0x%llX", interface))
            openInterfaces.remove(interface)
            attachedInterfaces.remove(interface)
        }
    }

    /// Complete the oldest open in flight (the App's seize queue is serial).
    func completeNextOpen(success: Bool = true) {
        guard let flight = inFlight.first else { return XCTFail("no open in flight") }
        inFlight.removeFirst()
        if success { openInterfaces.insert(flight.interface) }
        lifecycle.openCompleted(ticket: flight.ticket, success: success)
    }

    /// Advance virtual time; with `completeOpens`, every open issued meanwhile completes at once.
    func run(to time: TimeInterval, completeOpens: Bool = true) {
        if !completeOpens { return input.at(time) }
        // Step through due timers one slot at a time so each open completes before the next slot.
        while clock.now < time {
            let step = min(time, clock.now + 0.01)
            input.at(step)
            while !inFlight.isEmpty { completeNextOpen() }
        }
    }

    func add(_ info: DeviceInterfaceInfo) {
        lifecycle.interfaceAdded(info, generation: lifecycle.generation)
    }

    func remove(_ interface: UInt64) {
        lifecycle.interfaceRemoved(interface, generation: lifecycle.generation)
    }

    func hid(_ button: String, _ phase: InputPhase, iface: UInt64) {
        guard let device = lifecycle.device(ofInterface: iface), attachedInterfaces.contains(iface) else { return }
        let disposition = pipeline.handleHID(source: .hid(interface: iface, usagePage: 0x0C, usage: 0), button: button,
                                             phase: phase, device: device)
        if disposition == .logicalDown { lifecycle.noteActivity(device) }
    }

    var performed: [String] { input.performed }
    var mouse: [String] { input.mouse }
}
