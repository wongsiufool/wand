import Foundation

/// Outputs that several remotes share — the mouse button the select key drags with, the
/// volume revert guard of each direction — held by `(DeviceID, button)` (CX-03, NFR-07).
/// Only the first holder's press and the last holder's release change the shared output, so
/// remote A releasing select never ends remote B's drag, and A disconnecting never disarms the
/// volume guard B is still holding.
public struct InputSharedHolds {
    private var holders: [String: Set<DeviceID>] = [:]

    public init() {}

    public func isHeld(_ output: String) -> Bool { !(holders[output]?.isEmpty ?? true) }

    public func holders(of output: String) -> Set<DeviceID> { holders[output] ?? [] }

    /// `device` presses `output`; true when it is the first holder (turn the output on).
    public mutating func press(_ output: String, device: DeviceID) -> Bool {
        let wasHeld = isHeld(output)
        holders[output, default: []].insert(device)
        return !wasHeld
    }

    /// `device` releases `output`; true when it was a holder and the last one (turn it off).
    public mutating func release(_ output: String, device: DeviceID) -> Bool {
        guard holders[output]?.remove(device) != nil else { return false }
        if holders[output]?.isEmpty == true {
            holders[output] = nil
            return true
        }
        return false
    }

    public mutating func removeAll() {
        holders.removeAll()
    }
}
