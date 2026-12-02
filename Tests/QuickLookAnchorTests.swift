import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.6 — the Tier-1 quick-look popover's ANCHOR MATH (`QuickLookAnchor`):
/// the seam between a node's layout position and the anchor view's
/// container-local point. The "spawns from the top of the window" report
/// convicted the VIEW wiring (the popover attached to a full-canvas view),
/// not the math — but the math is what keeps the arrow ON the node at
/// identity AND non-identity zoom/pan, so it gets the PanSession seam
/// discipline: concrete pins at identity, zoom, and pan, the 1:1 pan carry
/// (the popover follows the pointer exactly), and the invariant that the
/// anchor point is the SAME point the canvas DRAWS the node at.
@Suite("Quick-look anchor math (the popover spawns at the node)")
struct QuickLookAnchorTests {

    // MARK: - Identity

    @Test func identityViewportAnchorsAtTheLayoutPosition() {
        let viewport = GraphViewport() // scale 1, pan 0
        let layout = CGPoint(x: 100, y: 60)
        #expect(QuickLookAnchor.point(layoutPosition: layout, viewport: viewport) == layout)
    }

    // MARK: - Non-identity zoom

    @Test func zoomScalesTheAnchorPointWithTheViewportTransform() {
        // p·scale + pan — the same transform the canvas draws with.
        let viewport = GraphViewport(scale: 2.5, pan: CGSize(width: 30, height: -20))
        let anchor = QuickLookAnchor.point(layoutPosition: CGPoint(x: 100, y: 60), viewport: viewport)
        #expect(anchor == CGPoint(x: 280, y: 130)) // 100·2.5+30, 60·2.5−20
    }

    // MARK: - Pan carries the anchor 1:1 (the popover follows the node)

    @Test func panCarriesTheAnchorExactlyWithThePointerAtAnyZoom() {
        for scale in [CGFloat(0.05), 0.3, 1, 2.5, 8] {
            let base = GraphViewport(scale: scale, pan: CGSize(width: 100, height: 80))
            let layout = CGPoint(x: 240, y: 130)
            let before = QuickLookAnchor.point(layoutPosition: layout, viewport: base)
            let after = QuickLookAnchor.point(
                layoutPosition: layout,
                viewport: base.panned(by: CGSize(width: 40, height: -10))
            )
            // Exactly the pointer's motion at every zoom (a zoom-scaled drift
            // would park the popover off the node after a pan).
            #expect(after.x - before.x == 40, "scale \(scale)")
            #expect(after.y - before.y == -10, "scale \(scale)")
        }
    }

    // MARK: - Zoom anchored at the node keeps the arrow on the node

    @Test func zoomCenteredOnTheNodeKeepsItsAnchorPointFixed() {
        let layout = CGPoint(x: 240, y: 130)
        let viewport = GraphViewport(scale: 0.5, pan: CGSize(width: 60, height: 40))
        let anchor = QuickLookAnchor.point(layoutPosition: layout, viewport: viewport)
        // Wheel/pinch zoom anchored AT the node leaves the popover's target
        // where it was (the `zoomed(around:)` contract, exercised through the
        // anchor seam).
        let zoomed = viewport.zoomed(by: 2, around: anchor)
        let after = QuickLookAnchor.point(layoutPosition: layout, viewport: zoomed)
        #expect(abs(after.x - anchor.x) < 1e-9)
        #expect(abs(after.y - anchor.y) < 1e-9)
    }

    // MARK: - The anchor view's rect (what .position places)

    @Test func anchorRectIsATwoByTwoCenteredOnThePoint() {
        let viewport = GraphViewport(scale: 2, pan: CGSize(width: 20, height: 10))
        let rect = QuickLookAnchor.rect(layoutPosition: CGPoint(x: 50, y: 30), viewport: viewport)
        #expect(rect.size == CGSize(width: 2, height: 2))
        #expect(rect.midX == 120 && rect.midY == 70) // 50·2+20, 30·2+10
        #expect(rect.minX == 119 && rect.minY == 69)
    }

    // MARK: - THE coordinate-space pin

    @Test func anchorPointIsTheExactPointTheCanvasDrawsTheNodeAt() {
        // The anchor must share ONE transform with the canvas draw path —
        // the divergence class behind every misplaced-anchoring report. If
        // the anchor math ever picks up a different space (window-local,
        // screen-global, an extra offset), this convicts before the user
        // has to.
        let layout = CGPoint(x: 137.5, y: -42)
        for viewport in [
            GraphViewport(),
            GraphViewport(scale: 0.3, pan: CGSize(width: 100, height: 80)),
            GraphViewport(scale: 2.5, pan: CGSize(width: -40, height: 15)),
        ] {
            #expect(
                QuickLookAnchor.point(layoutPosition: layout, viewport: viewport)
                    == viewport.toView(layout),
                "scale \(viewport.scale)"
            )
        }
    }
}
