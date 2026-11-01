import CoreGraphics

/// Fits the remote picture of the panel into the space it gets (panel banner fix). The picture
/// is drawn in fixed "design" coordinates laid out for `designHeight`; when the canvas is
/// shorter (the permission banner pushes it down) it is scaled down uniformly, keeping its top
/// edge and horizontal center, so nothing is clipped. Never scaled up. Flipped coordinates
/// (y grows downwards), like the canvas view.
public struct CanvasFit: Equatable {
    public let scale: CGFloat
    /// The vertical line the picture shrinks towards (the canvas's horizontal center).
    public let anchorX: CGFloat

    public init(viewWidth: CGFloat, viewHeight: CGFloat, designHeight: CGFloat) {
        scale = designHeight > 0 && viewHeight > 0 ? min(1, viewHeight / designHeight) : 1
        anchorX = viewWidth / 2
    }

    /// Where a design point is drawn.
    public func viewPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: anchorX + (p.x - anchorX) * scale, y: p.y * scale)
    }

    /// The design point under a point of the view (for hit testing).
    public func designPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: anchorX + (p.x - anchorX) / scale, y: p.y / scale)
    }

    public func viewRect(_ r: CGRect) -> CGRect {
        let origin = viewPoint(r.origin)
        return CGRect(x: origin.x, y: origin.y, width: r.width * scale, height: r.height * scale)
    }
}
