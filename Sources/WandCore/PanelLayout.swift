import CoreGraphics

// ARCH-08: geometry and layout rules of the remote panel (design v23 ①). Pure values, so the
// scale formula, the label positions, keyboard navigation and the window breakpoints are
// unit-tested; the App only draws what these produce.

/// The two remote outlines the panel draws: the first generation (A1513) and the second /
/// third generation (A2540 / A2854), which share a shape.
public enum RemoteOutline: Equatable {
    case gen1, gen23

    public init(model: AppleRemoteModel) {
        self = model.isFirstGeneration ? .gen1 : .gen23
    }
}

/// One control drawn on the remote, in remote coordinates (points at scale 1, y down).
public struct RemoteKeyShape: Equatable {
    public enum Kind: Equatable {
        /// Round key (46 × 46), or the small power key.
        case round
        /// The side Siri key of the 2nd / 3rd generation.
        case side
        /// One half of the volume rocker.
        case rockerTop, rockerBottom
        /// A direction click on the trackpad ring / surface.
        case ring
        /// The trackpad center press (click / drag; not mappable).
        case center
    }

    public let key: String
    public let rect: CGRect
    public let kind: Kind

    public var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}

/// A label next to the remote: its row is at `y` (remote coordinates) and its leader line ends
/// at `anchorX` on the remote.
public struct RemoteCallout: Equatable {
    public enum Side: Equatable { case left, right }

    public let key: String
    public let y: CGFloat
    public let anchorX: CGFloat
    public let side: Side
}

public struct RemoteGeometry: Equatable {
    public let outline: RemoteOutline
    public let size: CGSize
    public let cornerRadius: CGFloat
    public let keys: [RemoteKeyShape]
    public let callouts: [RemoteCallout]
    /// The ring group (the four direction clicks share one bracketed label on the left).
    public let ringY: CGFloat
    public let ringAnchorX: CGFloat
    /// The touch area: the 2nd / 3rd gen ring, the 1st gen glass surface.
    public let touchArea: CGRect

    public static let ringKeys = ["dpadUp", "dpadDown", "dpadLeft", "dpadRight"]

    public static func of(_ outline: RemoteOutline) -> RemoteGeometry {
        switch outline {
        case .gen23: return gen23
        case .gen1: return gen1
        }
    }

    public func shape(_ key: String) -> RemoteKeyShape? { keys.first { $0.key == key } }

    private static let gen23 = RemoteGeometry(
        outline: .gen23, size: CGSize(width: 136, height: 520), cornerRadius: 34,
        keys: [
            RemoteKeyShape(key: "power", rect: CGRect(x: 97, y: 17, width: 22, height: 22), kind: .round),
            RemoteKeyShape(key: "siri", rect: CGRect(x: 133, y: 166, width: 6, height: 48), kind: .side),
            RemoteKeyShape(key: "dpadUp", rect: CGRect(x: 58, y: 74, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadDown", rect: CGRect(x: 58, y: 162, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadLeft", rect: CGRect(x: 14, y: 118, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadRight", rect: CGRect(x: 102, y: 118, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "select", rect: CGRect(x: 39, y: 99, width: 58, height: 58), kind: .center),
            RemoteKeyShape(key: "menu", rect: CGRect(x: 15, y: 229, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "tv", rect: CGRect(x: 75, y: 229, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "playPause", rect: CGRect(x: 15, y: 291, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "volumeUp", rect: CGRect(x: 75, y: 290, width: 46, height: 55), kind: .rockerTop),
            RemoteKeyShape(key: "volumeDown", rect: CGRect(x: 75, y: 345, width: 46, height: 55), kind: .rockerBottom),
            RemoteKeyShape(key: "mute", rect: CGRect(x: 15, y: 353, width: 46, height: 46), kind: .round),
        ],
        callouts: [
            RemoteCallout(key: "power", y: 28, anchorX: 119, side: .right),
            RemoteCallout(key: "siri", y: 190, anchorX: 140, side: .right),
            RemoteCallout(key: "tv", y: 252, anchorX: 121, side: .right),
            RemoteCallout(key: "volumeUp", y: 314, anchorX: 121, side: .right),
            RemoteCallout(key: "volumeDown", y: 376, anchorX: 121, side: .right),
            RemoteCallout(key: "menu", y: 252, anchorX: 15, side: .left),
            RemoteCallout(key: "playPause", y: 314, anchorX: 15, side: .left),
            RemoteCallout(key: "mute", y: 376, anchorX: 15, side: .left),
        ],
        ringY: 128, ringAnchorX: 9, touchArea: CGRect(x: 9, y: 69, width: 118, height: 118))

    private static let gen1 = RemoteGeometry(
        outline: .gen1, size: CGSize(width: 140, height: 470), cornerRadius: 26,
        keys: [
            RemoteKeyShape(key: "dpadUp", rect: CGRect(x: 60, y: 16, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadDown", rect: CGRect(x: 60, y: 180, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadLeft", rect: CGRect(x: 14, y: 98, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "dpadRight", rect: CGRect(x: 106, y: 98, width: 20, height: 20), kind: .ring),
            RemoteKeyShape(key: "select", rect: CGRect(x: 42, y: 80, width: 56, height: 56), kind: .center),
            RemoteKeyShape(key: "menu", rect: CGRect(x: 17, y: 227, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "tv", rect: CGRect(x: 77, y: 227, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "siri", rect: CGRect(x: 17, y: 289, width: 46, height: 46), kind: .round),
            RemoteKeyShape(key: "volumeUp", rect: CGRect(x: 77, y: 289, width: 46, height: 55), kind: .rockerTop),
            RemoteKeyShape(key: "volumeDown", rect: CGRect(x: 77, y: 344, width: 46, height: 55), kind: .rockerBottom),
            RemoteKeyShape(key: "playPause", rect: CGRect(x: 17, y: 351, width: 46, height: 46), kind: .round),
        ],
        callouts: [
            RemoteCallout(key: "tv", y: 250, anchorX: 123, side: .right),
            RemoteCallout(key: "volumeUp", y: 312, anchorX: 123, side: .right),
            RemoteCallout(key: "volumeDown", y: 374, anchorX: 123, side: .right),
            RemoteCallout(key: "menu", y: 250, anchorX: 17, side: .left),
            RemoteCallout(key: "siri", y: 312, anchorX: 17, side: .left),
            RemoteCallout(key: "playPause", y: 374, anchorX: 17, side: .left),
        ],
        ringY: 108, ringAnchorX: 8, touchArea: CGRect(x: 8, y: 8, width: 124, height: 200))
}

/// Where everything of the diagram goes in the content view (flipped, y down), for a content
/// area of `contentSize` (which includes the 52 pt toolbar band at its top).
public struct DiagramLayout: Equatable {
    // Design v23 §2 / §3.
    public static let toolbarHeight: CGFloat = 52
    public static let contextRowHeight: CGFloat = 44
    public static let legendHeight: CGFloat = 48
    public static let labelColumnWidth: CGFloat = 200
    public static let sideMargin: CGFloat = 48
    public static let minScale: CGFloat = 0.72
    /// Remote top at scale 1: toolbar + 64.
    public static let preferredTop: CGFloat = 116
    /// A label: name row 16 + gap 4 + chip row 22.
    public static let labelHeight: CGFloat = 42
    /// The context row (remote picker, or the permission banner that replaces it — v23).
    public static let contextRowFrameY: CGFloat = 58

    /// Each extra legend line reserves this much more at the bottom (v2.3 P5).
    public static let legendLineHeight: CGFloat = 18

    public let geometry: RemoteGeometry
    public let contentSize: CGSize
    /// Lines the legend takes (it wraps to two when the hint and the items do not fit one).
    public let legendLines: Int
    /// s = clamp(min((W − 2×200 − 2×48) ÷ remote width, (H − 52 − 44 − 48 − 18 × extra legend
    /// lines) ÷ remote height), 0.72, 1). The permission banner takes the context row's place,
    /// so it does not enter the formula.
    public let scale: CGFloat
    /// The remote's frame in the content view.
    public let remoteFrame: CGRect

    public init(geometry: RemoteGeometry, contentSize: CGSize, legendLines: Int = 1) {
        self.geometry = geometry
        self.contentSize = contentSize
        self.legendLines = max(1, legendLines)
        let raw = Self.rawScale(geometry: geometry, contentSize: contentSize, legendLines: self.legendLines)
        scale = min(max(raw, Self.minScale), 1)
        let width = geometry.size.width * scale
        let height = geometry.size.height * scale
        // Top-anchored at 116 like the design; pulled up (never above the context row) when
        // the remote would run into the legend.
        let lowest = Self.toolbarHeight + Self.contextRowHeight
        let available = contentSize.height - lowest - Self.bottomReserve(legendLines: self.legendLines)
        let top = max(lowest, min(Self.preferredTop, lowest + available - height))
        remoteFrame = CGRect(x: (contentSize.width / 2 - width / 2).rounded(), y: top, width: width, height: height)
    }

    static func bottomReserve(legendLines: Int) -> CGFloat {
        legendHeight + CGFloat(max(1, legendLines) - 1) * legendLineHeight
    }

    public static func rawScale(geometry: RemoteGeometry, contentSize: CGSize, legendLines: Int = 1) -> CGFloat {
        let byWidth = (contentSize.width - 2 * labelColumnWidth - 2 * sideMargin) / geometry.size.width
        let byHeight = (contentSize.height - toolbarHeight - contextRowHeight - bottomReserve(legendLines: legendLines))
            / geometry.size.height
        return min(byWidth, byHeight)
    }

    /// v2.3 P4: whether the laid-out diagram does not fit — the remote, a label or a chip is
    /// clipped by the diagram area, or two labels overlap. Only this shows "switch to the
    /// list"; s reaching 0.72 alone does not.
    public var overflows: Bool {
        let area = CGRect(x: 0, y: Self.toolbarHeight + Self.contextRowHeight, width: contentSize.width,
                          height: contentSize.height - Self.toolbarHeight - Self.contextRowHeight
                              - Self.bottomReserve(legendLines: legendLines) + 8)
        var blocks = geometry.callouts.map(labelFrame) + [ringLabelFrame]
        if blocks.contains(where: { !area.contains($0) }) || !area.contains(remoteFrame) { return true }
        blocks.append(remoteFrame)
        for (i, a) in blocks.enumerated() {
            for b in blocks[(i + 1)...] where a.insetBy(dx: 0.5, dy: 0.5).intersects(b.insetBy(dx: 0.5, dy: 0.5)) {
                return true
            }
        }
        return false
    }

    /// A remote-coordinate point in the content view.
    public func point(_ p: CGPoint) -> CGPoint {
        CGPoint(x: remoteFrame.minX + p.x * scale, y: remoteFrame.minY + p.y * scale)
    }

    public func rect(_ r: CGRect) -> CGRect {
        CGRect(x: remoteFrame.minX + r.minX * scale, y: remoteFrame.minY + r.minY * scale,
               width: r.width * scale, height: r.height * scale)
    }

    /// The label block of a callout: 200 wide, left of the remote (right-aligned) or right of it.
    /// Label text does not scale with s (design §3); only positions do.
    public func labelFrame(_ callout: RemoteCallout) -> CGRect {
        let y = (remoteFrame.minY + callout.y * scale).rounded() - 8
        switch callout.side {
        case .left:
            return CGRect(x: leftLabelEdge - Self.labelColumnWidth, y: y, width: Self.labelColumnWidth, height: Self.labelHeight)
        case .right:
            return CGRect(x: rightLabelStart, y: y, width: Self.labelColumnWidth, height: Self.labelHeight)
        }
    }

    /// Leader line of a callout: from the label column to the anchor on the remote, at the
    /// label's name row.
    public func leader(_ callout: RemoteCallout) -> (from: CGPoint, to: CGPoint) {
        let y = (remoteFrame.minY + callout.y * scale).rounded()
        let anchor = CGPoint(x: (remoteFrame.minX + callout.anchorX * scale).rounded(), y: y)
        switch callout.side {
        case .left: return (CGPoint(x: leftLabelEdge + 4, y: y), anchor)
        case .right: return (CGPoint(x: rightLabelStart - 4, y: y), anchor)
        }
    }

    /// The ring group's label block (title + four rows of 22 + gaps), left of the remote.
    public var ringLabelFrame: CGRect {
        let y = (remoteFrame.minY + geometry.ringY * scale).rounded()
        return CGRect(x: leftLabelEdge - Self.labelColumnWidth, y: y - 70, width: Self.labelColumnWidth, height: 16 + 4 * 26)
    }

    /// One row of the ring group (0...3, in `RemoteGeometry.ringKeys` order).
    public func ringRowFrame(_ index: Int) -> CGRect {
        let block = ringLabelFrame
        return CGRect(x: block.minX, y: block.minY + 20 + CGFloat(index) * 26, width: block.width, height: 22)
    }

    public var ringLeader: (from: CGPoint, to: CGPoint) {
        let y = (remoteFrame.minY + geometry.ringY * scale).rounded()
        return (CGPoint(x: leftLabelEdge + 10, y: y), CGPoint(x: (remoteFrame.minX + geometry.ringAnchorX * scale).rounded(), y: y))
    }

    public var leftLabelEdge: CGFloat { remoteFrame.minX - 24 }
    public var rightLabelStart: CGFloat { (remoteFrame.minX + (geometry.size.width + 4) * scale).rounded() + 22 }

    /// The legend at the bottom of the content area (one or two lines).
    public var legendFrame: CGRect {
        let height = 18 + CGFloat(legendLines - 1) * Self.legendLineHeight
        return CGRect(x: 20, y: contentSize.height - 16 - height, width: max(0, contentSize.width - 40), height: height)
    }

    /// Where a key can be clicked: its shape (at least 44 × 44, design §2), its label, and for
    /// the ring keys their row in the ring group.
    public func hitFrames(for key: String) -> [CGRect] {
        var frames: [CGRect] = []
        if let shape = geometry.shape(key) {
            frames.append(rect(shape.rect).ensuring(minimum: 44))
        }
        if let callout = geometry.callouts.first(where: { $0.key == key }) { frames.append(labelFrame(callout)) }
        if let index = RemoteGeometry.ringKeys.firstIndex(of: key) { frames.append(ringRowFrame(index)) }
        return frames
    }

    /// The accessibility frame of a key: its shape and label together.
    public func accessibilityFrame(for key: String) -> CGRect {
        hitFrames(for: key).reduce(CGRect.null) { $0.union($1) }
    }

    /// The key under a point: labels first (that is what people aim for), then the smallest
    /// shape (a direction click inside the ring wins over the center press).
    public func key(at point: CGPoint) -> String? {
        for callout in geometry.callouts where labelFrame(callout).contains(point) { return callout.key }
        for (i, key) in RemoteGeometry.ringKeys.enumerated() where ringRowFrame(i).contains(point) { return key }
        let shapes = geometry.keys.sorted { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        return shapes.first { rect($0.rect).insetBy(dx: -4, dy: -4).contains(point) }?.key
    }
}

private extension CGRect {
    func ensuring(minimum side: CGFloat) -> CGRect {
        insetBy(dx: -max(0, side - width) / 2, dy: -max(0, side - height) / 2)
    }
}

/// Keyboard movement between the keys of the diagram (design §5): Tab / Shift-Tab in a fixed
/// order, arrow keys spatially.
public enum DiagramNavigation {
    public enum Direction: Equatable { case up, down, left, right }

    /// The fixed order, shared with the list view; keys the outline lacks are skipped.
    public static let order = ["playPause", "menu", "tv", "siri", "volumeUp", "volumeDown", "mute", "power",
                               "dpadUp", "dpadDown", "dpadLeft", "dpadRight", "select"]

    public static func keys(of geometry: RemoteGeometry) -> [String] {
        order.filter { geometry.shape($0) != nil }
    }

    /// Next (or previous) key in the fixed order; nil past either end, so focus can leave the view.
    public static func step(from key: String?, forward: Bool, in geometry: RemoteGeometry) -> String? {
        let keys = keys(of: geometry)
        guard let key = key, let index = keys.firstIndex(of: key) else { return forward ? keys.first : keys.last }
        let next = index + (forward ? 1 : -1)
        return keys.indices.contains(next) ? keys[next] : nil
    }

    /// The nearest key in a direction: within 60° of it, by distance with a penalty for being
    /// off-axis. nil when there is nothing that way (the selection stays).
    public static func move(from key: String, _ direction: Direction, in geometry: RemoteGeometry) -> String? {
        guard let origin = geometry.shape(key)?.center else { return nil }
        let axis: CGPoint
        switch direction {
        case .up: axis = CGPoint(x: 0, y: -1)
        case .down: axis = CGPoint(x: 0, y: 1)
        case .left: axis = CGPoint(x: -1, y: 0)
        case .right: axis = CGPoint(x: 1, y: 0)
        }
        var best: (key: String, cost: CGFloat)?
        for shape in geometry.keys where shape.key != key {
            let dx = shape.center.x - origin.x, dy = shape.center.y - origin.y
            let along = dx * axis.x + dy * axis.y
            guard along > 0.5 else { continue }
            let across = abs(dx * axis.y - dy * axis.x)
            guard across <= along * 1.732 else { continue }          // within 60°
            let cost = along + 2 * across
            if best.map({ cost < $0.cost }) ?? true { best = (shape.key, cost) }
        }
        return best?.key
    }
}

/// Window size and the width breakpoints of the panel (design §2 / §3).
public enum PanelWindowMetrics {
    public static let defaultSize = CGSize(width: 1180, height: 760)
    public static let minimumSize = CGSize(width: 860, height: 580)

    /// The default size, shrunk to fit the screen's visible frame (minus a margin), never below
    /// the minimum (13-inch screens: ARCH-08).
    public static func initialSize(visibleFrame: CGSize, margin: CGFloat = 40) -> CGSize {
        CGSize(width: max(minimumSize.width, min(defaultSize.width, visibleFrame.width - margin)),
               height: max(minimumSize.height, min(defaultSize.height, visibleFrame.height - margin)))
    }

    public struct Columns: Equatable {
        public var sidebarVisible: Bool
        public var sidebarWidth: CGFloat
        public var inspectorWidth: CGFloat

        public init(sidebarVisible: Bool, sidebarWidth: CGFloat, inspectorWidth: CGFloat) {
            self.sidebarVisible = sidebarVisible
            self.sidebarWidth = sidebarWidth
            self.inspectorWidth = inspectorWidth
        }
    }

    /// ≥ 1100: sidebar 216 + inspector 300; 980–1100: 200 + 280; below 980 the sidebar
    /// collapses and the inspector is 280.
    public static func columns(forWindowWidth width: CGFloat) -> Columns {
        if width >= 1100 { return Columns(sidebarVisible: true, sidebarWidth: 216, inspectorWidth: 300) }
        if width >= 980 { return Columns(sidebarVisible: true, sidebarWidth: 200, inspectorWidth: 280) }
        return Columns(sidebarVisible: false, sidebarWidth: 200, inspectorWidth: 280)
    }
}

/// Where the action picker pops up (design v2.3 F4), in window-content coordinates, y down.
/// Below the action button when 360 pt fit there, else above it, else to its left; never
/// over the toolbar or past the window's bottom edge.
public enum PickerPlacement {
    public enum Direction: Equatable { case below, above, left }

    public struct Result: Equatable {
        public let direction: Direction
        public let height: CGFloat

        public init(direction: Direction, height: CGFloat) {
            self.direction = direction
            self.height = height
        }
    }

    public static let maximumHeight: CGFloat = 540
    public static let minimumHeight: CGFloat = 360
    public static let width: CGFloat = 420
    static let margin: CGFloat = 12
    static let sideMargin: CGFloat = 8

    /// Design v25: NSPopover centers itself on the positioning rect, so a picker opening below
    /// or above gets a 1 pt rect at this x (window-content coordinates): the button's middle,
    /// moved left as far as needed to keep the popover 8 pt inside the content's right edge
    /// (and its left edge), but never off the button — the arrow still points at it.
    public static func arrowX(button: CGRect, contentWidth: CGFloat, popoverWidth: CGFloat = width) -> CGFloat {
        let half = popoverWidth / 2 + sideMargin
        let x = min(max(button.midX, half), contentWidth - half)
        return min(max(x, button.minX + 1), button.maxX - 1)
    }

    /// `button`: the action button's frame; `toolbarBottom`: the toolbar's lower edge;
    /// `contentHeight`: the window content's height.
    public static func place(button: CGRect, toolbarBottom: CGFloat, contentHeight: CGFloat) -> Result {
        let below = contentHeight - button.maxY - margin
        if below >= minimumHeight { return Result(direction: .below, height: min(maximumHeight, below)) }
        let above = button.minY - toolbarBottom - margin
        if above >= minimumHeight { return Result(direction: .above, height: min(maximumHeight, above)) }
        return Result(direction: .left, height: max(0, min(maximumHeight, contentHeight - toolbarBottom - margin)))
    }
}
