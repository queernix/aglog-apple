import CoreGraphics
import Foundation

/// Pure value-type force-directed layout (spec FR-4, §6.5).
///
/// Contract: nodes + links in → positions out, **deterministic** for the same input
/// (including the seed), stabilizing to a readable static arrangement. No SwiftUI
/// dependency, no global state, `Sendable` — so it computes off the main actor
/// (NFR-1) and future iOS targets reuse it unchanged.
///
/// Algorithm: Fruchterman–Reingold (repulsion between near-by nodes, spring
/// attraction along links, temperature-cooled displacement), with the paper's
/// grid variant for repulsion: each node interacts only with occupants of its
/// 3×3 grid-cell neighborhood, which keeps the per-iteration cost ~O(n)
/// instead of O(n²) — required for the NFR-1 2,000-node budget.
///
/// Hub-aware tuning (the first real graph — 253 nodes/526 links with seven
/// degree-22..47 mega-hubs — rendered as a hairball under the constant-k
/// variant; readability is now GATED by tests over a density-matched fixture):
/// 1. **Multi-scale initialization**: high-degree hubs are placed first on a
///    coarse ring, their direct neighbors on circles around each hub, and only
///    the remainder takes seeded random positions. Hub-first placement is the
///    single biggest readability win on hub-heavy graphs — the main iterations
///    start from an arrangement that already has spread-out hub neighborhoods.
/// 2. **Degree-scaled forces**: a node's repulsion weight grows with its
///    degree (hubs get large exclusion zones), and each link's ideal spring
///    length is the base k scaled by the geometric mean of its endpoint
///    weights (hub spokes stretch so a 47-neighbor ring has room to fan out).
/// 3. **Post-normalization polish** (output-canvas space, still pure math):
///    an angular-equalization pass that fans each hub's direct neighbors into
///    an even ring (preserving their sorted bearing order and radius), then a
///    relaxation pass that pushes any pair of node centers closer than
///    `separationTarget` apart — the quantified "no overlapping nodes at
///    rest" guarantee measured by `ReadabilityMetrics.minimumSeparation`.
///
/// Determinism:
/// 1. Nodes are sorted by id before anything else happens (id-ordering stability:
///    the server's node/link order is unspecified, spec §3.2, so it must not matter).
/// 2. Initial positions come from a seeded SplitMix64 PRNG (never `Foundation.random`).
/// 3. The simulation is a fixed sequence of pure-arithmetic iterations with an
///    early-exit convergence check — same input ⇒ same iteration count ⇒ bit-identical
///    output. The polish passes are fixed-order sweeps over id-sorted indices.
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
    /// `[0, side] × [0, side]` (with margin), so callers don't rescale per
    /// graph; `compute(aspect:)` then maps that square output onto the
    /// canvas's aspect (the bounded anisotropic `AspectMapping` — stretch
    /// cap 4, both factors ≥ 1, aspect 1 = the identity square output).
    public struct Result: Equatable, Sendable {
        public let positions: [String: CGPoint]
        public let iterationsRun: Int
        public let converged: Bool

        /// Smallest center-to-center distance in the output (FR-4 seam: layout
        /// quality is observable at runtime, so regressions are visible in-app).
        public var minimumSeparation: Double {
            ReadabilityMetrics.minimumSeparation(positions: positions)
        }
    }

    // MARK: - Constants (no external knobs — FR-4's arrangement quality is tuned once)

    private enum Constant {
        /// Ideal spring length k (also the repulsion scale; FR: area = n·k²).
        static let k: Double = 60
        /// Repulsion cutoff — also the grid cell size. Scaled by the largest node
        /// weight so hub exclusion zones fit inside the neighborhood window.
        static func cutoff(maxWeight: Double) -> Double {
            2 * k * min(maxWeight, cellWeightCap)
        }
        static let maxIterations = 120
        /// Converged when the MEAN per-node displacement drops below this. The mean
        /// (not the max) is the signal: at equilibrium the net force on the average
        /// node vanishes, while a few grid-boundary nodes keep small-magnitude
        /// jitter that would otherwise mask convergence.
        static let epsilon: Double = k / 50
        /// Never report convergence before this many iterations (let it spread).
        static let convergenceFloor = 25
        static let outputSide: Double = 1000
        static let outputMargin: Double = 40

        // Hub-aware tuning (calibrated against the density-matched fixture,
        // Tests/DensityMatchedGraph.swift — see the readability gates).
        /// Nodes at/above this degree are hubs: multi-scale init + polish passes.
        static let hubDegreeFloor = 12
        /// Repulsion weight = 1 + weightGain·ln(1+degree) — hubs repel ~3× base.
        static let weightGain: Double = 0.5
        /// Grid cell weight cap (perf: keeps the 3×3 neighborhood cheap on the
        /// 1k synthetic graph, where session hubs reach weight ~2.5).
        static let cellWeightCap: Double = 2.0
        /// Per-link ideal length k·sqrt(w_source·w_target), capped at k×this.
        static let maxEdgeStretch: Double = 2.5
        /// Hub ring radius in the multi-scale init, as a multiple of the hub's
        /// heaviest spoke length.
        static let initHubRingFactor: Double = 1.0
        /// Post-pass target: minimum center-to-center separation (output points).
        /// 24pt gate in the readability tests; enforced at 32pt for margin.
        static let separationTarget: Double = 32
        /// The relaxation pass shrinks the target as graphs approach dense
        /// packing (a 1k-node canvas cannot give every pair 32pt).
        static func separationTarget(nodeCount: Int) -> Double {
            let available = outputSide - 2 * outputMargin
            let hexPacked = (2 * available * available / (3.0.squareRoot() * Double(max(nodeCount, 2)))).squareRoot()
            return min(separationTarget, 0.7 * hexPacked)
        }
        static let separationSweeps = 40
        /// Each relaxation sweep pushes pairs apart by this fraction of the overlap.
        static let separationRelax: Double = 0.5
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

    /// Run the layout. `aspect` (the canvas's width/height, default 1) maps
    /// the square-normalized output onto the canvas's aspect at the very end
    /// — the ASPECT-AWARE NORMALIZATION source fix for the fill×fit
    /// divergence (see `AspectMapping`): the live-refresh cover-fill
    /// (`GraphModel.fillVisibleViewport`) scales uniformly, so a square
    /// bounding box on a non-square canvas overfilled the short axis 1.6×,
    /// and ⌘0's re-fit to the overfilled bounds compounded per live-removal
    /// cycle until the required scale fell below the fit floor. Both stretch
    /// factors are ≥ 1, so the separation polish's guarantees survive the
    /// mapping; the degenerate n ≤ 1 outputs sit ON the canvas center, which
    /// the mapping leaves unchanged. Deterministic: same inputs ⇒ same
    /// output, and `aspect` 1 is the identity (byte-identical to the
    /// pre-aspect square output — the pure square-canvas gates stand).
    public func compute(aspect: Double = 1) -> Result {
        let n = ids.count
        let center = CGPoint(x: Constant.outputSide / 2, y: Constant.outputSide / 2)
        guard n > 1 else {
            guard n == 1 else { return Result(positions: [:], iterationsRun: 0, converged: true) }
            return Result(positions: [ids[0]: center], iterationsRun: 0, converged: true)
        }
        let side = Constant.k * Double(n).squareRoot()

        // 0. Degree profile → weights, hub set, adjacency (all id-order stable).
        var degree = [Int](repeating: 0, count: n)
        for (source, target) in edges {
            degree[source] += 1
            degree[target] += 1
        }
        var weight = [Double](repeating: 1, count: n)
        for i in 0..<n {
            weight[i] = 1 + Constant.weightGain * log(1 + Double(degree[i]))
        }
        let hubs = (0..<n).filter { degree[$0] >= Constant.hubDegreeFloor } // id order
        var adjacency: [[Int]] = Array(repeating: [], count: n)
        for (source, target) in edges {
            adjacency[source].append(target)
            adjacency[target].append(source)
        }
        var edgeK = [Double](repeating: Constant.k, count: edges.count)
        for (e, (source, target)) in edges.enumerated() {
            edgeK[e] = min(
                Constant.k * (weight[source] * weight[target]).squareRoot(),
                Constant.k * Constant.maxEdgeStretch
            )
        }

        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        var random = SplitMix64(seed: seed)

        // 1. Multi-scale initialization: hubs first, then their neighborhoods,
        //    then the seeded disc for everything else. `hubOf` records each
        //    non-hub node's ring assignment (highest-degree adjacent hub,
        //    ties → lowest index) — reused by the post-layout fan polish.
        var hubOf = [Int](repeating: -1, count: n)
        if !hubs.isEmpty {
            for i in 0..<n where degree[i] < Constant.hubDegreeFloor {
                var best = -1
                var bestDegree = -1
                for j in adjacency[i] where degree[j] >= Constant.hubDegreeFloor {
                    if degree[j] > bestDegree { best = j; bestDegree = degree[j] }
                }
                hubOf[i] = best
            }
        }

        if hubs.isEmpty {
            for i in 0..<n { Self.randomDiscPoint(&random, side, &x, &y, i) }
        } else {
            // 1a. Hubs on a coarse ring (even angles, half-step offset).
            let hubRingRadius = side / 2
            for (h, hub) in hubs.enumerated() {
                let angle = 2 * .pi * (Double(h) + 0.5) / Double(hubs.count)
                x[hub] = hubRingRadius * cos(angle)
                y[hub] = hubRingRadius * sin(angle)
            }
            // 1b. Ring members on a circle around their hub. Spoke length =
            //     the node's ideal edge length toward that hub.
            var ringIndex = [Int](repeating: 0, count: n)
            for i in 0..<n {
                let hub = hubOf[i]
                guard hub >= 0 else {
                    Self.randomDiscPoint(&random, side, &x, &y, i)
                    continue
                }
                var spokeK = Constant.k
                for (e, (source, target)) in edges.enumerated() {
                    if (source == i && target == hub) || (source == hub && target == i) {
                        spokeK = edgeK[e]
                        break
                    }
                }
                let count = Double(adjacency[hub].filter { hubOf[$0] == hub }.count)
                let angle = 2 * .pi * (Double(ringIndex[hub]) + 0.5) / count
                    + 2 * .pi * Double(hub) / Double(n)
                ringIndex[hub] += 1
                let radius = spokeK * Constant.initHubRingFactor
                x[i] = x[hub] + radius * cos(angle)
                y[i] = y[hub] + radius * sin(angle)
            }
        }

        let k = Constant.k
        let cell = Constant.cutoff(maxWeight: weight.max() ?? 1)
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

            // 2b. Repulsion within the 3×3 cell neighborhood (FR grid variant),
            //     scaled by BOTH endpoint weights — hubs keep large exclusion
            //     zones, leaves stay cheap to separate.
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
                            let force = k * k * weight[i] * weight[j] / distance
                            let scale = force / distance // force × unit-vector components
                            dx[i] += vectorX * scale
                            dy[i] += vectorY * scale
                        }
                    }
                }
            }

            // 2c. Spring attraction along links, each toward its own ideal
            //     length (hub spokes stretch, leaf links stay compact).
            for (e, (source, target)) in edges.enumerated() {
                let vectorX = x[target] - x[source]
                let vectorY = y[target] - y[source]
                let distance = (vectorX * vectorX + vectorY * vectorY).squareRoot()
                guard distance > 0.01 else { continue }
                let ideal = edgeK[e]
                let force = distance * distance / ideal
                let unitX = vectorX / distance
                let unitY = vectorY / distance
                dx[source] += force * unitX
                dy[source] += force * unitY
                dx[target] -= force * unitX
                dy[target] -= force * unitY
            }

            // 2d. Apply displacement, clamped by the iteration temperature, then
            //     test convergence on the mean applied movement.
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

        for i in 0..<n {
            x[i] = Constant.outputMargin + (x[i] - minX) * scale
                + (available - width * scale) / 2
            y[i] = Constant.outputMargin + (y[i] - minY) * scale
                + (available - height * scale) / 2
        }

        // 4. Readability polish (output space): even hub fans, then separation.
        if !hubs.isEmpty {
            equalizeHubFans(hubs: hubs, hubOf: hubOf, degrees: degree, x: &x, y: &y)
        }
        enforceSeparation(x: &x, y: &y)

        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(n)
        for i in 0..<n {
            positions[ids[i]] = CGPoint(x: x[i], y: y[i])
        }
        // Aspect-aware output: map the square canvas onto the canvas's aspect
        // (identity at aspect 1 — see compute(aspect:)).
        return Result(
            positions: AspectMapping.applied(to: positions, aspect: aspect),
            iterationsRun: iterationsRun,
            converged: converged
        )
    }

    // MARK: - Polish passes (deterministic, fixed-order sweeps)

    /// One seeded uniform-disc point for the multi-scale init.
    private static func randomDiscPoint(
        _ random: inout SplitMix64,
        _ side: Double,
        _ x: inout [Double],
        _ y: inout [Double],
        _ i: Int
    ) {
        let angle = random.unit() * 2 * .pi
        let radius = random.unit().squareRoot() * side / 2
        x[i] = radius * cos(angle)
        y[i] = radius * sin(angle)
    }

    /// Fans each hub's assigned ring members into an even circle: members keep
    /// their distance to the hub (stretched to fit head-to-head separation) but
    /// their bearings are redistributed to evenly-spaced angles, preserving the
    /// sorted bearing order. Kills the "all neighbors stacked one way" failure
    /// mode the real graph exposed.
    ///
    /// Determinism/ordering discipline: hubs are processed by DESCENDING degree
    /// (ties → index order), and only a node's OWN ring members move — a node
    /// belongs to exactly one ring (`hubOf`), and hub nodes are never ring
    /// members, so no pass undoes another's fan (the aglog↔hermes hub-hub edge
    /// must not drag an already-fanned hub across the canvas).
    private func equalizeHubFans(hubs: [Int], hubOf: [Int], degrees: [Int], x: inout [Double], y: inout [Double]) {
        let target = Constant.separationTarget(nodeCount: ids.count)
        var members: [Int: [Int]] = [:]
        for i in 0..<hubOf.count where hubOf[i] >= 0 {
            members[hubOf[i], default: []].append(i)
        }
        let orderedHubs = hubs.sorted { lhs, rhs in
            (degrees[lhs], rhs) > (degrees[rhs], lhs) // descending degree, ties → index order
        }
        for hub in orderedHubs {
            guard let ring = members[hub], ring.count >= 2 else { continue }
            // Stable sort by current bearing (ties keep index order).
            let sorted = ring.map { member in
                (member: member, bearing: atan2(y[member] - y[hub], x[member] - x[hub]))
            }
            let fanned = sorted.sorted { a, b in
                a.bearing < b.bearing || (a.bearing == b.bearing && a.member < b.member)
            }
            // Ring must be wide enough that an even fan clears the separation
            // target head-to-head: spacing = 2πr/m ≥ target.
            let fanRadius = max(
                Double(fanned.count) * target / (2 * .pi),
                fanned.map { hypot(x[$0.member] - x[hub], y[$0.member] - y[hub]) }.max() ?? 0
            )
            let first = fanned[0].bearing
            for (index, entry) in fanned.enumerated() {
                let angle = first + 2 * .pi * Double(index) / Double(fanned.count)
                x[entry.member] = x[hub] + fanRadius * cos(angle)
                y[entry.member] = y[hub] + fanRadius * sin(angle)
            }
        }
    }

    /// Relaxation pass: push every pair of node centers closer than the
    /// separation target apart (grid-bucketed Gauss–Seidel sweeps, walls
    /// clamped to the canvas). Returns the achieved minimum separation.
    @discardableResult
    private func enforceSeparation(x: inout [Double], y: inout [Double]) -> Double {
        let n = x.count
        let target = Constant.separationTarget(nodeCount: n)
        let margin = Constant.outputMargin
        let upper = Constant.outputSide - Constant.outputMargin
        let cell = target

        for _ in 0..<Constant.separationSweeps {
            var grid: [Int64: [Int]] = [:]
            var cellX = [Int64](repeating: 0, count: n)
            var cellY = [Int64](repeating: 0, count: n)
            for i in 0..<n {
                let cx = Int64((x[i] / cell).rounded(.down))
                let cy = Int64((y[i] / cell).rounded(.down))
                cellX[i] = cx
                cellY[i] = cy
                grid[cx &* Self.gridStride &+ cy, default: []].append(i)
            }

            var violations = 0
            for i in 0..<n {
                let cx = cellX[i]
                let cy = cellY[i]
                for gx in (cx - 1)...(cx + 1) {
                    for gy in (cy - 1)...(cy + 1) {
                        guard let occupants = grid[gx &* Self.gridStride &+ gy] else { continue }
                        for j in occupants where j > i {
                            var vectorX = x[j] - x[i]
                            var vectorY = y[j] - y[i]
                            var distance = (vectorX * vectorX + vectorY * vectorY).squareRoot()
                            if distance < 1 {
                                vectorX = ((i & 1) == 0) ? 1 : -1
                                vectorY = ((j & 1) == 0) ? 1 : -1
                                distance = 1
                            }
                            guard distance < target else { continue }
                            violations += 1
                            let push = (target - distance) * Constant.separationRelax / 2
                            let unitX = vectorX / distance
                            let unitY = vectorY / distance
                            x[i] -= unitX * push
                            y[i] -= unitY * push
                            x[j] += unitX * push
                            y[j] += unitY * push
                        }
                    }
                }
            }
            // Walls: keep the relaxed graph on the canvas.
            for i in 0..<n {
                x[i] = min(max(x[i], margin), upper)
                y[i] = min(max(y[i], margin), upper)
            }
            if violations == 0 { break }
        }

        var best = Double.greatestFiniteMagnitude
        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = hypot(x[i] - x[j], y[i] - y[j])
                if d < best { best = d }
            }
        }
        return best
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

// MARK: - Readability metrics (FR-4's arrangement quality, quantified)

/// Geometry assertions shared by the readability gates and the app: FR-4's bar is
/// a *readable* static arrangement, so "readable" is measured, not vibes. All
/// functions are pure value-type math over a layout's output — no UI, no state.
public enum ReadabilityMetrics: Sendable {
    /// The smallest center-to-center distance between any two laid-out nodes
    /// (output-canvas points). THE congestion metric: overlapping circles at
    /// rest are what the user called "very jumbled".
    /// O(n²) — fine at the graph sizes this client renders (≤ a few thousand).
    public static func minimumSeparation(positions: [String: CGPoint]) -> Double {
        let points = Array(positions.values)
        guard points.count > 1 else { return .infinity }
        var best = Double.greatestFiniteMagnitude
        for (index, a) in points.enumerated() {
            for offset in (index + 1)..<points.count {
                let b = points[offset]
                let d = hypot(a.x - b.x, a.y - b.y)
                if d < best { best = d }
            }
        }
        return best
    }

    /// The largest empty angular sector (degrees) between consecutive neighbors
    /// around `hubID`, looking outward from the hub. Neighbors stacked in one
    /// direction leave a huge empty sector; a healthy hub neighborhood has its
    /// neighbors spread around it, so no sector is large.
    /// Returns `nil` when the hub has fewer than two positioned neighbors.
    public static func largestEmptySectorDegrees(
        hubID: String,
        neighborIDs: [String],
        positions: [String: CGPoint]
    ) -> Double? {
        guard let hub = positions[hubID] else { return nil }
        var bearings: [Double] = []
        for id in neighborIDs {
            guard let p = positions[id] else { continue }
            bearings.append(atan2(p.y - hub.y, p.x - hub.x))
        }
        guard bearings.count >= 2 else { return nil }
        bearings.sort()
        // Wrap-around gap between the last and first bearing (+2π).
        var maxGap = bearings[0] + 2 * .pi - bearings[bearings.count - 1]
        for index in bearings.indices.dropLast() {
            maxGap = max(maxGap, bearings[index + 1] - bearings[index])
        }
        return maxGap * 180 / .pi
    }

    /// Hub-neighborhood spread (degrees) = 360° minus the largest empty sector:
    /// the angular extent the neighbors actually cover when viewed as one
    /// connected fan. Stacked-in-one-direction ≈ small; spread radially ≈
    /// 360°·(1 − 1/count). Saturates just under 360°.
    public static func hubSpreadDegrees(
        hubID: String,
        neighborIDs: [String],
        positions: [String: CGPoint]
    ) -> Double? {
        guard let gap = largestEmptySectorDegrees(hubID: hubID, neighborIDs: neighborIDs, positions: positions)
        else { return nil }
        return max(0, 360 - gap)
    }

    /// EDGE-NODE CROSSING PRESSURE (plan Step 2d's measurable goal): the
    /// number of edges whose segment passes within `nodeRadius` of a
    /// NON-endpoint node's center — the quantified form of the user's
    /// "edges overlap with nodes unnecessarily" complaint. An edge brushing
    /// a node it is not attached to reads as a tangle; radial arrangements
    /// (satellites in a middle band, groups inward) run group edges through
    /// empty radial space instead of the packed interior, and this count
    /// drops. `nodeRadius` is the drawn node radius at the measuring scale
    /// (`GraphViewport.baseNodeRadius` = 8pt at scale 1). Pure O(E·n) math —
    /// observable at runtime, gated by the grouped-arrangement tests.
    public static func edgeNodeCrossings(
        positions: [String: CGPoint],
        links: [(source: String, target: String)],
        nodeRadius: Double
    ) -> Int {
        let points = positions.sorted { $0.key < $1.key } // canonical order
        var crossings = 0
        for link in links {
            guard let a = positions[link.source], let b = positions[link.target] else { continue }
            for (id, p) in points where id != link.source && id != link.target {
                if pointToSegmentDistance(p, a, b) < nodeRadius {
                    crossings += 1
                }
            }
        }
        return crossings
    }

    /// Euclidean distance from `p` to the segment `a`–`b`.
    private static func pointToSegmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let abX = Double(b.x - a.x)
        let abY = Double(b.y - a.y)
        let lengthSquared = abX * abX + abY * abY
        if lengthSquared < 1e-12 {
            return hypot(Double(p.x - a.x), Double(p.y - a.y))
        }
        var t = (Double(p.x - a.x) * abX + Double(p.y - a.y) * abY) / lengthSquared
        t = min(max(t, 0), 1)
        let cx = Double(a.x) + t * abX
        let cy = Double(a.y) + t * abY
        return hypot(Double(p.x) - cx, Double(p.y) - cy)
    }
}
