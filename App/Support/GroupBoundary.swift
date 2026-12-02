import CoreGraphics
import Foundation
import SwiftUI

/// M2.7 exploded-group visual binding (USER-DIRECTED 2026-12-02: "when groups
/// explode, there should be some visual indication of the grouping beyond just
/// having them surrounding the group node… with only a few nodes it is not
/// exactly obvious that there is a relationship"): the convex hull of an
/// exploded group's member positions, as a PURE portable value type —
/// membership, determinism, and the padded/rounded boundary path are all
/// unit-testable geometry with no view or server involved.
///
/// Behavior:
/// • ≥ 3 non-collinear members → the convex hull (Andrew's monotone chain,
///   O(n log n); input order independent, collinear interior points dropped).
/// • 2 members (or all-collinear members) → the two extremes — the padded path
///   degrades to a capsule.
/// • 1 member → a single vertex — the padded path degrades to a circle.
///
/// The path is padded OUTWARD in screen points (the caller passes the drawn
/// node radius + a margin, so the boundary always clears the member circles at
/// any zoom) and softly rounded (quadratic corner curves — no hard spikes).
struct GroupBoundary: Equatable, Sendable {
    /// Hull vertices, canonical (input-order independent) traversal order.
    let vertices: [CGPoint]

    /// Deterministic convex hull; `nil` only for an empty point set.
    init?(points: [CGPoint]) {
        let sorted = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard let first = sorted.first else { return nil }
        if sorted.count == 1 {
            vertices = [first]
            return
        }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        // Monotone chain with STRICT turns only — collinear interior points
        // (and duplicates) drop, leaving exactly the corner vertices.
        var lower: [CGPoint] = []
        for point in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 {
                lower.removeLast()
            }
            lower.append(point)
        }
        var upper: [CGPoint] = []
        for point in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 {
                upper.removeLast()
            }
            upper.append(point)
        }
        let hull = lower.dropLast() + upper.dropLast()
        // All-collinear input collapses both chains onto the extremes → a
        // two-vertex (capsule) boundary; identical points collapse to one.
        if hull.count >= 2 {
            vertices = Array(hull)
        } else if let last = lower.last {
            vertices = [last]
        } else {
            vertices = [first]
        }
    }

    var vertexCount: Int { vertices.count }

    /// Point-in-hull membership. `padding` admits points within `padding`
    /// points OUTSIDE the raw hull (the drawn boundary sits `padding` out).
    func contains(_ point: CGPoint, padding: CGFloat = 0) -> Bool {
        switch vertices.count {
        case 0:
            return false
        case 1:
            let vertex = vertices[0]
            return hypot(point.x - vertex.x, point.y - vertex.y) <= max(padding, 0)
        case 2:
            return Self.distance(from: point, toSegment: (vertices[0], vertices[1])) <= max(padding, 0)
        default:
            // Convex polygon: inside iff on the interior side of every edge's
            // supporting line, allowing `padding` of overshoot outward.
            for index in vertices.indices {
                let a = vertices[index]
                let b = vertices[(index + 1) % vertices.count]
                let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
                let ap = CGPoint(x: point.x - a.x, y: point.y - a.y)
                let cross = ab.x * ap.y - ab.y * ap.x
                let length = hypot(ab.x, ab.y)
                guard length > 0 else { continue }
                if cross < -padding * length { return false }
            }
            return true
        }
    }

    /// The hull in another coordinate space (e.g. graph space → view space via
    /// `viewport.toView`) — traversal order preserved.
    func transformed(_ transform: (CGPoint) -> CGPoint) -> GroupBoundary {
        GroupBoundary(vertices: vertices.map(transform))
    }

    /// The boundary as a fillable path: every vertex offset OUTWARD by
    /// `padding` points, corners softened by quadratic curves of up to
    /// `cornerRadius` points. Degenerate shapes degrade gracefully: two
    /// vertices → a capsule, one vertex → a circle of radius `padding`.
    func path(padding: CGFloat, cornerRadius: CGFloat) -> Path {
        let pad = max(padding, 0)
        switch vertices.count {
        case 0:
            return Path()
        case 1:
            let radius = max(pad, cornerRadius)
            let v = vertices[0]
            return Path(ellipseIn: CGRect(
                x: v.x - radius, y: v.y - radius, width: radius * 2, height: radius * 2
            ))
        case 2:
            return Self.capsule(from: vertices[0], to: vertices[1], padding: pad)
        default:
            let polygon = offsetVertices(padding: pad)
            return Self.roundedPolygon(polygon, cornerRadius: cornerRadius)
        }
    }

    // MARK: - Geometry internals (pure arithmetic — deterministic)

    private init(vertices: [CGPoint]) {
        self.vertices = vertices
    }

    private static func distance(from point: CGPoint, toSegment segment: (CGPoint, CGPoint)) -> CGFloat {
        let (a, b) = segment
        let abx = b.x - a.x, aby = b.y - a.y
        let lengthSquared = abx * abx + aby * aby
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = max(0, min(1, ((point.x - a.x) * abx + (point.y - a.y) * aby) / lengthSquared))
        let projected = CGPoint(x: a.x + t * abx, y: a.y + t * aby)
        return hypot(point.x - projected.x, point.y - projected.y)
    }

    /// Minkowski-ish outward offset: each vertex moves along its exterior
    /// angle bisector by `padding` (the standard offset formula
    /// `v + pad·(n₁ + n₂)/(1 + n₁·n₂)`, which is exact for convex polygons).
    private func offsetVertices(padding: CGFloat) -> [CGPoint] {
        guard padding > 0 else { return vertices }
        let count = vertices.count
        var offset: [CGPoint] = []
        offset.reserveCapacity(count)
        for index in 0..<count {
            let prev = vertices[(index - 1 + count) % count]
            let current = vertices[index]
            let next = vertices[(index + 1) % count]
            // Outward unit normals of the two edges meeting at `current`
            // (consistent with the `contains` cross-product orientation).
            func outwardNormal(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
                let dx = to.x - from.x, dy = to.y - from.y
                let length = hypot(dx, dy)
                guard length > 0 else { return .zero }
                // Interior is on the +cross side; the outward normal points away.
                return CGPoint(x: dy / length, y: -dx / length)
            }
            let n1 = outwardNormal(prev, current)
            let n2 = outwardNormal(current, next)
            let dot = 1 + n1.x * n2.x + n1.y * n2.y
            guard dot > 1e-9 else {
                offset.append(current)
                continue
            }
            offset.append(CGPoint(
                x: current.x + padding * (n1.x + n2.x) / dot,
                y: current.y + padding * (n1.y + n2.y) / dot
            ))
        }
        return offset
    }

    /// A soft capsule: straight sides, quadratic end caps.
    private static func capsule(from a: CGPoint, to b: CGPoint, padding: CGFloat) -> Path {
        var path = Path()
        let dx = b.x - a.x, dy = b.y - a.y
        let length = hypot(dx, dy)
        let normal = length > 0
            ? CGPoint(x: -dy / length, y: dx / length)
            : CGPoint(x: 0, y: -1)
        let a1 = CGPoint(x: a.x + normal.x * padding, y: a.y + normal.y * padding)
        let a2 = CGPoint(x: a.x - normal.x * padding, y: a.y - normal.y * padding)
        let b1 = CGPoint(x: b.x + normal.x * padding, y: b.y + normal.y * padding)
        let b2 = CGPoint(x: b.x - normal.x * padding, y: b.y - normal.y * padding)
        path.move(to: a2)
        path.addLine(to: b2)
        path.addQuadCurve(to: b1, control: b)
        path.addLine(to: a1)
        path.addQuadCurve(to: a2, control: a)
        path.closeSubpath()
        return path
    }

    /// A convex polygon with quadratic-rounded corners (per-vertex radius
    /// clamped to half the shorter adjacent edge — corners never overlap).
    private static func roundedPolygon(_ polygon: [CGPoint], cornerRadius: CGFloat) -> Path {
        let count = polygon.count
        guard count >= 3 else { return Path() }
        var path = Path()
        for index in 0..<count {
            let vertex = polygon[index]
            let prev = polygon[(index - 1 + count) % count]
            let next = polygon[(index + 1) % count]
            let toPrevLength = hypot(prev.x - vertex.x, prev.y - vertex.y)
            let toNextLength = hypot(next.x - vertex.x, next.y - vertex.y)
            let radius = min(
                cornerRadius,
                toPrevLength / 2,
                toNextLength / 2
            )
            let toPrev = toPrevLength > 0
                ? CGPoint(x: (prev.x - vertex.x) / toPrevLength, y: (prev.y - vertex.y) / toPrevLength)
                : .zero
            let toNext = toNextLength > 0
                ? CGPoint(x: (next.x - vertex.x) / toNextLength, y: (next.y - vertex.y) / toNextLength)
                : .zero
            let entry = CGPoint(x: vertex.x - toPrev.x * radius, y: vertex.y - toPrev.y * radius)
            let exit = CGPoint(x: vertex.x + toNext.x * radius, y: vertex.y + toNext.y * radius)
            if index == 0 {
                path.move(to: entry)
            } else {
                path.addLine(to: entry)
            }
            path.addQuadCurve(to: exit, control: vertex)
        }
        path.closeSubpath()
        return path
    }
}
