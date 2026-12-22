import Foundation

/// Deterministic Pivot MDS (Brandes–Pich, GD 2006) — the Atlas engine's
/// initialization stage (redesign spec §Architecture 3).
///
/// Pipeline (indices are id-sorted; every stage is a fixed-order pure
/// computation, so the same input embeds bit-identically):
///
/// 1. **Maxmin pivots** with id-sorted tie-breaks: the first pivot is index 0
///    (the id-first node); each next pivot maximizes the minimum hop distance
///    to the already-selected pivots, ties resolved by lowest index. k =
///    min(64, n) pivots (report §3: "k < 100 usually sufficient", and maxmin
///    works with few pivots).
/// 2. **k BFS's** produce the k×n squared-distance matrix; unreachable pairs
///    get the finite cap `n` (max hop distance in a connected graph is n−1),
///    which places disconnected components far apart along the pivot axes.
/// 3. **Double-centered classical MDS** on the pivot submatrix: B = −½·J·C·J
///    (k×k), eigendecomposed with a hand-rolled cyclic Jacobi rotation (fixed
///    sweep order p<q ascending — no third-party dependencies, no
///    Accelerate eigensolver nondeterminism).
/// 4. **Projection**: node j's coordinate on axis t is λ_t^(−½)·Σ_p v_t(p)·u_j(p)
///    where u_j = −½·J·(s_j − s̄) — the pivot-column-centered squared-distance
///    column (exactly the double centering B's own columns carry, so pivots
///    and non-pivots land in one consistent frame). Classical MDS results are
///    "essentially unique" (BBP20 §3) — the determinism argument.
///
/// Degenerate inputs (spec §3.2 tolerance): dangling edges (out-of-range
/// endpoints) and self-loops are skipped silently. Path-like graphs embed
/// collinearly (their shortest-path metric is 1D — λ₂ ≈ 0); the FA2 stage
/// accepts that. Fully degenerate distance structure (λ₁ ≈ 0) falls back to a
/// deterministic id-order ring.
public struct PivotMDS: Sendable {
    /// The embedded coordinates (index = id-sorted node order) plus the
    /// selected pivots and the positive eigenvalues actually used.
    public struct Embedding: Sendable {
        public let x: [Double]
        public let y: [Double]
        public let pivots: [Int]
        public let eigenvalues: [Double]
    }

    /// Node count (n ≥ 0). Edges are index pairs into the caller's id-sorted
    /// order; both endpoints must be valid indices (dangling edges skipped).
    private let nodeCount: Int
    /// Adjacency lists, per-node SORTED ascending — iteration order must not
    /// depend on the input edge order/direction (id-ordering stability).
    private let adjacency: [[Int]]

    public init(nodeCount: Int, edges: [(source: Int, target: Int)]) {
        self.nodeCount = max(nodeCount, 0)
        var lists: [[Int]] = Array(repeating: [], count: max(nodeCount, 0))
        var seen = Set<Int>()
        for edge in edges {
            let a = edge.source, b = edge.target
            guard a >= 0, b >= 0, a < nodeCount, b < nodeCount, a != b else { continue }
            let (lo, hi) = a < b ? (a, b) : (b, a)
            guard seen.insert(lo &* nodeCount &+ hi).inserted else { continue }
            lists[a].append(b)
            lists[b].append(a)
        }
        for i in lists.indices { lists[i].sort() }
        self.adjacency = lists
    }

    public var count: Int { nodeCount }

    // MARK: - Embedding

    public func embed(dimensions: Int = 2, pivotLimit: Int = 64) -> Embedding {
        let n = nodeCount
        guard n > 1 else {
            return Embedding(
                x: [Double](repeating: 0, count: n),
                y: [Double](repeating: 0, count: n),
                pivots: n == 1 ? [0] : [],
                eigenvalues: [])
        }
        let k = max(1, min(pivotLimit, n))
        let cap = Double(n) // finite "unreachable" distance

        // 1–2. Maxmin pivots + BFS distances from each pivot (also used to
        //      update the running min-distances that drive pivot selection).
        var pivots: [Int] = [0]
        var minDistance = breadthFirstDistances(from: 0, cap: cap)
        while pivots.count < k {
            var best = -1
            var bestDistance = -1.0
            for i in 0..<n where i != pivots.last {
                let d = minDistance[i]
                if d > bestDistance { best = i; bestDistance = d }
            }
            // All remaining nodes are at distance 0 from the pivot set only
            // if every node is already a pivot; guard by picking the lowest
            // unselected index when best stayed -1 (fully-tied case).
            if best == -1 || minDistance[best] <= 0 {
                let unselected = (0..<n).filter { !pivots.contains($0) }
                guard let next = unselected.first else { break }
                best = next
            }
            pivots.append(best)
            let distances = breadthFirstDistances(from: best, cap: cap)
            if pivots.count < k {
                for i in 0..<n where distances[i] < minDistance[i] {
                    minDistance[i] = distances[i]
                }
            }
        }

        // Squared pivot-distance rows S[p][j] (the last pivot's BFS is
        // recomputed — k is small and this keeps the loop above simple).
        var rows: [[Double]] = []
        rows.reserveCapacity(pivots.count)
        for pivot in pivots {
            let distances = breadthFirstDistances(from: pivot, cap: cap)
            rows.append(distances.map { $0 * $0 })
        }
        let kk = pivots.count

        // 3. Double-centered pivot matrix B = −½·J·C·J (in closed form).
        //    c[p] = row means over pivot columns; r[j] = column means over
        //    pivots; grand = mean of c (the pivot×pivot submatrix mean).
        var c = [Double](repeating: 0, count: kk)
        for p in 0..<kk {
            var sum = 0.0
            for q in pivots { sum += rows[p][q] }
            c[p] = sum / Double(kk)
        }
        var r = [Double](repeating: 0, count: n)
        for j in 0..<n {
            var sum = 0.0
            for p in 0..<kk { sum += rows[p][j] }
            r[j] = sum / Double(kk)
        }
        let grand = c.reduce(0, +) / Double(kk)

        var b = [[Double]](repeating: [Double](repeating: 0, count: kk), count: kk)
        for p in 0..<kk {
            for q in 0..<kk {
                b[p][q] = -0.5 * (rows[p][pivots[q]] - c[p] - r[pivots[q]] + grand)
            }
        }

        // Jacobi eigendecomposition (deterministic sweep order).
        let eigen = Self.jacobiEigenvalues(b)
        // Sort by (value descending, index ascending) — deterministic.
        let order = (0..<kk).sorted { lhs, rhs in
            (eigen.values[lhs], rhs) > (eigen.values[rhs], lhs)
        }
        let positive = order.filter { eigen.values[$0] > 1e-12 }
        let used = positive.prefix(max(1, dimensions))
        let values = used.map { max(eigen.values[$0], 0) }

        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)

        if values.isEmpty || values[0] <= 1e-12 {
            // Fully degenerate distance structure (e.g. every pair equidistant):
            // deterministic id-order ring fallback.
            for i in 0..<n {
                let angle = 2 * .pi * (Double(i) + 0.5) / Double(n)
                x[i] = cos(angle)
                y[i] = sin(angle)
            }
            return Embedding(x: x, y: y, pivots: pivots, eigenvalues: [])
        }

        // 4. Project every node onto the top axes.
        //    u_j(p) = −½·(S[p][j] − c[p] − r[j] + grand); coordinate on axis t
        //    = λ_t^(−½)·Σ_p v_t(p)·u_j(p). Eigenvector components of B for
        //    λ ≠ 0 sum to zero (B is doubly centered), so the r/grand terms
        //    vanish analytically; they are kept for a single closed form.
        for (axis, eigenIndex) in used.enumerated() {
            let lambda = values[axis]
            let invRoot = 1 / lambda.squareRoot()
            let vector = (0..<kk).map { eigen.vectors[$0][eigenIndex] }
            for j in 0..<n {
                var sum = 0.0
                for p in 0..<kk {
                    let u = -0.5 * (rows[p][j] - c[p] - r[j] + grand)
                    sum += vector[p] * u
                }
                let coordinate = invRoot * sum
                if axis == 0 { x[j] = coordinate } else { y[j] = coordinate }
            }
        }
        return Embedding(x: x, y: y, pivots: pivots, eigenvalues: values)
    }

    // MARK: - BFS

    /// Unweighted hop distances from `source`; unreachable nodes get `cap`.
    private func breadthFirstDistances(from source: Int, cap: Double) -> [Double] {
        var distance = [Double](repeating: cap, count: nodeCount)
        distance[source] = 0
        var frontier = [source]
        var hop = 0
        while !frontier.isEmpty {
            hop += 1
            var next: [Int] = []
            for vertex in frontier {
                for neighbor in adjacency[vertex] where distance[neighbor] == cap {
                    distance[neighbor] = Double(hop)
                    next.append(neighbor)
                }
            }
            frontier = next
        }
        return distance
    }

    // MARK: - Jacobi eigendecomposition (symmetric, cyclic sweeps)

    /// Cyclic Jacobi: fixed sweep order (p ascending, q > p), a fixed
    /// rotation formula, and a fixed iteration cap — deterministic
    /// eigenpairs for a symmetric matrix. `vectors[row][column]` holds the
    /// eigenvector components (eigenvector `column` ↔ eigenvalue at the same
    /// column index of the converged diagonal).
    static func jacobiEigenvalues(_ matrix: [[Double]]) -> (values: [Double], vectors: [[Double]]) {
        let size = matrix.count
        guard size > 0 else { return ([], []) }
        var a = matrix
        var v = (0..<size).map { row in (0..<size).map { column -> Double in row == column ? 1 : 0 } }

        var frobenius = 0.0
        for row in 0..<size {
            for column in 0..<size { frobenius += a[row][column] * a[row][column] }
        }
        let tolerance = 1e-14 * max(frobenius, 1e-300)

        for _ in 0..<60 {
            var off = 0.0
            for row in 0..<size {
                for column in (row + 1)..<size { off += a[row][column] * a[row][column] }
            }
            if off < tolerance { break }

            for p in 0..<(size - 1) {
                for q in (p + 1)..<size {
                    let apq = a[p][q]
                    if abs(apq) < 1e-300 { continue }
                    let tau = (a[q][q] - a[p][p]) / (2 * apq)
                    let t = (tau >= 0 ? 1.0 : -1.0) / (abs(tau) + (1 + tau * tau).squareRoot())
                    let cosine = 1 / (1 + t * t).squareRoot()
                    let sine = t * cosine
                    for i in 0..<size {
                        let aip = a[i][p], aiq = a[i][q]
                        a[i][p] = cosine * aip - sine * aiq
                        a[i][q] = sine * aip + cosine * aiq
                    }
                    for i in 0..<size {
                        let api = a[p][i], aqi = a[q][i]
                        a[p][i] = cosine * api - sine * aqi
                        a[q][i] = sine * api + cosine * aqi
                    }
                    for i in 0..<size {
                        let vip = v[i][p], viq = v[i][q]
                        v[i][p] = cosine * vip - sine * viq
                        v[i][q] = sine * vip + cosine * viq
                    }
                }
            }
        }
        return ((0..<size).map { a[$0][$0] }, v)
    }
}
