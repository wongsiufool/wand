import XCTest
import WandCore

/// Panel banner fix: the remote picture shrinks to the canvas height, and clicks are mapped
/// back through the same transform.
final class CanvasFitTests: XCTestCase {
    func testNoScalingWhenThereIsRoom() {
        let fit = CanvasFit(viewWidth: 700, viewHeight: 680, designHeight: 680)
        XCTAssertEqual(fit.scale, 1)
        XCTAssertEqual(fit.viewPoint(CGPoint(x: 123, y: 456)), CGPoint(x: 123, y: 456))
        XCTAssertEqual(CanvasFit(viewWidth: 700, viewHeight: 900, designHeight: 680).scale, 1, "never scaled up")
    }

    func testBannerHeightScalesTheWholePictureIntoTheCanvas() {
        let design: CGFloat = 680
        let fit = CanvasFit(viewWidth: 700, viewHeight: design - 40, designHeight: design)
        XCTAssertEqual(fit.scale, 640 / 680, accuracy: 1e-9)
        // The design's bottom edge lands exactly on the canvas's bottom edge.
        XCTAssertEqual(fit.viewPoint(CGPoint(x: 350, y: design)).y, 640, accuracy: 1e-9)
        // The top edge and the horizontal center stay put.
        XCTAssertEqual(fit.viewPoint(CGPoint(x: 350, y: 0)), CGPoint(x: 350, y: 0))
    }

    func testHitTestingRoundTrips() {
        let fit = CanvasFit(viewWidth: 768, viewHeight: 600, designHeight: 680)
        for p in [CGPoint(x: 0, y: 0), CGPoint(x: 384, y: 300), CGPoint(x: 700, y: 650), CGPoint(x: 12.5, y: 99)] {
            let back = fit.designPoint(fit.viewPoint(p))
            XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        }
    }

    /// A click on a scaled button's drawn position hits that button's design rect, and a click
    /// where the button would be unscaled (now below / beside it) does not.
    func testClicksFollowTheScaledButtons() {
        let fit = CanvasFit(viewWidth: 768, viewHeight: 612, designHeight: 680)   // scale 0.9
        let button = CGRect(x: 500, y: 600, width: 50, height: 50)               // near the bottom
        let drawn = fit.viewRect(button)
        XCTAssertTrue(button.contains(fit.designPoint(CGPoint(x: drawn.midX, y: drawn.midY))))
        XCTAssertFalse(button.contains(fit.designPoint(CGPoint(x: button.midX, y: button.midY))))
        XCTAssertLessThanOrEqual(drawn.maxY, 612)
    }
}
