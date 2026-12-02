import CoreGraphics

/// M2.6 Tier 1 — the quick-look popover's ANCHOR MATH (pure, portable,
/// unit-tested — the same seam discipline as `GraphViewport`/`PanSession`).
///
/// The popover must spawn AT the clicked node. The "spawns from the top of
/// the window" report convicted the wiring, not the math: the popover had
/// attached to a view whose frame was the whole canvas (see
/// `GraphView.quickLookAnchor`). This type is the ONE seam between the
/// node's layout position and the anchor view's container-local point:
///
///     layout position (graph space)
///         -- GraphViewport.toView -->
///     anchor point (canvas-local space — the space the anchor's overlay
///         shares with the Canvas the node DRAWS in)
///
/// The anchor view is a 2×2 transparent rectangle centered on that point;
/// the native `.popover` attaches to IT (never to a layout wrapper), so the
/// arrow points at the node with edge-aware flipping, and pan/zoom move the
/// point so the popover follows the node.
struct QuickLookAnchor {
    /// The anchor view's size: big enough to host the popover, small enough
    /// to stay invisible (it is transparent) and to pin the arrow's target
    /// to the node.
    static let size = CGSize(width: 2, height: 2)

    /// The anchor view's CENTER in the container space the viewport
    /// transform produces (canvas-local — the overlay's space).
    ///
    /// The coordinate-space contract: the anchor point must be computed in
    /// the SAME space the anchor view is `.position`ed in, and must be the
    /// exact point the canvas DRAWS the node at — any divergence (window-
    /// local vs canvas-local vs screen-global) parks the popover away from
    /// the node, increasingly so at non-identity zoom/pan.
    static func point(layoutPosition: CGPoint, viewport: GraphViewport) -> CGPoint {
        viewport.toView(layoutPosition)
    }

    /// The anchor view's rect in canvas-local space (2×2, centered on the
    /// point) — what `.position` places, and what the evidence trace's
    /// `quicklook.anchor` frame reports (in global coordinates).
    static func rect(layoutPosition: CGPoint, viewport: GraphViewport) -> CGRect {
        let center = point(layoutPosition: layoutPosition, viewport: viewport)
        return CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}
