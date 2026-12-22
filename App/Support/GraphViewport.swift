import CoreGraphics
import Foundation

/// M2.5a: ONE source of truth for zoom + pan state (pure, portable, unit-tested).
///
/// Every input modality drives this single value type: the visible zoom slider,
/// the −/+ buttons, ⌘+/⌘− keyboard zoom, ⌘0 fit-to-view, the scroll wheel,
/// pinch (`MagnifyGesture`), and drag-pan. Because all of them funnel through
/// the same `panned`/`zoomed`/`fitting`/`centered` functions, slider position,
/// programmatic zoom and gesture-driven changes are the same transform by
/// construction — the zoom-state synchronization tests pin the equivalences.
///
/// Pan is direct 1:1 manipulation: a drag of N screen points moves the view
/// exactly N points at ANY zoom, with no residual momentum. Rubber-band
/// clamping guarantees the content can never be panned fully out of view —
/// the fix for the first user's "pan flings the graph out of view" report
/// (a user who loses the graph always has Recenter/⌘0 one action away too).
struct GraphViewport: Equatable, Sendable {
    static let minimumScale: CGFloat = 0.05
    static let maximumScale: CGFloat = 8
    /// Content inset when fitting (⌘0) — keeps border nodes off the edges.
    static let fitPadding: CGFloat = 40
    /// How far past the free pan range the content may be dragged (damped).
    /// Tightened after the live-user retest: the content keeps a guaranteed
    /// ≥ ~17pt intersection with the viewport on every axis, at any drag speed.
    static let rubberBandDamping: CGFloat = 0.3
    /// Pointer slop added to the drawn node radius for hit-testing (NOT a
    /// flat floor — see `hitRadius(nodeRadius:)`).
    static let hitSlop: CGFloat = 4
    /// A dragged node may sit this far outside the visible canvas — no
    /// further: a hub drag can never fling part of the graph off screen.
    static let nodeDragSlop: CGFloat = 80

    /// The free pan range along both axes: within `[lo, hi]` the pan is exact
    /// 1:1; past it the motion is damped up to `rubber` points per axis before
    /// the hard cap, so at least some content always stays visible.
    struct FreePanRange: Equatable, Sendable {
        let loX: CGFloat, hiX: CGFloat, loY: CGFloat, hiY: CGFloat
        let rubberX: CGFloat, rubberY: CGFloat
    }

    var scale: CGFloat = 1
    /// Pan offset in screen points (a content point p renders at p·scale + pan).
    var pan: CGSize = .zero

    init(scale: CGFloat = 1, pan: CGSize = .zero) {
        self.scale = min(max(scale, Self.minimumScale), Self.maximumScale)
        self.pan = pan
    }

    // MARK: - Transforms

    func toView(_ contentPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: contentPoint.x * scale + pan.width,
            y: contentPoint.y * scale + pan.height
        )
    }

    func toGraph(_ viewPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: (viewPoint.x - pan.width) / scale,
            y: (viewPoint.y - pan.height) / scale
        )
    }

    // MARK: - Pan (1:1, no momentum)

    /// A drag of N screen points moves the view exactly N points, at any zoom.
    func panned(by delta: CGSize) -> GraphViewport {
        var viewport = self
        viewport.pan.width += delta.width
        viewport.pan.height += delta.height
        return viewport
    }

    /// 1:1 pan with rubber-band clamping: the content can never be flung
    /// fully out of the viewport. Inside the free range the pan is exact;
    /// past it the motion is damped and asymptotically capped (the standard
    /// maps-app edge resistance).
    func panned(by delta: CGSize, rubberBanding contentBounds: CGRect, in canvasSize: CGSize) -> GraphViewport {
        var viewport = panned(by: delta)
        let range = Self.freePanRange(contentBounds: contentBounds, scale: scale, canvasSize: canvasSize)
        viewport.pan.width = Self.rubberBanded(viewport.pan.width, range: (range.loX, range.hiX, range.rubberX))
        viewport.pan.height = Self.rubberBanded(viewport.pan.height, range: (range.loY, range.hiY, range.rubberY))
        return viewport
    }

    /// Hard clamp into the free pan range (applied after zoom/recenter so the
    /// content always stays reachable — also springs a rubber-banded pan back).
    func clamped(contentBounds: CGRect, in canvasSize: CGSize) -> GraphViewport {
        var viewport = self
        let range = Self.freePanRange(contentBounds: contentBounds, scale: scale, canvasSize: canvasSize)
        viewport.pan.width = min(max(pan.width, range.loX), range.hiX)
        viewport.pan.height = min(max(pan.height, range.loY), range.hiY)
        return viewport
    }

    /// A dragged node's position, clamped so the node stays within the visible
    /// canvas (plus `nodeDragSlop`): a node drag — the path a pan attempt
    /// takes when the press lands on a hub — can never fling a node (and its
    /// neighborhood) off screen. Inside the canvas the position is untouched
    /// (the drag itself stays 1:1).
    func clampedNode(_ graphPoint: CGPoint, in canvasSize: CGSize) -> CGPoint {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return graphPoint }
        let screen = toView(graphPoint)
        let clamped = CGPoint(
            x: min(max(screen.x, -Self.nodeDragSlop), canvasSize.width + Self.nodeDragSlop),
            y: min(max(screen.y, -Self.nodeDragSlop), canvasSize.height + Self.nodeDragSlop)
        )
        return toGraph(clamped)
    }

    /// The free pan range for the given content/canvas, per axis. The bounds
    /// guarantee at least `keep` points of content stay visible at each edge
    /// (`keep` scales with the content's on-screen size, 24…120pt — tightened
    /// after the live-user retest so the graph can never look "gone").
    static func freePanRange(contentBounds: CGRect, scale: CGFloat, canvasSize: CGSize) -> FreePanRange {
        let (loX, hiX, rubberX) = axisBounds(
            contentMin: contentBounds.minX, contentMax: contentBounds.maxX,
            scale: scale, canvasExtent: canvasSize.width
        )
        let (loY, hiY, rubberY) = axisBounds(
            contentMin: contentBounds.minY, contentMax: contentBounds.maxY,
            scale: scale, canvasExtent: canvasSize.height
        )
        return FreePanRange(loX: loX, hiX: hiX, loY: loY, hiY: hiY, rubberX: rubberX, rubberY: rubberY)
    }

    /// Per-axis free range. Content in view space spans
    /// `[contentMin·scale + pan, contentMax·scale + pan]`; keeping `keep`
    /// points visible at the far edge bounds pan to `[lo, hi]`.
    private static func axisBounds(
        contentMin: CGFloat, contentMax: CGFloat, scale: CGFloat, canvasExtent: CGFloat
    ) -> (lo: CGFloat, hi: CGFloat, rubber: CGFloat) {
        let extent = max(contentMax - contentMin, 0) * scale
        // No content, no canvas, or a degenerate axis: pan freely (no clamp).
        guard extent > 0, canvasExtent > 0 else {
            return (lo: -.greatestFiniteMagnitude, hi: .greatestFiniteMagnitude, rubber: 0)
        }
        let keep = min(120, max(24, extent / 2))
        var lo = keep - contentMax * scale
        var hi = canvasExtent - keep - contentMin * scale
        if lo > hi {
            // Content nearly fills the axis (tiny canvas): pin the midpoint.
            let mid = (lo + hi) / 2
            lo = mid
            hi = mid
        }
        return (lo: lo, hi: hi, rubber: min(80, keep))
    }

    /// Stateless rubber-band damping: inside the range the target passes
    /// through exactly; past an edge the overshoot trails at
    /// `rubberBandDamping` of the pointer's motion, capped at
    /// `rubberBandDamping·rubber` total overshoot.
    private static func rubberBanded(_ target: CGFloat, range: (lo: CGFloat, hi: CGFloat, rubber: CGFloat)) -> CGFloat {
        let (lo, hi, rubber) = range
        guard rubber > 0, lo < hi else { return target }
        if target > hi {
            return hi + rubber * rubberBandDamping * min(1, (target - hi) / rubber)
        }
        if target < lo {
            return lo - rubber * rubberBandDamping * min(1, (lo - target) / rubber)
        }
        return target
    }

    // MARK: - Zoom (every modality lands on zoomed(toScale:))

    /// Multiplicative zoom around a screen-space anchor (wheel, pinch).
    func zoomed(by factor: CGFloat, around anchor: CGPoint) -> GraphViewport {
        zoomed(toScale: scale * factor, around: anchor)
    }

    /// Absolute zoom around a screen-space anchor (slider, −/+, keyboard).
    /// THE synchronization point: every modality produces the identical
    /// transform for the same target scale. The point under the anchor stays
    /// under the anchor (pointer-centered zoom, FR-5).
    func zoomed(toScale target: CGFloat, around anchor: CGPoint) -> GraphViewport {
        let newScale = min(max(target, Self.minimumScale), Self.maximumScale)
        guard newScale != scale else { return self }
        let applied = newScale / scale
        var viewport = self
        // newPan = anchor − (anchor − pan)·applied keeps the content point
        // under the anchor fixed while the content scales around it.
        viewport.pan.width = anchor.x - (anchor.x - pan.width) * applied
        viewport.pan.height = anchor.y - (anchor.y - pan.height) * applied
        viewport.scale = newScale
        return viewport
    }

    // MARK: - Fit (⌘0) and Recenter

    /// The scale ⌘0 NEEDS to show the whole content inside the fit padding —
    /// the uncapped, pre-floor form of `fitting`'s scale. Callers compare it
    /// against `minimumScale` to DETECT the floor clamp: `fitting` always
    /// produces a viewport, but a required scale below the floor means the
    /// whole graph cannot be shown and the fit delivered the best-effort
    /// view instead (the diagnosable form of the fit floor).
    static func requiredFitScale(contentBounds: CGRect, in canvasSize: CGSize) -> CGFloat {
        guard contentBounds.width > 0, contentBounds.height > 0,
              canvasSize.width > 2 * fitPadding, canvasSize.height > 2 * fitPadding
        else { return 1 }
        return min(
            (canvasSize.width - 2 * fitPadding) / contentBounds.width,
            (canvasSize.height - 2 * fitPadding) / contentBounds.height
        )
    }

    /// Fit the content into the canvas (the scale-reset counterpart to
    /// recenter): content centered, scale fit and capped at 1 (legibility).
    ///
    /// NON-SILENT FLOOR: when the required scale (see `requiredFitScale`)
    /// falls below `minimumScale`, the returned viewport is the BEST EFFORT —
    /// floor scale with the content bounds' center exactly at the canvas
    /// center (the same centering as any fit, so ⌘0 always re-centers,
    /// never a silent no-op) — while the content overflows off screen.
    /// Callers detect this via `requiredFitScale` and surface it
    /// (GraphModel traces `ev=fit_floor`); `minimumScale` itself is
    /// unchanged.
    static func fitting(contentBounds: CGRect, in canvasSize: CGSize) -> GraphViewport {
        guard contentBounds.width > 0, contentBounds.height > 0,
              canvasSize.width > 2 * fitPadding, canvasSize.height > 2 * fitPadding
        else { return GraphViewport() }
        let fitted = requiredFitScale(contentBounds: contentBounds, in: canvasSize)
        let scale = min(max(fitted, minimumScale), 1)
        return GraphViewport(
            scale: scale,
            pan: CGSize(
                width: (canvasSize.width - contentBounds.width * scale) / 2 - contentBounds.minX * scale,
                height: (canvasSize.height - contentBounds.height * scale) / 2 - contentBounds.minY * scale
            )
        )
    }

    /// Recenter on a content point at the CURRENT zoom: recentring on the
    /// selection (or the graph centroid) never changes the zoom level.
    func centered(on contentPoint: CGPoint, in canvasSize: CGSize) -> GraphViewport {
        var viewport = self
        viewport.pan.width = canvasSize.width / 2 - contentPoint.x * scale
        viewport.pan.height = canvasSize.height / 2 - contentPoint.y * scale
        return viewport
    }

    // MARK: - Zoom slider mapping (log-linear across the range)

    /// Slider position 0…1 ⇄ scale, log-linear (a linear slider over
    /// 0.05…8 wastes half its travel on the top octave).
    static func sliderPosition(forScale scale: CGFloat) -> Double {
        let clamped = min(max(scale, minimumScale), maximumScale)
        return log(Double(clamped / minimumScale)) / log(Double(maximumScale / minimumScale))
    }

    static func scale(forSliderPosition position: Double) -> CGFloat {
        let clamped = min(max(position, 0), 1)
        return minimumScale * pow(maximumScale / minimumScale, CGFloat(clamped))
    }

    // MARK: - Node radii (drawn + hit-tested — the pan misclassification fix)

    static let baseNodeRadius: CGFloat = 8

    /// Drawn node radius in view points: scales with zoom, clamped for
    /// legibility (3…18pt) — the same curve M2 drew.
    static func nodeRadius(at scale: CGFloat) -> CGFloat {
        min(max(baseNodeRadius * scale, 3), 18)
    }

    /// Super-node radius: scales with the member count (capped at 3× the base
    /// radius at the current zoom) — super-nodes read as containers. A
    /// single-member group renders exactly like a plain node.
    static func superNodeRadius(memberCount: Int, at scale: CGFloat) -> CGFloat {
        let extra = Double(max(memberCount - 1, 0)).squareRoot()
        let multiplier = 1 + min(2, extra / 3)
        return nodeRadius(at: scale) * multiplier
    }

    /// Hit radius: the DRAWN radius plus a pointer slop — never a flat floor.
    /// (M2 used max(r, 12), which at the real graph's fit zoom hit-tested
    /// nodes at 4× their drawn size and turned pan attempts into node drags.
    /// The drag-start classification passes `slop: 0` — a node's drawn body
    /// only; taps and hover keep the default generosity.)
    static func hitRadius(nodeRadius: CGFloat, slop: CGFloat = hitSlop) -> CGFloat {
        nodeRadius + slop
    }

    // MARK: - Zoom step factors (M2.7: moved from the view — the menu bar's
    // Zoom In/Out and the canvas −/+ buttons are the same step, one constant)

    /// The −/+ buttons', ⌘+/⌘−'s, and the View menu's zoom step.
    static let zoomStepFactor: CGFloat = 1.25
    /// Wheel-up (one notch ≈ `wheelNotchPoints` of scroll delta) zooms in by
    /// this factor — the maps-app feel.
    static let wheelZoomStep: CGFloat = 1.2
    static let wheelNotchPoints: CGFloat = 10
}
