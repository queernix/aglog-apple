import Foundation

/// Deterministic Barnes–Hut quadtree (FA2 §"Approximate repulsion", redesign
/// spec §Architecture 2).
///
/// Determinism contract: same points/masses (same insertion order — callers
/// iterate in id-sorted index order) → identical tree → identical force
/// accumulation order → bit-identical kernels. The quadrant child order is
/// FIXED at NW, NE, SW, SE (indices 0–3) and never varies; coincident points
/// are tolerated via a depth cap (multi-body leaves interact pairwise).
///
/// The tree computes only the repulsion KERNEL — Σ mass·unit-away/d over the
/// interacting bodies/cells (the FA2 kernel: 1/d falloff, degree-weighted
/// masses supplied by the caller). The caller scales it by
/// `repulsionScale · mass_query` (and per-class scales), which keeps this
/// type engine-agnostic.
public struct BarnesHutTree: Sendable {
    /// Fixed quadrant order — NW, NE, SW, SE (the determinism gate checks it).
    public static let quadrantNames = ["NW", "NE", "SW", "SE"]

    private struct Cell: Sendable {
        var centerX = 0.0
        var centerY = 0.0
        var half = 0.0
        var mass = 0.0
        var weightedX = 0.0 // Σ m·x
        var weightedY = 0.0 // Σ m·y
        var childBase = -1 // index of the NW child; -1 → leaf
        var bodies: [Int] = [] // leaf occupants (insertion order)
    }

    /// Depth cap: beyond it a leaf may hold several (coincident) bodies.
    private static let maxDepth = 24

    private var cells: [Cell]
    private let xs: [Double]
    private let ys: [Double]
    private let masses: [Double]

    /// `points`/`y`/`masses` are parallel arrays in the caller's fixed
    /// (id-sorted) order; bodies are inserted in index order.
    public init(points: [Double], y: [Double], masses: [Double]) {
        let count = min(points.count, min(y.count, masses.count))
        let px = Array(points.prefix(count))
        let py = Array(y.prefix(count))
        let pm = Array(masses.prefix(count))
        self.xs = px
        self.ys = py
        self.masses = pm

        guard count > 0 else {
            cells = []
            return
        }

        var minX = px[0], maxX = px[0], minY = py[0], maxY = py[0]
        for i in 1..<count {
            minX = min(minX, px[i]); maxX = max(maxX, px[i])
            minY = min(minY, py[i]); maxY = max(maxY, py[i])
        }
        let centerX = (minX + maxX) / 2
        let centerY = (minY + maxY) / 2
        // Covering square with a deterministic epsilon guard against points
        // exactly on the boundary.
        let half = max(maxX - minX, maxY - minY) / 2 * 1.0000001 + 1e-9

        cells = [Cell(centerX: centerX, centerY: centerY, half: half)]
        var tree = self
        for i in 0..<count {
            tree.insert(body: i, at: 0, depth: 0)
        }
        self.cells = tree.cells
    }

    // MARK: - Quadrants

    /// Fixed quadrant mapping: NW = (x < c, y < c), NE = (x ≥ c, y < c),
    /// SW = (x < c, y ≥ c), SE = (x ≥ c, y ≥ c). Boundary points go
    /// east/south — the convention is part of the determinism contract.
    public static func quadrantIndex(x: Double, y: Double, centerX: Double, centerY: Double) -> Int {
        let horizontal = x >= centerX ? 1 : 0
        let vertical = y >= centerY ? 2 : 0
        return horizontal + vertical
    }

    /// frac(i·φ) — the golden-angle fraction for index i (deterministic,
    /// spreads any number of indices evenly over [0, 1)).
    static func goldenAngleFraction(_ index: Int) -> Double {
        let golden = 0.618033988749895
        let scaled = golden * Double(index)
        return scaled - scaled.rounded(.down)
    }

    // MARK: - Insertion

    private mutating func insert(body: Int, at root: Int, depth: Int) {
        var cellIndex = root
        var depth = depth
        while true {
            cells[cellIndex].mass += masses[body]
            cells[cellIndex].weightedX += masses[body] * xs[body]
            cells[cellIndex].weightedY += masses[body] * ys[body]

            if cells[cellIndex].childBase == -1 {
                if cells[cellIndex].bodies.isEmpty || depth >= Self.maxDepth {
                    cells[cellIndex].bodies.append(body)
                    return
                }
                // Split: create the four fixed-order children and move the
                // leaf's existing occupants into their quadrants (their mass
                // accumulates in the child — the parent already holds it).
                let base = cells.count
                let parent = cells[cellIndex]
                let childHalf = parent.half / 2
                for quadrant in 0..<4 {
                    let offsetX = (quadrant & 1) == 0 ? -childHalf : childHalf
                    let offsetY = quadrant < 2 ? -childHalf : childHalf
                    cells.append(Cell(
                        centerX: parent.centerX + offsetX,
                        centerY: parent.centerY + offsetY,
                        half: childHalf))
                }
                cells[cellIndex].childBase = base
                let occupants = cells[cellIndex].bodies
                cells[cellIndex].bodies = []
                for occupant in occupants {
                    let quadrant = Self.quadrantIndex(
                        x: xs[occupant], y: ys[occupant],
                        centerX: parent.centerX, centerY: parent.centerY)
                    let child = base + quadrant
                    cells[child].mass += masses[occupant]
                    cells[child].weightedX += masses[occupant] * xs[occupant]
                    cells[child].weightedY += masses[occupant] * ys[occupant]
                    cells[child].bodies.append(occupant)
                }
            }
            let cell = cells[cellIndex]
            let quadrant = Self.quadrantIndex(
                x: xs[body], y: ys[body], centerX: cell.centerX, centerY: cell.centerY)
            cellIndex = cells[cellIndex].childBase + quadrant
            depth += 1
        }
    }

    // MARK: - Force kernel

    /// FA2 repulsion kernel on the query point: Σ mass·unit-away/d over tree
    /// interactions (component form m·dx/d²), excluding the query body
    /// itself. θ is the Barnes–Hut opening angle (Atlas uses 1.2); θ = 0
    /// forces full decomposition (exact pairwise, up to summation order).
    public func repulsionKernel(
        queryX: Double,
        queryY: Double,
        excludeIndex: Int,
        theta: Double
    ) -> (x: Double, y: Double) {
        guard !cells.isEmpty else { return (0, 0) }
        var fx = 0.0
        var fy = 0.0
        accumulate(
            cellIndex: 0, queryX: queryX, queryY: queryY,
            excludeIndex: excludeIndex, theta: theta, fx: &fx, fy: &fy)
        return (fx, fy)
    }

    private func accumulate(
        cellIndex: Int,
        queryX: Double,
        queryY: Double,
        excludeIndex: Int,
        theta: Double,
        fx: inout Double,
        fy: inout Double
    ) {
        let cell = cells[cellIndex]
        guard cell.mass > 0 else { return }

        if cell.childBase == -1 {
            // Leaf: exact pairwise (multi-body leaves only occur at the
            // depth cap or for coincident points).
            for body in cell.bodies where body != excludeIndex {
                var dx = queryX - xs[body]
                var dy = queryY - ys[body]
                var distance = (dx * dx + dy * dy).squareRoot()
                if distance < 1e-12 {
                    // Coincident: each body has its OWN deterministic push
                    // angle (golden-angle sequence by index) so any coincident
                    // group separates — a shared axis would move equal-index-
                    // parity nodes rigidly and never resolve the overlap.
                    let angle = 2 * .pi * Self.goldenAngleFraction(excludeIndex)
                    dx = cos(angle)
                    dy = sin(angle)
                    distance = 1
                }
                // FA2 repulsion: kr·m1·m2/d along the unit vector ⇒
                // m·dx/d² per component (the 1/d falloff — Gephi's
                // linRepulsion divides by distance twice: force/distance).
                fx += masses[body] * dx / (distance * distance)
                fy += masses[body] * dy / (distance * distance)
            }
            return
        }

        // Internal cell: approximate by the center of mass when the cell is
        // far enough (side/distance < θ) and does not contain the query point.
        let comX = cell.weightedX / cell.mass
        let comY = cell.weightedY / cell.mass
        let dx = queryX - comX
        let dy = queryY - comY
        let distance = (dx * dx + dy * dy).squareRoot()
        let containsQuery =
            abs(queryX - cell.centerX) <= cell.half && abs(queryY - cell.centerY) <= cell.half
        if !containsQuery, distance > 1e-12, 2 * cell.half < theta * distance {
            // Same 1/d kernel as the leaf case (mass at the cell's COM).
            fx += cell.mass * dx / (distance * distance)
            fy += cell.mass * dy / (distance * distance)
            return
        }
        // Descend in the FIXED quadrant order NW, NE, SW, SE — the traversal
        // order is the summation order, so it must never vary.
        for quadrant in 0..<4 {
            accumulate(
                cellIndex: cell.childBase + quadrant,
                queryX: queryX,
                queryY: queryY,
                excludeIndex: excludeIndex,
                theta: theta,
                fx: &fx,
                fy: &fy)
        }
    }
}
