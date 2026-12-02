import CoreGraphics
import Foundation

/// Pure value-type force-directed layout (spec FR-4, §6.5).
///
/// Contract: nodes + links in → positions out, **deterministic** for the same input
/// (including the seed), stabilizing to a readable static arrangement. No SwiftUI
/// dependency, no global state, `Sendable` — so it computes off the main actor
/// (NFR-1) and future iOS targets reuse it unchanged.
///
/// Algorithm: Fruchterman–Reingold (repulsion between all near-by nodes,
/// spring attraction along links, temperature-cooled displacement), with the
/// paper's grid variant for repulsion: each node interacts only with occupants
/// of its 3×3 grid-cell neighborhood, which keeps the per-iteration cost ~O(n)
/// instead of O(n²) — required for the NFR-1 2,000-node budget.
///
/// Determinism:
/// 1. Nodes are sorted by id before anything else happens (id-ordering stability:
///    the server's node/link order is unspecified, spec §3.2, so it must not matter).
/// 2. Initial positions come from a seeded SplitMix64 PRNG (never `Foundation.random`).
/// 3. The simulation is a fixed sequence of pure-arithmetic iterations with an
///    early-exit convergence check — same input ⇒ same iteration count ⇒ bit-identical
///    output.
///
/// Tolerance (spec §3.2): links whose endpoints are not in the node set (dangling,
/// days-window artifacts) are skipped silently — no error.
public struct ForceLayout: Sendable {
    public struct LayoutNode: Hashable, Sendable {
        public let id: String
        public init(id: String) { self.id = id }
    }

    public struct LayoutLink: Hashable, Sendable {
        public let source: String
        public let target: String
        public init(source: String, target: String) {
            self.source = source
            self.target = target
        }
    }

    /// The layout output. Positions are normalized into a fixed square canvas
    /// `[0, side] × [0, side]` (with margin), so callers don't rescale per graph.
    public struct Result: Equatable, Sendable {
        public let positions: [String: CGPoint]
        public let iterationsRun: Int
        public let converged: Bool
    }

    // MARK: - Constants (no external knobs — FR-4's arrangement quality is tuned once)

    private enum Constant {
        /// Ideal spring length k (also the repulsion scale; FR: area = n·k²).
        static let k: Double = 60
        /// Repulsion cutoff — also the grid cell size; nodes farther apart than
        /// the 3×3 cell neighborhood contribute (negligible) zero force.
        static let cutoff: Double = 2 * k
        static let maxIterations = 150
        /// Converged when the MEAN per-node displacement drops below this. The mean
        /// (not the max) is the signal: at equilibrium the net force on the average
        /// node vanishes, while a few grid-boundary nodes keep small-magnitude
        /// jitter that would otherwise mask convergence.
        static let epsilon: Double = k / 50
        /// Never report convergence before this many iterations (let it spread).
        static let convergenceFloor = 25
        static let outputSide: Double = 1000
        static let outputMargin: Double = 40
    }

    private let ids: [String]
    private let edges: [(Int, Int)]
    private let seed: UInt64

    public init(nodes: [LayoutNode], links: [LayoutLink], seed: UInt64 = 0) {
        // Sort by id for id-ordering stability; dedupe defensively (ids are unique
        // in a valid /graph payload).
        let sortedIDs = Set(nodes.map(\.id)).sorted()
        var index: [String: Int] = [:]
        index.reserveCapacity(sortedIDs.count)
        for (position, id) in sortedIDs.enumerated() { index[id] = position }

        var resolved: [(Int, Int)] = []
        resolved.reserveCapacity(links.count)
        for link in links {
            // Dangling endpoints (spec §3.2) and self-loops: skip silently.
            guard let source = index[link.source],
                  let target = index[link.target],
                  source != target
            else { continue }
            resolved.append((min(source, target), max(source, target)))
        }
        // Canonicalize: identical edge multiset → identical accumulation order →
        // bit-identical forces regardless of input link order/direction. Floating
        // point addition is not associative, so the iteration sequence must not
        // depend on how the server happened to order/direct its links. Edges are
        // packed (a < b ⇒ a·count + b) into unique, sorted Int keys.
        let count = sortedIDs.count
        let uniqueKeys = Set(resolved.map { edge in edge.0 * count + edge.1 })
        resolved = uniqueKeys.sorted().map { key in (key / count, key % count) }

        self.ids = sortedIDs
        self.edges = resolved
        self.seed = seed
    }

    public var nodeCount: Int { ids.count }
    public var edgeCount: Int { edges.count }

    // MARK: - Simulation

    public func compute() -> Result {
        let n = ids.count
        let side = Constant.k * Double(max(n, 1)).squareRoot()
        let center = CGPoint(x: Constant.outputSide / 2, y: Constant.outputSide / 2)
        guard n > 1 else {
            guard n == 1 else { return Result(positions: [:], iterationsRun: 0, converged: true) }
            return Result(positions: [ids[0]: center], iterationsRun: 0, converged: true)
        }

        // 1. Deterministic initial positions: uniform in a disc (sqrt for area
        //    uniformity), seeded — never system randomness.
        var random = SplitMix64(seed: seed)
        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let angle = random.unit() * 2 * .pi
            let radius = random.unit().squareRoot() * side / 2
            x[i] = radius * cos(angle)
            y[i] = radius * sin(angle)
        }

        let k = Constant.k
        let cell = Constant.cutoff
        let temperature0 = side / 8
        var iterationsRun = 0
        var converged = false

        // 2. Cooled iterations.
        for iteration in 0..<Constant.maxIterations {
            iterationsRun = iteration + 1

            // 2a. Occupancy grid (rebuilt each iteration — nodes move).
            var grid: [Int64: [Int]] = [:]
            grid.reserveCapacity(n * 2)
            var cellX = [Int64](repeating: 0, count: n)
            var cellY = [Int64](repeating: 0, count: n)
            for i in 0..<n {
                let cx = Int64((x[i] / cell).rounded(.down))
                let cy = Int64((y[i] / cell).rounded(.down))
                cellX[i] = cx
                cellY[i] = cy
                grid[cx &* Self.gridStride &+ cy, default: []].append(i)
            }

            var dx = [Double](repeating: 0, count: n)
            var dy = [Double](repeating: 0, count: n)

            // 2b. Repulsion within the 3×3 cell neighborhood (FR grid variant).
            for i in 0..<n {
                let cx = cellX[i]
                let cy = cellY[i]
                for gx in (cx - 1)...(cx + 1) {
                    for gy in (cy - 1)...(cy + 1) {
                        guard let occupants = grid[gx &* Self.gridStride &+ gy] else { continue }
                        for j in occupants where j != i {
                            var vectorX = x[i] - x[j]
                            var vectorY = y[i] - y[j]
                            var distance = (vectorX * vectorX + vectorY * vectorY).squareRoot()
                            if distance < 1 {
                                // Coincident nodes: deterministic index-based nudge.
                                vectorX = i < j ? 1 : -1
                                vectorY = (i & 1) == 0 ? 1 : -1
                                distance = 1
                            }
                            let force = k * k / distance
                            let scale = force / distance // force × unit-vector components
                            dx[i] += vectorX * scale
                            dy[i] += vectorY * scale
                        }
                    }
                }
            }

            // 2c. Spring attraction along links (edge direction is irrelevant
            //    to the symmetric spring — FR-4 renders direction via color/labels).
            for (source, target) in edges {
                let vectorX = x[target] - x[source]
                let vectorY = y[target] - y[source]
                let distance = (vectorX * vectorX + vectorY * vectorY).squareRoot()
                guard distance > 0.01 else { continue }
                let force = distance * distance / k
                let unitX = vectorX / distance
                let unitY = vectorY / distance
                dx[source] += force * unitX
                dy[source] += force * unitY
                dx[target] -= force * unitX
                dy[target] -= force * unitY
            }

            // 2d. Apply displacement, clamped by the iteration temperature, then
            // test convergence on the mean applied movement.
            let temperature = temperature0 * (1 - Double(iteration) / Double(Constant.maxIterations))
            var totalMove: Double = 0
            for i in 0..<n {
                let length = (dx[i] * dx[i] + dy[i] * dy[i]).squareRoot()
                guard length > 0 else { continue }
                let step = min(length, temperature)
                let applied = step / length
                x[i] += dx[i] * applied
                y[i] += dy[i] * applied
                totalMove += step
            }

            let meanMove = totalMove / Double(n)
            if iteration >= Constant.convergenceFloor && meanMove < Constant.epsilon {
                converged = true
                break
            }
        }

        // 3. Normalize into the fixed output canvas (deterministic).
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for i in 0..<n {
            minX = min(minX, x[i]); maxX = max(maxX, x[i])
            minY = min(minY, y[i]); maxY = max(maxY, y[i])
        }
        let width = max(maxX - minX, 1)
        let height = max(maxY - minY, 1)
        let available = Constant.outputSide - 2 * Constant.outputMargin
        let scale = available / max(width, height)

        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(n)
        for i in 0..<n {
            let nx = Constant.outputMargin + (x[i] - minX) * scale
                + (available - width * scale) / 2
            let ny = Constant.outputMargin + (y[i] - minY) * scale
                + (available - height * scale) / 2
            positions[ids[i]] = CGPoint(x: nx, y: ny)
        }
        return Result(positions: positions, iterationsRun: iterationsRun, converged: converged)
    }

    private static let gridStride: Int64 = 4_194_319
}

/// SplitMix64 — a tiny deterministic PRNG (fixed output for a fixed state; no
/// system entropy anywhere in the layout).
private struct SplitMix64: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }
}
