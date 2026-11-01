import Foundation

/// Trackpad scroll speed (General settings). The rawValue is what UserDefaults stores.
public enum ScrollSpeed: String, CaseIterable {
    case slow = "Slow"
    case medium = "Medium"
    case fast = "Fast"

    /// Scroll pixels per normalized trackpad unit.
    public var scale: Double {
        switch self {
        case .slow: return 150
        case .medium: return 300
        case .fast: return 500
        }
    }
}

/// What the remote's volume + / − do (FEAT-10, D8). Global: not part of any mapping profile.
public enum VolumeKeyMode: String, CaseIterable {
    /// Run their mappings; the Mac's volume is kept (AVRCP changes are reverted). The default.
    case mappings
    /// Adjust the Mac's volume; their mappings (in every profile) do not run meanwhile.
    case system
}

/// The settings next to the mappings: tap to click, scroll speed, distance per direction click.
/// `factory` is the one definition of their defaults (ARCH-03): first launch and "Reset to
/// Defaults" both use it, as they use `MappingLayer.factory` for the mappings.
public struct WandTunables: Equatable {
    public static let dpadStepRange: ClosedRange<Double> = 5...80
    public static let factory = WandTunables()

    public var tapToClick: Bool
    public var scrollSpeed: ScrollSpeed
    /// Points the cursor moves per direction click mapped to a cursor move.
    public var dpadStep: Double
    public var volumeKeys: VolumeKeyMode

    public init(tapToClick: Bool = true, scrollSpeed: ScrollSpeed = .medium, dpadStep: Double = 20,
                volumeKeys: VolumeKeyMode = .mappings) {
        self.tapToClick = tapToClick
        self.scrollSpeed = scrollSpeed
        self.dpadStep = min(max(dpadStep, Self.dpadStepRange.lowerBound), Self.dpadStepRange.upperBound)
        self.volumeKeys = volumeKeys
    }

    public enum Key {
        public static let tapToClick = "tapToClickEnabled"
        public static let scrollSpeed = "scrollSpeed"
        public static let dpadStep = "dpadStep"
        /// FEAT-10: "mappings" / "system".
        public static let volumeKeys = "remoteVolumeKeys"
    }

    /// Read from stored values; anything missing or invalid falls back to the factory value.
    public static func load(tapToClick: Bool?, scrollSpeed: String?, dpadStep: Double?, volumeKeys: String? = nil) -> WandTunables {
        WandTunables(tapToClick: tapToClick ?? factory.tapToClick,
                     scrollSpeed: scrollSpeed.flatMap(ScrollSpeed.init(rawValue:)) ?? factory.scrollSpeed,
                     dpadStep: dpadStep ?? factory.dpadStep,
                     volumeKeys: volumeKeys.flatMap(VolumeKeyMode.init(rawValue:)) ?? factory.volumeKeys)
    }
}

extension MappingLayer {
    /// Factory mappings: first launch and "Reset to Defaults" (ARCH-03).
    public static let factory = MappingLayer()

    /// The factory single-click action of a button ("Default: Space" in the inspector).
    public static func factoryAction(for target: MappingTarget) -> RemoteAction {
        switch target {
        case .button(let key): return factory.buttonMappings[key] ?? .none
        case .doubleClick(let key): return factory.doubleClickMappings[key] ?? .none
        }
    }
}
