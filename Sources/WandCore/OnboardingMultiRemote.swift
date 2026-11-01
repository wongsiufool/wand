import Foundation

// 3b: the onboarding window with several remotes online (design v22/v23 ⑫ OnboardingMulti*,
// design notes D, "多台在线"). With one remote the window keeps its four-step checklist; with
// two or more the Siri Remote row becomes a list of remotes, one expanded at a time.

/// A connected remote as the onboarding window sees it.
public struct OnboardingRemote: Equatable {
    public let id: DeviceID
    public let model: AppleRemoteModel
    public let battery: RemoteBattery
    /// The last press, touch or connection (monotonic seconds): the remote "last operated".
    public let activity: Double

    public init(id: DeviceID, model: AppleRemoteModel, battery: RemoteBattery = .unavailable, activity: Double) {
        self.id = id
        self.model = model
        self.battery = battery
        self.activity = activity
    }
}

/// Which remote is expanded (D, "展开哪一台"): the one last operated — any press, touch or new
/// connection expands it — until the user clicks a row, which locks that one until the window
/// closes. Rows keep their connection order (they never jump while someone aims at them).
/// When the expanded remote disconnects, the one still connected and last used takes over.
public struct OnboardingMultiState: Equatable {
    /// Connected remotes in connection order.
    public private(set) var order: [DeviceID] = []
    public private(set) var expanded: DeviceID?
    public private(set) var isLocked = false
    private var lastSeenActivity = -Double.infinity

    public init() {}

    public mutating func update(_ remotes: [OnboardingRemote]) {
        let present = Set(remotes.map(\.id))
        order.removeAll { !present.contains($0) }
        for remote in remotes where !order.contains(remote.id) { order.append(remote.id) }

        let newest = remotes.max { $0.activity < $1.activity }
        if let newest = newest, newest.activity > lastSeenActivity {
            lastSeenActivity = newest.activity
            if !isLocked { expanded = newest.id }
        }
        if let current = expanded, !present.contains(current) {
            expanded = newest?.id
            isLocked = false
        }
        if expanded == nil { expanded = newest?.id }
    }

    /// The user clicked a row: expand it and keep it until the window closes.
    public mutating func choose(_ id: DeviceID) {
        guard order.contains(id) else { return }
        expanded = id
        isLocked = true
    }

    public mutating func windowClosed() {
        isLocked = false
    }
}

/// What the device list shows (D, "每台的状态" / "已就绪判定").
public struct OnboardingMultiSummary: Equatable {
    public enum Missing: Equatable { case keys, touch }

    public struct Row: Equatable {
        public let id: DeviceID
        public let model: AppleRemoteModel
        /// "(2)" for a second remote of the same model; nil otherwise.
        public let ordinal: Int?
        public let isExpanded: Bool
        public let isReady: Bool
        /// What is still unchecked (empty when ready).
        public let missing: [Missing]
        public let battery: RemoteBattery
        public let drivesCursor: Bool
        /// Shown when expanded: buttons, touch surface (or "not moving the pointer"), battery
        /// ("device found" is the row itself).
        public let steps: [OnboardingChecklist.StepLine]
    }

    public let rows: [Row]
    /// Remotes whose buttons and touch surface were both seen this connection.
    public let readyCount: Int
    public var total: Int { rows.count }
    /// The Siri Remote row is ready once any one remote is: a spare must not block "All set".
    public var isReady: Bool { readyCount > 0 }

    /// `checks`: this connection's ledger entry of each remote (CX-11); `cursorDevice`: the
    /// remote whose touch surface drives the pointer. Only one touch surface works at a time
    /// (11.2 item 13, decided: the "does not move the pointer" wording; switching is NEW-27),
    /// so the others show "Not moving the pointer" (grey ring), and their touch surface is not
    /// part of their check: buttons alone make them ready.
    public init(state: OnboardingMultiState, remotes: [OnboardingRemote],
                checks: (DeviceID) -> OnboardingCheckLedger.Checks, cursorDevice: DeviceID?) {
        let byID = Dictionary(remotes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered = state.order.compactMap { byID[$0] }
        let ordinals = RemoteNaming.ordinals(ordered.map { (id: $0.id, model: $0.model) })
        rows = ordered.map { remote in
            let c = checks(remote.id)
            let movesPointer = remote.id == cursorDevice
            var missing: [Missing] = []
            if c.firstButton == nil { missing.append(.keys) }
            if movesPointer && !c.touchSeen { missing.append(.touch) }
            let expanded = state.expanded == remote.id
            var steps: [OnboardingChecklist.StepLine] = []
            if expanded {
                steps.append(c.firstButton.map { .init(.ok, .keyReceived($0)) } ?? .init(.wait, .pressThisRemote))
                if !movesPointer {
                    steps.append(.init(.todo, .noCursor))
                } else if c.touchSeen {
                    steps.append(.init(.ok, .touchReceived))
                } else {
                    steps.append(.init(.wait, .swipeThisRemote))
                }
                if case .percent = remote.battery {
                    steps.append(.init(remote.battery.isLow ? .warn : .ok, .battery(remote.battery)))
                } else {
                    steps.append(.init(.todo, .battery(.unavailable)))
                }
            }
            return Row(id: remote.id, model: remote.model, ordinal: ordinals[remote.id], isExpanded: expanded,
                       isReady: missing.isEmpty, missing: missing, battery: remote.battery,
                       drivesCursor: remote.id == cursorDevice, steps: steps)
        }
        readyCount = rows.filter(\.isReady).count
    }
}
