import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.5a — `GraphViewport`: the ONE source of truth for zoom + pan state.
/// Every input modality (zoom slider, −/+ buttons, ⌘+/⌘− keyboard zoom, the
/// scroll wheel, pinch, ⌘0 fit, drag-pan) drives this single pure value type.
///
/// The pan tests pin the first user's live report ("I tried to pan by clicking
/// and dragging and it ended up flinging the graph way out of view"):
/// - **1:1 direct manipulation** — a drag of N screen points moves the view
///   exactly N points, at identity AND non-identity zoom, with no residual
///   momentum (pan is a pure function of anchor + deltas).
/// - **Rubber-band clamping** — the content can never be panned fully out of
///   the viewport; past the free range the motion is damped and capped.
/// - **Hit-radius correctness** — the M2 flat 12pt hit floor made nodes at the
///   real graph's auto-fit zoom (~0.3, drawn radius 3pt) hit-testable at 4×
///   their drawn size, so nearly every canvas drag started "on a node" and
///   dragged the node (a mega-hub, visually "the graph") instead of panning.
@Suite("Graph viewport (pan/zoom source of truth)")
struct GraphViewportTests {
    // MARK: - Pan correctness (the fling fix)

    @Test func panIsOneToOneAtIdentityZoom() {
        let base = GraphViewport()
        #expect(base.scale == 1)
        #expect(base.pan == .zero)

        // A drag of 120×−40 screen points moves the view exactly 120×−40 points.
        let panned = base.panned(by: CGSize(width: 120, height: -40))
        #expect(panned.pan == CGSize(width: 120, height: -40))
        // The content point under the origin follows the pointer exactly.
        #expect(panned.toView(CGPoint(x: 0, y: 0)) == CGPoint(x: 120, y: -40))
    }

    @Test func panIsOneToOneAtNonIdentityZoom() {
        for scale in [CGFloat(0.05), 0.3, 1.0, 2.5, 8] {
            let base = GraphViewport(scale: scale)
            let panned = base.panned(by: CGSize(width: 100, height: 50))
            // NOT divided by the zoom (the drag would fall short of the
            // pointer) and NOT multiplied by it (a "fling"): exactly the
            // pointer's motion at every zoom level.
            #expect(panned.pan == CGSize(width: 100, height: 50), "scale \(scale)")
            #expect(panned.scale == scale, "pan never changes the zoom")
        }
    }

    @Test func panHasNoResidualMomentum() {
        let base = GraphViewport()
        // Pan is a pure function of anchor + deltas — no velocity term.
        #expect(base.panned(by: .zero) == base)
        let a = CGSize(width: 30, height: 10)
        let b = CGSize(width: -70, height: 25)
        #expect(
            base.panned(by: a).panned(by: b)
                == base.panned(by: CGSize(width: a.width + b.width, height: a.height + b.height))
        )
        // A fast flick and a slow crawl over the same distance land identically.
        #expect(
            base.panned(by: CGSize(width: 500, height: 0))
                == base.panned(by: CGSize(width: 250, height: 0)).panned(by: CGSize(width: 250, height: 0))
        )
    }

    // MARK: - Rubber-band clamping (pan can never lose the graph)

    /// The drawn content and canvas the axis math is calibrated against:
    /// the real graph's laid-out content (1000×800 output canvas) at the
    /// auto-fit zoom in a typical window.
    private let content = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let canvas = CGSize(width: 800, height: 600)

    @Test func rubberBandedPanNeverLosesTheContent() {
        let base = GraphViewport(scale: 0.3, pan: CGSize(width: 100, height: 80))
        let free = GraphViewport.freePanRange(contentBounds: content, scale: 0.3, canvasSize: canvas)
        for delta in [
            CGSize(width: 1e6, height: 0), CGSize(width: -1e6, height: 0),
            CGSize(width: 0, height: 1e6), CGSize(width: 0, height: -1e6),
            CGSize(width: 1e6, height: 1e6),
        ] {
            let panned = base.panned(by: delta, rubberBanding: content, in: canvas)
            // The transformed content still intersects the viewport.
            let rect = CGRect(
                x: content.minX * panned.scale + panned.pan.width,
                y: content.minY * panned.scale + panned.pan.height,
                width: content.width * panned.scale,
                height: content.height * panned.scale
            )
            #expect(rect.intersects(CGRect(origin: .zero, size: canvas)), "delta \(delta)")
            // And the overshoot past the free range is damped + capped.
            #expect(panned.pan.width <= free.hiX + free.rubberX * GraphViewport.rubberBandDamping + 1e-6)
            #expect(panned.pan.width >= free.loX - free.rubberX * GraphViewport.rubberBandDamping - 1e-6)
            #expect(panned.pan.height <= free.hiY + free.rubberY * GraphViewport.rubberBandDamping + 1e-6)
            #expect(panned.pan.height >= free.loY - free.rubberY * GraphViewport.rubberBandDamping - 1e-6)
        }
    }

    @Test func rubberBandedPanIsExactInsideTheFreeRange() {
        // Inside the free range the rubber band is invisible: exact 1:1 pan.
        let base = GraphViewport(scale: 0.3, pan: CGSize(width: 100, height: 80))
        let raw = base.panned(by: CGSize(width: 20, height: -30))
        #expect(base.panned(by: CGSize(width: 20, height: -30), rubberBanding: content, in: canvas) == raw)
    }

    @Test func rubberBandResistsPastTheEdge() {
        // Panning past the free range still follows the pointer direction,
        // but moves the content LESS than the pointer (damped resistance).
        let base = GraphViewport(scale: 0.3, pan: CGSize(width: 100, height: 80))
        let past = base.panned(by: CGSize(width: 5000, height: 0), rubberBanding: content, in: canvas)
        #expect(past.pan.width > base.pan.width, "still follows the pointer")
        #expect(past.pan.width < base.pan.width + 5000, "but damped")
    }

    @Test func clampedSnapsRubberBandedPanBackIntoTheFreeRange() {
        // After any zoom/recenter, `clamped` guarantees the content sits within
        // the free range — the one-action way back even from a rubber-banded edge.
        let base = GraphViewport(scale: 0.3)
        let flung = base.panned(by: CGSize(width: 1e6, height: 1e6), rubberBanding: content, in: canvas)
        let free = GraphViewport.freePanRange(contentBounds: content, scale: 0.3, canvasSize: canvas)
        let clamped = flung.clamped(contentBounds: content, in: canvas)
        #expect(clamped.pan.width >= free.loX - 1e-6 && clamped.pan.width <= free.hiX + 1e-6)
        #expect(clamped.pan.height >= free.loY - 1e-6 && clamped.pan.height <= free.hiY + 1e-6)
    }

    // MARK: - Node-drag clamp (a hub can never be flung off screen)

    @Test func nodeDragCannotLeaveTheVisibleCanvas() {
        let viewport = GraphViewport(scale: 0.5, pan: CGSize(width: 50, height: 40))
        let canvas = CGSize(width: 800, height: 600)

        // A flung mega-hub clamps to the visible canvas (+ slop).
        let flung = viewport.clampedNode(CGPoint(x: 1e6, y: 1e6), in: canvas)
        let flungScreen = viewport.toView(flung)
        #expect(flungScreen.x <= canvas.width + 80 + 1e-6, "x = \(flungScreen.x)")
        #expect(flungScreen.y <= canvas.height + 80 + 1e-6, "y = \(flungScreen.y)")

        let flungBack = viewport.clampedNode(CGPoint(x: -1e6, y: -1e6), in: canvas)
        let flungBackScreen = viewport.toView(flungBack)
        #expect(flungBackScreen.x >= -80 - 1e-6)
        #expect(flungBackScreen.y >= -80 - 1e-6)

        // In-canvas positions pass through untouched (1:1 node drag).
        let inside = CGPoint(x: 300, y: 200)
        #expect(viewport.clampedNode(inside, in: canvas) == inside)

        // Degenerate canvas (unknown size): no clamp, no crash.
        let wild = CGPoint(x: 9e9, y: -9e9)
        #expect(viewport.clampedNode(wild, in: .zero) == wild)
    }

    // MARK: - Hit-test radius (the misclassification pin)

    @Test func hitRadiusTracksTheDrawnNodeRadius() {
        // At the real graph's auto-fit zoom (~0.3) nodes DRAW at 3pt but the
        // M2 flat floor hit-tested them at 12pt — 4× their drawn size, so a
        // mouse pan attempt near any node grabbed the node instead. The hit
        // radius must track the drawn radius plus a small pointer slop.
        #expect(GraphViewport.nodeRadius(at: 0.3) == 3)
        #expect(GraphViewport.hitRadius(nodeRadius: 3) <= 7)
        #expect(GraphViewport.hitRadius(nodeRadius: 3) < 12, "no flat 12pt floor")
        // Zoomed in, the tolerance stays small and proportional.
        #expect(GraphViewport.nodeRadius(at: 2) == 16)
        #expect(GraphViewport.hitRadius(nodeRadius: 16) == 20)
        // Super-nodes scale with their member count (capped at 3× the base).
        #expect(GraphViewport.superNodeRadius(memberCount: 1, at: 1) == 8)
        #expect(GraphViewport.superNodeRadius(memberCount: 5, at: 1) > 8)
        #expect(GraphViewport.superNodeRadius(memberCount: 5000, at: 1) <= 24)
    }

    // MARK: - Zoom (one source of truth for every input modality)

    @Test func zoomClampsToTheSupportedScaleRange() {
        #expect(GraphViewport(scale: 100).scale == GraphViewport.maximumScale)
        #expect(GraphViewport(scale: 0.0001).scale == GraphViewport.minimumScale)
        let base = GraphViewport(scale: 1)
        #expect(base.zoomed(by: 1e9, around: .zero).scale == GraphViewport.maximumScale)
        #expect(base.zoomed(by: 1e-9, around: .zero).scale == GraphViewport.minimumScale)
        // Clamping at the rails is a no-op: no further change.
        let atMax = GraphViewport(scale: GraphViewport.maximumScale)
        #expect(atMax.zoomed(by: 2, around: .zero) == atMax)
    }

    @Test func zoomAnchorKeepsThePointUnderThePointer() {
        let base = GraphViewport(scale: 0.5, pan: CGSize(width: 30, height: 20))
        let anchor = CGPoint(x: 200, y: 150)
        let under = base.toGraph(anchor)
        let zoomed = base.zoomed(by: 2.3, around: anchor)
        #expect(abs(zoomed.toView(under).x - anchor.x) < 1e-9)
        #expect(abs(zoomed.toView(under).y - anchor.y) < 1e-9)
    }

    /// THE zoom-state synchronization invariant: the slider/keyboard path
    /// (`zoomed(toScale:)`) and the wheel/pinch path (`zoomed(by:)`) produce
    /// the identical transform for the same target scale, so slider position
    /// ⇄ programmatic zoom ⇄ gesture-driven changes can never disagree.
    @Test func sliderProgrammaticAndGestureZoomAreIdentical() {
        let base = GraphViewport(scale: 0.4, pan: CGSize(width: 120, height: -60))
        let anchor = CGPoint(x: 311, y: 207)
        for target in [CGFloat(0.1), 0.25, 0.4, 1, 3, 8] {
            let byFactor = base.zoomed(by: target / base.scale, around: anchor)
            let toScale = base.zoomed(toScale: target, around: anchor)
            #expect(byFactor == toScale, "target \(target)")
        }
    }

    @Test func sliderPositionRoundTripsAcrossTheRange() {
        for scale in [CGFloat(0.05), 0.1, 0.3, 0.65, 1, 2.5, 8] {
            let position = GraphViewport.sliderPosition(forScale: scale)
            #expect(position >= 0 && position <= 1)
            let restored = GraphViewport.scale(forSliderPosition: position)
            #expect(abs(restored - scale) < 1e-9)
        }
        #expect(abs(GraphViewport.scale(forSliderPosition: 0) - GraphViewport.minimumScale) < 1e-12)
        #expect(abs(GraphViewport.scale(forSliderPosition: 1) - GraphViewport.maximumScale) < 1e-9)
    }

    // MARK: - Fit (⌘0) and Recenter

    @Test func fitCentersContentAndResetsTheScale() {
        let content = CGRect(x: 40, y: 50, width: 1000, height: 800)
        let canvas = CGSize(width: 800, height: 600)
        let fitted = GraphViewport.fitting(contentBounds: content, in: canvas)
        // min((800−80)/1000, (600−80)/800) = 0.65, capped at 1.
        #expect(abs(fitted.scale - 0.65) < 1e-9)
        // The content center lands exactly at the canvas center.
        let drawn = fitted.toView(CGPoint(x: content.midX, y: content.midY))
        #expect(abs(drawn.x - canvas.width / 2) < 1e-9)
        #expect(abs(drawn.y - canvas.height / 2) < 1e-9)
    }

    @Test func fitHandlesDegenerateContent() {
        let canvas = CGSize(width: 800, height: 600)
        #expect(GraphViewport.fitting(contentBounds: .zero, in: canvas) == GraphViewport())
        // A single node: nothing to fit around — identity (the caller keeps
        // whatever viewport it had), never NaNs or a zero scale.
        #expect(GraphViewport.fitting(contentBounds: CGRect(x: 10, y: 10, width: 0, height: 0), in: canvas) == GraphViewport())
    }

    @Test func recenterKeepsTheZoomAndCentersOnTheTarget() {
        let base = GraphViewport(scale: 1.7, pan: CGSize(width: 500, height: -200))
        let canvas = CGSize(width: 800, height: 600)
        let target = CGPoint(x: 240, y: 130)
        let centered = base.centered(on: target, in: canvas)
        #expect(centered.scale == 1.7, "recenter keeps the current zoom")
        let drawn = centered.toView(target)
        #expect(abs(drawn.x - canvas.width / 2) < 1e-9)
        #expect(abs(drawn.y - canvas.height / 2) < 1e-9)
    }
}
