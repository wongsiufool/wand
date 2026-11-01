import Foundation

/// Staggered open + seize of HID interfaces (NEW-03).
///
/// Seizing several interfaces of one Bluetooth peripheral in quick succession can crash the
/// BT HID stack, so interfaces are opened one at a time, `spacing` apart. The App performs the
/// side effects (`Action`) — the open itself runs off the main thread and reports back through
/// `openCompleted(ticket:success:)`. Rules:
///
/// - **One chain.** There is a single state (`idle` → `waiting` for the next slot → `opening`
///   one interface). A slot timer carries the chain it was armed for; a timer of an abandoned
///   chain does nothing, so an old drain chain can never run alongside a new one. The next slot
///   is armed only after the previous open has reported back.
/// - **No duplicates.** An interface already pending, being opened or attached is not queued
///   again (the detector reports every interface twice at startup).
/// - **Disconnect wins.** `deviceDisconnected` / `interfaceRemoved` drop pending entries,
///   close attached interfaces, and mark an open in flight as cancelled: when it reports back
///   it is closed instead of attached — an interface opened after its remote left is never
///   registered. Opens that report back after `closeAll()` are closed too.
/// - `attach` says whether it is the device's first attached interface (the pipeline's
///   connection starts there — NEW-04 arms once per connection, not once per interface).
///
/// Single-threaded (main thread in the App; the scheduler fires there too).
public final class DeviceSeizeQueue {
    public enum Action: Equatable {
        /// Open (seize) the interface, off the main thread; report back with this ticket.
        case open(interface: UInt64, ticket: Int)
        /// The open succeeded and is still wanted: register input callbacks.
        case attach(interface: UInt64, device: DeviceID, firstOfDevice: Bool)
        /// Unregister callbacks (if attached) and close the interface.
        case close(interface: UInt64)
    }

    private struct Entry: Equatable {
        let interface: UInt64
        let device: DeviceID
    }

    private struct InFlight {
        let ticket: Int
        let entry: Entry
        var cancelled: Bool
    }

    private enum Phase {
        case idle
        case waiting(chain: Int, task: InputScheduledTask)
        case opening(ticket: Int)
    }

    public let spacing: TimeInterval
    private let scheduler: InputScheduler
    private var phase: Phase = .idle
    private var chain = 0
    private var nextTicket = 1
    private var pending: [Entry] = []
    /// Opens issued and not yet reported back, by ticket (including ones abandoned by `closeAll`).
    private var inFlight: [Int: InFlight] = [:]
    private var attached: [UInt64: DeviceID] = [:]

    /// Side effects, emitted synchronously from the call (or timer) that decides them.
    public var perform: ((Action) -> Void)?
    public var onDebug: ((String) -> Void)?

    public init(spacing: TimeInterval = 0.15, scheduler: InputScheduler) {
        self.spacing = spacing
        self.scheduler = scheduler
    }

    /// Interfaces currently attached (registered for input).
    public var attachedInterfaces: [UInt64] { attached.keys.sorted() }
    public var pendingInterfaces: [UInt64] { pending.map(\.interface) }
    public var isIdle: Bool { if case .idle = phase { return true } else { return false } }

    public func attachedDevice(of interface: UInt64) -> DeviceID? { attached[interface] }

    // MARK: - Inputs

    public func enqueue(interface: UInt64, device: DeviceID) {
        if attached[interface] != nil
            || pending.contains(where: { $0.interface == interface })
            || inFlight.values.contains(where: { $0.entry.interface == interface && !$0.cancelled }) {
            onDebug?(String(format: "NEW-03 ignored duplicate seize request if=0x%llX", interface))
            return
        }
        pending.append(Entry(interface: interface, device: device))
        if case .idle = phase { armSlot() }
    }

    public func openCompleted(ticket: Int, success: Bool) {
        guard let flight = inFlight.removeValue(forKey: ticket) else { return }
        let entry = flight.entry
        if success {
            if flight.cancelled {
                onDebug?(String(format: "NEW-03 if=0x%llX opened after its remote left → close, not attach", entry.interface))
                perform?(.close(interface: entry.interface))
            } else {
                let first = !attached.values.contains(entry.device)
                attached[entry.interface] = entry.device
                perform?(.attach(interface: entry.interface, device: entry.device, firstOfDevice: first))
            }
        }
        // Only the open the chain is waiting for moves it on; an abandoned one (closeAll) doesn't.
        if case .opening(let current) = phase, current == ticket {
            phase = .idle
            if !pending.isEmpty { armSlot() }
        }
    }

    public func interfaceRemoved(_ interface: UInt64) {
        pending.removeAll { $0.interface == interface }
        cancelInFlight { $0.interface == interface }
        if attached.removeValue(forKey: interface) != nil {
            perform?(.close(interface: interface))
        }
        idleIfNothingPending()
    }

    public func deviceDisconnected(_ device: DeviceID) {
        pending.removeAll { $0.device == device }
        cancelInFlight { $0.device == device }
        for interface in attached.filter({ $0.value == device }).map(\.key).sorted() {
            attached[interface] = nil
            perform?(.close(interface: interface))
        }
        idleIfNothingPending()
    }

    /// Shutdown / detection stopped: close every attached interface now, drop the queue, and
    /// make any open still in flight close itself when it reports back.
    public func closeAll() {
        if case .waiting(_, let task) = phase { task.cancel() }
        chain += 1
        phase = .idle
        pending.removeAll()
        cancelInFlight { _ in true }
        for interface in attached.keys.sorted() {
            perform?(.close(interface: interface))
        }
        attached.removeAll()
    }

    // MARK: - Chain

    private func armSlot() {
        chain += 1
        let armed = chain
        let task = scheduler.schedule(after: spacing) { [weak self] in
            self?.slotFired(chain: armed)
        }
        phase = .waiting(chain: armed, task: task)
    }

    private func slotFired(chain armed: Int) {
        guard case .waiting(let current, _) = phase, current == armed else {
            onDebug?("NEW-03 stale seize slot of chain \(armed) ignored")
            return
        }
        guard !pending.isEmpty else {
            phase = .idle
            return
        }
        let entry = pending.removeFirst()
        let ticket = nextTicket
        nextTicket += 1
        inFlight[ticket] = InFlight(ticket: ticket, entry: entry, cancelled: false)
        phase = .opening(ticket: ticket)
        perform?(.open(interface: entry.interface, ticket: ticket))
    }

    private func cancelInFlight(where match: (Entry) -> Bool) {
        for (ticket, flight) in inFlight where match(flight.entry) {
            inFlight[ticket]?.cancelled = true
        }
    }

    private func idleIfNothingPending() {
        guard pending.isEmpty, case .waiting(_, let task) = phase else { return }
        task.cancel()
        chain += 1
        phase = .idle
    }
}
