import CoreGraphics
import Foundation

/// FR-4 label decluttering (with the NFR-1 level-of-detail allowance): which
/// node labels the graph view draws, as a PURE value type so the policy is
/// unit-testable against the density-matched fixture and identical on a future
/// iOS target.
///
/// Policy (tuned against the 253-node density-matched fixture):
///   • Priority nodes — selected, hovered, search-matched — are ALWAYS
///     labeled, at any zoom (the user explicitly asked about them).
///   • Landmark nodes — the handful of high-degree hubs the caller passes in —
///     are always labeled too: on a hub-heavy graph they are what you orient by.
///   • Below `revealZoom` (the default auto-fit zoom on a 250-node graph sits
///     here) everything else is hidden: 253 labels at fit zoom WAS most of the
///     jumble the first user reported.
///   • Between `revealZoom` and `fullZoom`, labels progressively appear as the
///     user zooms: a greedy collision-aware sweep reveals any label whose box
///     (estimated caption size, in view space) does not overlap an
///     already-placed label.
///   • At `fullZoom` and above, every visible node is labeled.
///
/// Determinism: the greedy sweep follows the caller's node order and uses only
/// fixed arithmetic — same request, same result.
struct LabelPolicy: Sendable, Equatable {
    /// Non-priority/landmark labels start appearing at this zoom.
    static let revealZoom: CGFloat = 1.0
    /// At this zoom every visible node is labeled (no collision hiding).
    static let fullZoom: CGFloat = 2.0
    /// Rough caption-font text size for collision estimation (the view draws
    /// `.caption`; exact metrics vary by font — this is a decluttering
    /// heuristic, not typography).
    static func estimatedLabelSize(_ text: String) -> CGSize {
        CGSize(width: CGFloat(8 + 6 * text.count), height: 13)
    }

    struct Request: Sendable, Equatable {
        var scale: CGFloat
        /// Visible node ids in draw order (the greedy sweep's tiebreak).
        var nodeIDs: [String]
        /// id → label text (nodes without a label are never labeled).
        var labels: [String: String]
        /// id → graph-space position (view space = position × scale).
        var positions: [String: CGPoint]
        /// Always-labeled: selected, hovered, search-matched.
        var priorityIDs: Set<String>
        /// Always-labeled orientation anchors (high-degree hubs).
        var landmarkIDs: Set<String>

        init(
            scale: CGFloat,
            nodeIDs: [String],
            labels: [String: String],
            positions: [String: CGPoint],
            priorityIDs: Set<String>,
            landmarkIDs: Set<String> = []
        ) {
            self.scale = scale
            self.nodeIDs = nodeIDs
            self.labels = labels
            self.positions = positions
            self.priorityIDs = priorityIDs
            self.landmarkIDs = landmarkIDs
        }
    }

    /// The ids whose labels should render for this request.
    static func visibleIDs(_ request: Request) -> Set<String> {
        var drawable: [String] = []
        drawable.reserveCapacity(request.nodeIDs.count)
        for id in request.nodeIDs where request.positions[id] != nil && request.labels[id] != nil {
            drawable.append(id)
        }
        let drawableSet = Set(drawable)
        let always = request.priorityIDs.union(request.landmarkIDs).intersection(drawableSet)

        // Zoomed out (the default auto-fit zoom on a real graph): decluttered.
        guard request.scale >= revealZoom else { return always }
        // Zoomed far in: everything is legible — no collision hiding needed.
        guard request.scale < fullZoom else { return drawableSet }

        // Between: reveal labels as room appears — greedy, collision-aware,
        // deterministic (caller's node order).
        var placed: [CGRect] = always.map { labelBox(id: $0, in: request) }
        var visible = always
        for id in drawable where !visible.contains(id) {
            let box = labelBox(id: id, in: request)
            if !placed.contains(where: { box.intersects($0) }) {
                visible.insert(id)
                placed.append(box)
            }
        }
        return visible
    }

    /// Estimated label footprint in VIEW space: the node circle plus the
    /// caption line drawn beneath it (mirrors GraphView's layout of a label:
    /// circle of radius ~8, text at `center.y + radius + 9`).
    static func labelBox(id: String, in request: Request) -> CGRect {
        guard let position = request.positions[id] else { return .zero }
        let size = estimatedLabelSize(request.labels[id] ?? "")
        let center = CGPoint(x: position.x * request.scale, y: position.y * request.scale)
        return CGRect(
            x: center.x - size.width / 2,
            y: center.y - 10,
            width: size.width,
            height: 10 + 8 + 9 + size.height // above-center margin + circle + gap + caption
        )
    }
}
