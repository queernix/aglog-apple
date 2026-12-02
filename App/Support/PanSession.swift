import CoreGraphics
import Foundation

/// M2.5a WIRING seam: DragGesture events → viewport updates.
///
/// `DragGesture.Value.translation` is the CUMULATIVE translation since the
/// gesture started. Feeding that cumulative value straight into
/// `viewport.panned(by:)` on every `onChanged` (which expects a per-event
/// delta) over-applies: after k events the pan has moved ~k× the pointer's
/// displacement — a VELOCITY-CORRELATED gain (the "pan flings the graph"
/// bug class: slow drags look ~1:1, fast drags fly). `PanSession` converts
/// the cumulative stream into exact per-event deltas
/// (`cumulative − lastCumulative`) and owns the live drag viewport, so the
/// event-sequence semantics are testable at the wiring level — fast and slow
/// sequences over the same total displacement must land identically.
///
/// The view's `onChanged` is a thin forward into this type; the seam tests
/// drive the same path the gesture drives.
struct PanSession: Equatable, Sendable {
    private(set) var isActive = false
    /// The live viewport during a drag (`nil` when idle).
    private(set) var viewport: GraphViewport?
    private(set) var lastCumulative: CGSize = .zero

    /// Begin a drag. NO-OP while a session is already active (M2.8 root-cause
    /// fix): the view's `onChanged` runs its classification block on EVERY
    /// event, and a pan leaves `draggedNodeID == nil` — the re-entrant
    /// `begin` used to reset `lastCumulative` to zero, so every event's delta
    /// became the FULL cumulative translation applied to the already-panned
    /// viewport (total pan = Σcumulativeᵢ, a velocity-correlated ~×(k+1)/2
    /// gain: slow drags ≈ 1:1, fast drags fling — the live user's
    /// "not mouse-anchored and absolute," uncaught by seam tests that bracket
    /// begin/update correctly). A mid-drag re-begin must never restart the
    /// cumulative; the view additionally latches classification so the
    /// per-event hit-test is not re-run either.
    mutating func begin(from viewport: GraphViewport) {
        guard !isActive else { return }
        isActive = true
        self.viewport = viewport
        lastCumulative = .zero
    }

    mutating func end() {
        isActive = false
        viewport = nil
        lastCumulative = .zero
    }

    /// One `onChanged` event: `cumulative` = the gesture's translation since
    /// start. Per-event delta = `cumulative − lastCumulative`, applied to the
    /// CURRENT viewport: each event contributes exactly its own pointer
    /// motion, so fast and slow sequences over the same displacement are
    /// identical (mathematically anchor+cumulative when the stream is
    /// well-formed, and immune to the cumulative-as-delta confusion).
    mutating func update(
        cumulative: CGSize,
        rubberBanding contentBounds: CGRect,
        in canvasSize: CGSize
    ) -> GraphViewport? {
        guard isActive, var current = viewport else { return nil }
        let delta = CGSize(
            width: cumulative.width - lastCumulative.width,
            height: cumulative.height - lastCumulative.height
        )
        lastCumulative = cumulative
        current = current.panned(by: delta, rubberBanding: contentBounds, in: canvasSize)
        viewport = current
        return current
    }
}
