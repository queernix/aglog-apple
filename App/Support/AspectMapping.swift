import CoreGraphics
import Foundation

/// The bounded anisotropic aspect mapping — ONE shared implementation of
/// GroupedArrangement's ASPECT-NATIVE OUTPUT pattern, so the UNGROUPED
/// ForceLayout output and the grouped arrangement pass map onto the canvas
/// aspect identically (extracted 2026-12: the fill×fit divergence fix).
///
/// WHY: `GraphModel.fillVisibleViewport` cover-fills the freshly laid-out
/// content over the visible rect with a UNIFORM scale, so a layout whose
/// bounding box does not match the canvas's aspect always overfills the
/// short axis — on a 1600×1000 canvas a square [40,960]² normalization
/// overfilled the height 1.6×, the user's ⌘0 then re-fit to the overfilled
/// bounds (scale ×0.575 per cycle) and the next fill covered the ENLARGED
/// visible rect: a compounding loop that pushed the required fit scale
/// below `GraphViewport.minimumScale` within ~6 live-removal cycles, where
/// the silent clamp made ⌘0 a no-op ("impossible to fit the graph").
///
/// The mapping stretches the LARGER axis of the normalized square output
/// canvas around its center — both stretch factors are ≥ 1, so no pairwise
/// separation ever shrinks (the 24pt readability gate holds by
/// construction), and a radially balanced layout's post-map bounding box
/// matches the visible rect's aspect, making the fill×fit loop idempotent
/// (each cycle only the fit padding's ~5% geometric breathing remains).
///
/// Determinism (the ForceLayout discipline): pure value math over the input
/// positions — same input ⇒ same output; `aspect` 1 is the identity
/// (byte-identical square output, so the pure square-canvas gates stand).
enum AspectMapping: Sendable {
    /// The visible-rect aspect clamp: a degenerate sliver would flatten the
    /// content — macOS window sizes stay far inside this range, the clamp
    /// only guards the math (stretch cap ~4).
    static let aspectLowerBound: Double = 0.25
    static let aspectUpperBound: Double = 4

    /// The per-axis stretch factors for `aspect` (canvas width/height):
    /// the larger axis stretches by the (clamped) aspect, the other stays
    /// at 1 — both ≥ 1, never shrinking any pairwise distance.
    static func stretchFactors(for aspect: Double) -> (x: Double, y: Double) {
        let clamped = min(max(aspect, aspectLowerBound), aspectUpperBound)
        return clamped >= 1 ? (x: clamped, y: 1) : (x: 1, y: 1 / clamped)
    }

    /// Map positions from the square output canvas `[0, side]²` onto the
    /// canvas's aspect (stretch around the canvas center). `aspect` 1 (or
    /// degenerate) returns the input dictionary unchanged.
    static func applied(
        to positions: [String: CGPoint],
        aspect: Double,
        side: Double = 1000
    ) -> [String: CGPoint] {
        let (stretchX, stretchY) = stretchFactors(for: aspect)
        guard stretchX != 1 || stretchY != 1 else { return positions }
        let centerX = side / 2
        let centerY = side / 2
        var mapped = positions
        for (id, point) in positions {
            mapped[id] = CGPoint(
                x: centerX + (point.x - centerX) * stretchX,
                y: centerY + (point.y - centerY) * stretchY
            )
        }
        return mapped
    }
}
