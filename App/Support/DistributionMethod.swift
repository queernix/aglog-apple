import CoreGraphics
import Foundation

/// M2.11 (plan Task 21 Step 2e, USER-DIRECTED 2026-12-03): the GROUPED-layout
/// distribution method — how the aggregated graph is spatially arranged.
///
/// "some of the clustering is still maybe a bit dense? I have mixed feelings
/// on that, perhaps a selectable distribution method and/or some sort of
/// heuristic to automatically try to choose an optimal display?"
///
/// - strictBands — the topology-aware particle cloud (`GroupedArrangement`):
///   the grouping category contracts inward, direct-edge satellites occupy a
///   middle band, the rest go outward — satellite→category edges run
///   radially instead of crossing the packed interior. The SHIPPED DEFAULT.
/// - forceOnly — the raw `ForceLayout` output, cover-scaled by the fill
///   transform (the pre-particle-cloud behavior): hubs center themselves
///   with their satellites ringing them at what the cover scale turns into
///   the canvas perimeter.
/// - auto — compute the EXISTING crossing-pressure metric
///   (`ReadabilityMetrics.edgeNodeCrossings` — the regression gate's own
///   metric) for BOTH candidates on the ACTUAL payload and take the lower.
///   A pure function of the payload: no wall-clock, no unseeded randomness —
///   the same payload always resolves the same way, and the
///   `grouping_epoch` trace line's `dist=`/`pick=` fields record both the
///   user's selection and the per-payload resolution (auditable).
///
/// The method applies ONLY to grouped layouts; ungrouped layouts stay the
/// plain force layout regardless (the FR-4 readability gates on it stand
/// unchanged). Every method routes through the same `GraphModel.runLayout`
/// path — one source of truth — and persists via `AppConfig` (the same
/// pattern as `semanticK`).
enum DistributionMethod: String, CaseIterable, Hashable, Sendable {
    case strictBands = "Strict Bands"
    case forceOnly = "Force Only"
    case auto = "Auto"

    /// The shipped default (the user's "mixed feelings" get a choice, not a
    /// behavior change — the arrangement stays what the gates pinned).
    static let defaultMethod = DistributionMethod.strictBands

    /// Stable trace/persistence token (no spaces — the `dist=`/`pick=` field
    /// values in `grouping_epoch` lines).
    var traceToken: String {
        switch self {
        case .strictBands: "strict-bands"
        case .forceOnly: "force-only"
        case .auto: "auto"
        }
    }
}

extension GroupedArrangement {
    /// AUTO (plan Step 2e): resolve the distribution on the ACTUAL payload —
    /// compute the crossing pressure of each candidate (force = the raw
    /// force positions; strict = the arranged bands) with the regression
    /// gate's own metric and take the lower. Ties resolve to Strict Bands
    /// (the shipped default — on single-class inputs, e.g. kind mode, both
    /// candidates are byte-identical, so the tie is honest). Deterministic:
    /// a pure function of positions/classes/links — no wall-clock, no
    /// unseeded randomness; the caller trace-logs the resolution so the
    /// selection is auditable.
    ///
    /// Returns the resolved method AND its positions (the strict candidate
    /// is computed exactly once and reused — no second arrangement pass).
    ///
    /// `aspect` (the visible rect's width/height) rides through to the strict
    /// candidate's arrangement — see `arrange(aspect:)` (ASPECT-NATIVE
    /// OUTPUT). The FORCE candidate stays the raw force output (the
    /// documented pre-particle-cloud behavior: its square bbox cover-scales,
    /// cropping the overflowing axis — the user selects it knowingly).
    static func autoArrangement(
        positions: [String: CGPoint],
        classes: [String: Int],
        links: [(source: String, target: String)],
        nodeRadius: Double,
        seed: UInt64 = 0,
        aspect: Double = 1
    ) -> (method: DistributionMethod, positions: [String: CGPoint]) {
        let strict = arrange(positions: positions, classes: classes, links: links, seed: seed, aspect: aspect)
        guard !links.isEmpty else { return (.strictBands, strict) }
        let strictPressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: strict,
            links: links,
            nodeRadius: nodeRadius
        )
        let forcePressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: positions,
            links: links,
            nodeRadius: nodeRadius
        )
        if strictPressure < forcePressure { return (.strictBands, strict) }
        if forcePressure < strictPressure { return (.forceOnly, positions) }
        return (.strictBands, strict) // tie → the shipped default
    }
}
