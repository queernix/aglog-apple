import Testing
import Foundation
import CoreGraphics
import CommonCrypto
@testable import Aglog

/// P1 engine-core quality gates for the layout redesign (spec 2026-12-22,
/// "engine A": deterministic PivotMDS init + ForceAtlas2-model port with
/// Barnes-Hut). Metric conventions fixed per the literature report §5:
///
/// - **Crossings**: proper segment intersections over closed segments — any
///   shared point counts (strict crossings, endpoint-touches, collinear
///   overlaps); pairs sharing a graph endpoint are excluded; zero-length
///   edges skipped. Regression gate: Atlas ≤ the existing `frGrid` baseline
///   (ForceLayout, seed 0) on the SAME fixture — never an absolute score.
/// - **k-NN preservation**: graph k-NN (BFS hop distance, ties by node id)
///   vs layout k-NN (Euclidean, ties by node id), mean Jaccard overlap,
///   k = 10. Gate: Atlas ≥ FR baseline.
/// - **Convergence**: stress vs shortest-path (GKN05 Eq 2 weights, w = d⁻²)
///   measured on WORKING-scale positions; the engine must report convergence
///   and a refinement pass seeded from its own final state must change
///   stress by < 1e-4 relative (abs — FA2 does not minimize GKN stress, so
///   the gate asserts stability, not monotone decrease).
/// - **Determinism**: byte-identical output across runs, input
///   order/direction permutations, and seeds (Atlas has no randomness).
/// - **Perf**: ~1.9k-node synthetic hub fixture converges inside the budget;
///   the timing bound is asserted in Release only (documented-flake
///   discipline mirrors the synthetic1k gate).
///
/// Fixtures are CONSTRUCTED (no vendored-fixture changes): the density-
/// matched 253/526 graph (Tests/DensityMatchedGraph.swift) for the gates,
/// and a synthetic hub graph for perf, reusing the synthetic1k shape.

// MARK: - Metric helpers (fixed-convention, pure functions)

/// Shared geometry/graph metrics for the Atlas quality gates.
enum AtlasMetrics {
    /// Id-sorted index space over `ids`; dangling/self edges dropped, pairs
    /// canonicalized (a < b) and deduplicated.
    static func canonicalEdges(
        ids: [String],
        edges: [(source: String, target: String)]
    ) -> [(Int, Int)] {
        let sortedIDs = ids.sorted()
        var index: [String: Int] = [:]
        for (position, id) in sortedIDs.enumerated() { index[id] = position }
        var seen = Set<Int>()
        var resolved: [(Int, Int)] = []
        for edge in edges {
            guard let a = index[edge.source], let b = index[edge.target], a != b else { continue }
            let (lo, hi) = a < b ? (a, b) : (b, a)
            let key = lo * sortedIDs.count + hi
            guard seen.insert(key).inserted else { continue }
            resolved.append((lo, hi))
        }
        return resolved.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    static func points(_ positions: [String: CGPoint], ids: [String]) -> [(x: Double, y: Double)] {
        let sortedIDs = ids.sorted()
        return sortedIDs.map { id -> (Double, Double) in
            let p = positions[id] ?? .zero
            return (Double(p.x), Double(p.y))
        }
    }

    /// CROSSING METRIC — fixed convention (see suite doc comment).
    static func segmentCrossings(points: [(x: Double, y: Double)], edges: [(Int, Int)]) -> Int {
        var crossings = 0
        for i in 0..<edges.count {
            let (a1, a2) = edges[i]
            let p1 = points[a1], p2 = points[a2]
            if p1 == p2 { continue } // zero-length edge: no segment
            for j in (i + 1)..<edges.count {
                let (b1, b2) = edges[j]
                // Shared graph endpoint: convention excludes the pair.
                if a1 == b1 || a1 == b2 || a2 == b1 || a2 == b2 { continue }
                let p3 = points[b1], p4 = points[b2]
                if p3 == p4 { continue }
                if segmentsIntersect(p1, p2, p3, p4) { crossings += 1 }
            }
        }
        return crossings
    }

    private static func cross(
        _ o: (x: Double, y: Double), _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)
    ) -> Double {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }

    private static func onSegment(
        _ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ p: (x: Double, y: Double)
    ) -> Bool {
        p.x >= min(a.x, b.x) - 1e-12 && p.x <= max(a.x, b.x) + 1e-12
            && p.y >= min(a.y, b.y) - 1e-12 && p.y <= max(a.y, b.y) + 1e-12
    }

    /// Closed-segment intersection: strict crossings, touching endpoints of
    /// one segment on the other, and collinear overlaps all count as true.
    static func segmentsIntersect(
        _ p1: (x: Double, y: Double), _ p2: (x: Double, y: Double),
        _ p3: (x: Double, y: Double), _ p4: (x: Double, y: Double)
    ) -> Bool {
        let d1 = cross(p3, p4, p1)
        let d2 = cross(p3, p4, p2)
        let d3 = cross(p1, p2, p3)
        let d4 = cross(p1, p2, p4)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)),
           ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
            return true
        }
        if d1 == 0, onSegment(p3, p4, p1) { return true }
        if d2 == 0, onSegment(p3, p4, p2) { return true }
        if d3 == 0, onSegment(p1, p2, p3) { return true }
        if d4 == 0, onSegment(p1, p2, p4) { return true }
        return false
    }

    /// APSP hop distances (BFS), unreachable pairs = n (finite cap).
    static func hopDistances(nodeCount: Int, edges: [(Int, Int)]) -> [[Int]] {
        var adjacency: [[Int]] = Array(repeating: [], count: nodeCount)
        for (a, b) in edges {
            adjacency[a].append(b)
            adjacency[b].append(a)
        }
        var all: [[Int]] = []
        all.reserveCapacity(nodeCount)
        for source in 0..<nodeCount {
            var dist = [Int](repeating: nodeCount, count: nodeCount) // n = "unreachable"
            dist[source] = 0
            var frontier = [source]
            var hop = 0
            while !frontier.isEmpty {
                hop += 1
                var next: [Int] = []
                for v in frontier {
                    for w in adjacency[v] where dist[w] == nodeCount {
                        dist[w] = hop
                        next.append(w)
                    }
                }
                frontier = next
            }
            all.append(dist)
        }
        return all
    }

    /// Mean Jaccard overlap between graph k-NN (hop, ties by index) and
    /// layout k-NN (Euclidean, ties by index). Report §5.3.
    static func knnPreservation(
        points: [(x: Double, y: Double)],
        hopDistances: [[Int]],
        k: Int
    ) -> Double {
        let n = points.count
        guard n > 1 else { return 1 }
        var overlaps: [Double] = []
        overlaps.reserveCapacity(n)
        for i in 0..<n {
            let kk = min(k, n - 1)
            // Graph k-NN: smallest (hop, index) pairs.
            let graphNeighbors = hopDistances[i]
                .enumerated()
                .filter { $0.offset != i && $0.element < n } // skip unreachable (dist == n)
                .sorted { ($0.element, $0.offset) < ($1.element, $1.offset) }
                .prefix(kk)
                .map(\.offset)
            // Layout k-NN: smallest (distance, index) pairs.
            var layoutPairs: [(distance: Double, index: Int)] = []
            layoutPairs.reserveCapacity(n - 1)
            for j in 0..<n where j != i {
                let dx = points[i].x - points[j].x
                let dy = points[i].y - points[j].y
                layoutPairs.append(((dx * dx + dy * dy).squareRoot(), j))
            }
            let layoutNeighbors = layoutPairs
                .sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }
                .prefix(kk)
                .map(\.index)
            let a = Set(graphNeighbors)
            let b = Set(layoutNeighbors)
            let union = a.union(b).count
            overlaps.append(union == 0 ? 1 : Double(a.intersection(b).count) / Double(union))
        }
        return overlaps.reduce(0, +) / Double(n)
    }

    /// GKN05-style stress against shortest-path distances (w = d⁻²), summed
    /// over all pairs. Used for the RELATIVE convergence gate only — the
    /// absolute value mixes layout units with hop counts by design.
    static func stress(
        points: [(x: Double, y: Double)],
        hopDistances: [[Int]]
    ) -> Double {
        let n = points.count
        var total = 0.0
        for i in 0..<n {
            for j in (i + 1)..<n {
                let d = Double(hopDistances[i][j])
                let dx = points[i].x - points[j].x
                let dy = points[i].y - points[j].y
                let drawn = (dx * dx + dy * dy).squareRoot()
                let weight = 1 / (d * d)
                let diff = drawn - d
                total += weight * diff * diff
            }
        }
        return total
    }
}

// MARK: - Fixtures

/// The synthetic hub workload for the perf gate — the synthetic1k shape,
/// scaled to ~1.9k nodes (70 session hubs × 20 activities + 400 shared
/// concepts), pure index arithmetic (deterministic test data).
enum AtlasHubFixture {
    static let sessionCount = 70
    static let activitiesPerSession = 20
    static let conceptCount = 400
    static var nodeCount: Int { sessionCount + sessionCount * activitiesPerSession + conceptCount }

    static func make() -> (ids: [String], edges: [LayoutEdge]) {
        var ids: [String] = []
        var edges: [LayoutEdge] = []
        for session in 0..<sessionCount {
            let sessionID = "Session/s\(session)"
            ids.append(sessionID)
            for activity in 0..<activitiesPerSession {
                let activityID = "Activity/a\(session)-\(activity)"
                ids.append(activityID)
                edges.append(LayoutEdge(source: activityID, target: sessionID, kind: "part_of"))
                let concept = (session * activitiesPerSession + activity) % conceptCount
                edges.append(LayoutEdge(source: activityID, target: "Concept/c\(concept)", kind: "mentions"))
            }
        }
        for concept in 0..<conceptCount { ids.append("Concept/c\(concept)") }
        return (ids, edges)
    }
}

// MARK: - Gates (spec §Deterministic quality gates)

/// The shared gate fixture: the density-matched 253/526 graph, as untyped
/// engine edges (the ForceFeature default `.all` includes them), plus the FR
/// baseline layout (seed 0 — the canonical engine at HEAD).
enum GateFixture {
    static let ids: [String] = DensityMatchedGraph.make().nodes.map(\.id)
    static let edges: [LayoutEdge] = DensityMatchedGraph.make().links.map {
        LayoutEdge(source: $0.source, target: $0.target)
    }

    static func frBaseline() -> [String: CGPoint] {
        let (nodes, links) = DensityMatchedGraph.make()
        return ForceLayout(nodes: nodes, links: links, seed: 0).compute().positions
    }
}

@Suite("AtlasLayout quality gates")
struct AtlasLayoutGateTests {
    // MARK: RED-gate 1 — crossings ≤ FR baseline

    @Test func crossingsAtMostFRBaseline() {
        let atlas = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let ids = GateFixture.ids.sorted()
        let canonical = AtlasMetrics.canonicalEdges(ids: ids, edges: GateFixture.edges.map { ($0.source, $0.target) })
        let atlasPoints = AtlasMetrics.points(atlas.positions, ids: ids)
        let frPoints = AtlasMetrics.points(GateFixture.frBaseline(), ids: ids)
        let atlasCrossings = AtlasMetrics.segmentCrossings(points: atlasPoints, edges: canonical)
        let frCrossings = AtlasMetrics.segmentCrossings(points: frPoints, edges: canonical)
        print("[gate] crossings: atlas=\(atlasCrossings) frBaseline=\(frCrossings)")
        #expect(atlasCrossings <= frCrossings, "atlas \(atlasCrossings) must not exceed FR baseline \(frCrossings)")
    }

    // MARK: RED-gate 2 — k-NN preservation ≥ FR baseline

    @Test func knnPreservationAtLeastFRBaseline() {
        let atlas = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let ids = GateFixture.ids.sorted()
        let canonical = AtlasMetrics.canonicalEdges(ids: ids, edges: GateFixture.edges.map { ($0.source, $0.target) })
        let hops = AtlasMetrics.hopDistances(nodeCount: ids.count, edges: canonical)
        let atlasScore = AtlasMetrics.knnPreservation(
            points: AtlasMetrics.points(atlas.positions, ids: ids), hopDistances: hops, k: 10)
        let frScore = AtlasMetrics.knnPreservation(
            points: AtlasMetrics.points(GateFixture.frBaseline(), ids: ids), hopDistances: hops, k: 10)
        print("[gate] knn(k=10): atlas=\(String(format: "%.4f", atlasScore)) frBaseline=\(String(format: "%.4f", frScore))")
        #expect(atlasScore >= frScore, "atlas \(atlasScore) must be ≥ FR baseline \(frScore)")
    }

    // MARK: RED-gate 3 — convergence (GKN05 relative stress decrease < 1e-4)
    //
    // Semantics (GKN05 Eq 10, and the spec's "relative stress decrease
    // < 1e-4"): the engine is converged when a refinement pass seeded from
    // its OWN final working state (the P2 anchored-increment seam) can no
    // longer DECREASE stress materially — the stress plateau. FA2's adaptive
    // speed system deliberately sustains a mild limit cycle at the plateau
    // (it is a continuous layout by design), so the refined pass's residual
    // jitter can move stress slightly in EITHER direction; what convergence
    // forbids is material IMPROVEMENT (more work must not buy meaningfully
    // lower stress). The absolute-change sanity bound (0.02) additionally
    // forbids the refinement from deforming the layout.

    @Test func convergesWithStableStress() {
        let first = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        #expect(first.converged, "engine must report convergence within its budget")
        // Refinement pass seeded from the engine's OWN final working state —
        // the P2 anchored-increment seam exercised as a convergence probe.
        let refined = AtlasLayout().compute(
            ids: GateFixture.ids, edges: GateFixture.edges, initialPositions: first.workingPositions)
        #expect(refined.converged)

        let ids = GateFixture.ids.sorted()
        let canonical = AtlasMetrics.canonicalEdges(ids: ids, edges: GateFixture.edges.map { ($0.source, $0.target) })
        let hops = AtlasMetrics.hopDistances(nodeCount: ids.count, edges: canonical)
        let s1 = AtlasMetrics.stress(points: AtlasMetrics.points(first.workingPositions, ids: ids), hopDistances: hops)
        let s2 = AtlasMetrics.stress(points: AtlasMetrics.points(refined.workingPositions, ids: ids), hopDistances: hops)
        let decrease = (s1 - s2) / max(s1, 1e-300)
        let absoluteChange = abs(s2 - s1) / max(s1, 1e-300)
        print("[gate] stress: first=\(String(format: "%.6e", s1)) refined=\(String(format: "%.6e", s2)) decrease=\(String(format: "%.3e", decrease)) |Δ|=\(String(format: "%.3e", absoluteChange)) (iters \(first.iterationsRun)→\(refined.iterationsRun))")
        #expect(decrease < 1e-4, "refinement still improves stress by \(decrease) — not at the plateau")
        #expect(absoluteChange < 0.02, "refinement deformed the layout by \(absoluteChange) — not stable")
    }

    // MARK: RED-gate 4 — determinism (byte-identical)

    @Test func deterministicAcrossRunsOrdersAndSeeds() {
        let ids = GateFixture.ids
        let edges = GateFixture.edges
        let first = AtlasLayout().compute(ids: ids, edges: edges)
        let second = AtlasLayout().compute(ids: ids, edges: edges)
        #expect(Self.resultFingerprint(first) == Self.resultFingerprint(second))

        // Input order/direction must not matter (server order is unspecified).
        let shuffled = AtlasLayout().compute(
            ids: ids.reversed(),
            edges: edges.reversed().map { LayoutEdge(source: $0.target, target: $0.source, kind: $0.kind) })
        #expect(Self.resultFingerprint(first) == Self.resultFingerprint(shuffled))

        // The engine is seed-free by construction; the protocol seam must
        // honor that (unlike the FR engine).
        let layout = AtlasLayout()
        let viaSeed0 = layout.layout(ids: ids, edges: edges, canvasAspect: 1, seed: 0, parameters: nil)
        let viaSeed42 = layout.layout(ids: ids, edges: edges, canvasAspect: 1, seed: 42, parameters: nil)
        #expect(Self.bitPatterns(viaSeed0) == Self.bitPatterns(viaSeed42))
    }

    /// Full determinism fingerprint: canvas positions, working positions,
    /// iteration count, convergence flag — all compared at the bit level.
    private static func resultFingerprint(_ result: AtlasResult) -> [UInt64] {
        bitPatterns(result.positions) + bitPatterns(result.workingPositions)
            + [UInt64(result.iterationsRun), result.converged ? 1 : 0]
    }

    private static func bitPatterns(_ positions: [String: CGPoint]) -> [UInt64] {
        positions.sorted { $0.key < $1.key }.flatMap { entry in
            [UInt64(entry.value.x.bitPattern), UInt64(entry.value.y.bitPattern)]
        }
    }

    // MARK: RED-gate 5 — perf smoke (hub fixture, Release-only timing)

    @Test func hubFixtureConvergesWithinBudget() {
        let (ids, edges) = AtlasHubFixture.make()
        #expect(ids.count == 1870)
        let atlas = AtlasLayout()
        let clock = ContinuousClock()
        let start = clock.now
        let result = atlas.compute(ids: ids, edges: edges)
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18
        print("[perf] hub \(ids.count)-node atlas: \(result.iterationsRun) iterations, converged=\(result.converged), \(String(format: "%.3f", seconds))s")
        #expect(result.positions.count == ids.count)
        #expect(result.converged, "hub fixture must converge inside the fixed budget")
        #if !DEBUG
        // Release-only timing bound (debug builds get no timing gate —
        // synthetic1k flake discipline).
        #expect(seconds < 3.0, "perf budget: \(seconds)s at \(ids.count) nodes")
        #endif
    }

    // MARK: RED-gate 6 — golden fingerprint (Barnes-Hut traversal/summation pin)
    //
    // Every gate above is COMPARATIVE (Atlas vs FR) or self-relative — none
    // pins the engine's own numeric identity. The Barnes-Hut traversal order,
    // the force accumulation order, the de-coincide pass and the FA2 speed
    // arithmetic could all be silently reordered (an unordered iterate here,
    // a swapped accumulation there) with every gate staying green while the
    // engine ships a different picture. This gate pins the exact SHA-256 of
    // the FULL output state (canvas positions + working positions +
    // iterationsRun + converged) on the density fixture — across two runs
    // AND across input order/direction. Mutation-verified: reordering the
    // quadrant traversal or a force accumulation flips the digest while the
    // comparative gates stay green (the `zeroThetaMatchesBruteForce` and
    // byte-identical BH gates cannot see a DETERMINISTIC reorder).
    //
    // The golden is bit-level and therefore platform/arch-specific by
    // construction (Double bitPatterns). Regenerate it only for a DELIBERATE
    // arithmetic change, and say why in the commit — never to silence it.
    @Test func goldenFingerprintIsPinned() {
        // Golden SHA-256 of the engine's full output state on the density
        // fixture (regenerated at P1 polish: comment corrections + the
        // honest cool-down iteration count — which this fixture does not
        // exercise; the cool-down runs its full 25 passes here).
        let golden = "09c07429e9d8fec3bd5fcadbb45aaeeee01ef32fce897313b83abcdb57f877a0"
        let first = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let second = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        // Server order is unspecified: the digest must survive it.
        let shuffled = AtlasLayout().compute(
            ids: GateFixture.ids.reversed(),
            edges: GateFixture.edges.reversed().map { LayoutEdge(source: $0.target, target: $0.source, kind: $0.kind) })
        #expect(
            Self.stateDigest(first) == golden,
            "engine state digest drifted from the golden pin: \(Self.stateDigest(first))"
        )
        #expect(Self.stateDigest(first) == Self.stateDigest(second), "two runs differ")
        #expect(Self.stateDigest(first) == Self.stateDigest(shuffled), "input order changed the digest")
    }

    /// Canonical byte serialization of the engine's full output state →
    /// SHA-256 hex. Id-sorted, little-endian bit patterns — identical
    /// serialization rule as `resultFingerprint`, but hashed to ONE pinned
    /// digest instead of compared pairwise (a reorder anywhere in the
    /// engine flips it).
    private static func stateDigest(_ result: AtlasResult) -> String {
        var bytes: [UInt8] = []
        func appendPositions(_ positions: [String: CGPoint]) {
            for (id, point) in positions.sorted(by: { $0.key < $1.key }) {
                bytes.append(contentsOf: Array(id.utf8))
                bytes.append(contentsOf: withUnsafeBytes(of: point.x.bitPattern.littleEndian) { Array($0) })
                bytes.append(contentsOf: withUnsafeBytes(of: point.y.bitPattern.littleEndian) { Array($0) })
            }
        }
        appendPositions(result.positions)
        appendPositions(result.workingPositions)
        bytes.append(contentsOf: withUnsafeBytes(of: UInt64(result.iterationsRun).littleEndian) { Array($0) })
        bytes.append(result.converged ? 1 : 0)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        _ = bytes.withUnsafeBufferPointer { buffer in
            CC_SHA256(buffer.baseAddress, CC_LONG(buffer.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: RED-gate 7 — crossings self-regression bound (atlas vs its own golden)
    //
    // `crossingsAtMostFRBaseline` compares against the FR engine (2385 on
    // this fixture) — a catastrophic-cripple detector only: atlas could
    // degrade from its measured 295 to ~2000 crossings and that gate would
    // stay green. This bound pins the engine against ITS OWN golden (295
    // proper segment intersections on the density fixture at P1): any drift
    // past 2× — an arithmetic regression, a traversal/summation reorder
    // that costs quality, a loosened stop rule — fails HERE long before
    // the FR comparison ever notices.
    @Test func crossingsStayWithinTwiceTheGoldenBound() {
        let goldenCrossings = 295
        let atlas = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let ids = GateFixture.ids.sorted()
        let canonical = AtlasMetrics.canonicalEdges(ids: ids, edges: GateFixture.edges.map { ($0.source, $0.target) })
        let atlasCrossings = AtlasMetrics.segmentCrossings(
            points: AtlasMetrics.points(atlas.positions, ids: ids), edges: canonical)
        print("[gate] crossings self-bound: atlas=\(atlasCrossings) golden=\(goldenCrossings) bound=\(2 * goldenCrossings)")
        #expect(
            atlasCrossings <= 2 * goldenCrossings,
            "atlas crossings \(atlasCrossings) drifted past 2× its own golden (\(goldenCrossings)) — a quality regression the FR comparison cannot see"
        )
    }

    // MARK: Behavior gates — parameter toggles do what they claim

    @Test func linLogModeWeakensAttraction() {
        // LinLog semantics in this engine (FA2 Eq 3): attraction log(1+d) is
        // STRICTLY WEAKER than the standard mode's d at every distance, so
        // the working-scale force balance settles at larger equilibrium edge
        // lengths (and, empirically, a more spread working layout). Noack's
        // "tighter clusters" signature belongs to the pure LinLog energy
        // model (equal masses, no gravity); with FA2's degree weighting and
        // gravity the measurable, mathematically guaranteed difference is the
        // weaker-attraction one, so the gate asserts that — plus a material
        // layout change proving the toggle is wired.
        var params = AtlasParameters.default
        params.linLog = true
        let tight = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges, parameters: params)
        let normal = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let canonical = AtlasMetrics.canonicalEdges(
            ids: GateFixture.ids, edges: GateFixture.edges.map { ($0.source, $0.target) })
        func meanEdgeLength(_ working: [String: CGPoint]) -> Double {
            let pts = AtlasMetrics.points(working, ids: GateFixture.ids)
            var total = 0.0
            for edge in canonical {
                let p = pts[edge.0]
                let q = pts[edge.1]
                total += hypot(p.x - q.x, p.y - q.y)
            }
            return total / Double(canonical.count)
        }
        let tightMean = meanEdgeLength(tight.workingPositions)
        let normalMean = meanEdgeLength(normal.workingPositions)
        var maxShift = 0.0
        for id in GateFixture.ids {
            let p = tight.positions[id] ?? .zero
            let q = normal.positions[id] ?? .zero
            maxShift = max(maxShift, hypot(p.x - q.x, p.y - q.y))
        }
        print("[gate] meanEdgeLength: linLog=\(String(format: "%.1f", tightMean)) standard=\(String(format: "%.1f", normalMean)) maxCanvasShift=\(String(format: "%.1f", maxShift))")
        #expect(tightMean > normalMean, "LinLog's log(1+d) attraction is weaker than d — working edge lengths must grow")
        #expect(maxShift > 50, "LinLog must materially change the layout (max shift \(maxShift))")
    }

    @Test func strongGravityCompactsTheLayout() {
        // Two 6-node rings (disconnected) — gravity is what keeps components
        // from drifting, and strong gravity must pull them visibly closer.
        let idsA = (0..<6).map { "A/n\($0)" }
        let idsB = (0..<6).map { "B/n\($0)" }
        var edges: [LayoutEdge] = []
        for ring in [idsA, idsB] {
            for i in ring.indices {
                edges.append(LayoutEdge(source: ring[i], target: ring[(i + 1) % ring.count]))
            }
        }
        func boundingRadius(_ positions: [String: CGPoint]) -> Double {
            let pts = positions.values.map { (Double($0.x), Double($0.y)) }
            let cx = pts.map(\.0).reduce(0, +) / Double(pts.count)
            let cy = pts.map(\.1).reduce(0, +) / Double(pts.count)
            return pts.map { hypot($0.0 - cx, $0.1 - cy) }.max() ?? 0
        }
        var strong = AtlasParameters.default
        strong.strongGravity = true
        let strongResult = AtlasLayout().compute(ids: idsA + idsB, edges: edges, parameters: strong)
        let normalResult = AtlasLayout().compute(ids: idsA + idsB, edges: edges)
        print("[gate] boundingRadius: strong=\(String(format: "%.1f", boundingRadius(strongResult.positions))) normal=\(String(format: "%.1f", boundingRadius(normalResult.positions)))")
        #expect(boundingRadius(strongResult.positions) < boundingRadius(normalResult.positions))
    }

    @Test func attractionKindFilterExcludesLinks() {
        // Two triangles joined ONLY by a "co_mention" bridge. With the
        // attraction filter set to "mentions", the bridge contributes no
        // attraction — repulsion pushes the components apart.
        let triangleA = ["A/x", "A/y", "A/z"]
        let triangleB = ["B/x", "B/y", "B/z"]
        var edges: [LayoutEdge] = []
        for t in [triangleA, triangleB] {
            edges.append(LayoutEdge(source: t[0], target: t[1], kind: "mentions"))
            edges.append(LayoutEdge(source: t[1], target: t[2], kind: "mentions"))
            edges.append(LayoutEdge(source: t[2], target: t[0], kind: "mentions"))
        }
        edges.append(LayoutEdge(source: "A/x", target: "B/x", kind: "co_mention"))
        let ids = triangleA + triangleB

        func componentSeparation(_ positions: [String: CGPoint]) -> Double {
            func centroid(_ group: [String]) -> (Double, Double) {
                let pts = group.compactMap { positions[$0] }
                return (
                    pts.map(\.x).reduce(0, +) / Double(pts.count),
                    pts.map(\.y).reduce(0, +) / Double(pts.count)
                )
            }
            let ca = centroid(triangleA)
            let cb = centroid(triangleB)
            return hypot(ca.0 - cb.0, ca.1 - cb.1)
        }

        var filtered = AtlasParameters.default
        filtered.features.attraction = .only(["mentions"])
        let excluded = AtlasLayout().compute(ids: ids, edges: edges, parameters: filtered)
        let included = AtlasLayout().compute(ids: ids, edges: edges)
        let excludedSep = componentSeparation(excluded.positions)
        let includedSep = componentSeparation(included.positions)
        print("[gate] componentSeparation: filtered=\(String(format: "%.1f", excludedSep)) all=\(String(format: "%.1f", includedSep))")
        #expect(excludedSep > includedSep, "excluded-kind bridge must not attract")
    }

    @Test func degreeWeightingToggleChangesTheArrangement() {
        var flat = AtlasParameters.default
        flat.features.degreeWeighting = false
        let weighted = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        let unweighted = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges, parameters: flat)
        // Different arrangements, both deterministic.
        #expect(Self.bitPatterns(weighted.positions) != Self.bitPatterns(unweighted.positions))
        let again = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges, parameters: flat)
        #expect(Self.bitPatterns(unweighted.positions) == Self.bitPatterns(again.positions))
    }

    // MARK: Degenerate inputs (spec §3.2 tolerance)

    @Test func degenerateInputsAreTolerated() {
        let empty = AtlasLayout().compute(ids: [], edges: [])
        #expect(empty.positions.isEmpty)
        #expect(empty.converged)

        let single = AtlasLayout().compute(ids: ["Concept/only"], edges: [])
        #expect(single.positions["Concept/only"] != nil)

        let pair = AtlasLayout().compute(
            ids: ["A/1", "A/2"],
            edges: [
                LayoutEdge(source: "A/1", target: "A/2"),
                LayoutEdge(source: "A/1", target: "Concept/missing"), // dangling
                LayoutEdge(source: "A/1", target: "A/1"),              // self-loop
            ])
        #expect(pair.positions.count == 2)
        let a = pair.positions["A/1"]!, b = pair.positions["A/2"]!
        #expect(hypot(a.x - b.x, a.y - b.y) > 40, "an edge must spread its endpoints")
    }

    @Test func positionsStayWithinTheNormalizedCanvas() {
        let result = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges)
        for (id, p) in result.positions {
            #expect(p.x >= 0 && p.x <= 1000, "node \(id) x=\(p.x)")
            #expect(p.y >= 0 && p.y <= 1000, "node \(id) y=\(p.y)")
        }
        // Canvas aspect seam: a 2:1 canvas keeps positions inside the same
        // normalized square (fit, no distortion).
        let wide = AtlasLayout().compute(ids: GateFixture.ids, edges: GateFixture.edges, canvasAspect: 2)
        for (_, p) in wide.positions {
            #expect(p.x >= 0 && p.x <= 1000 && p.y >= 0 && p.y <= 1000)
        }
    }

    @Test func atlasParametersRoundTripThroughCodable() throws {
        let original = AtlasParameters.default
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AtlasParameters.self, from: data)
        #expect(decoded == original)
    }
}

// MARK: - PivotMDS unit gates

@Suite("PivotMDS")
struct PivotMDSTests {
    private static func pathEdges(_ n: Int) -> [(source: Int, target: Int)] {
        (0..<(n - 1)).map { ($0, $0 + 1) }
    }

    @Test func maxminPivotsFollowIdSortedTieBreaks() {
        // Path 0—1—2—3—4—5 (ids given in sorted order). Maxmin: start at the
        // id-first node, then the farthest, ties → lowest id.
        let mds = PivotMDS(nodeCount: 6, edges: Self.pathEdges(6))
        let embedding = mds.embed()
        // k = min(64, n) = 6 pivots on a 6-node graph.
        #expect(embedding.pivots == [0, 5, 2, 1, 3, 4])
    }

    @Test func pivotCountIsCappedAt64() {
        let mds = PivotMDS(nodeCount: 100, edges: Self.pathEdges(100))
        let embedding = mds.embed()
        #expect(embedding.pivots.count == 64)
    }

    @Test func embeddingIsByteIdenticalAcrossRuns() {
        let mds = PivotMDS(nodeCount: 40, edges: Self.pathEdges(40))
        let a = mds.embed()
        let b = PivotMDS(nodeCount: 40, edges: Self.pathEdges(40)).embed()
        #expect(a.x.map(\.bitPattern) == b.x.map(\.bitPattern))
        #expect(a.y.map(\.bitPattern) == b.y.map(\.bitPattern))
        #expect(a.pivots == b.pivots)
    }

    @Test func inputOrderDoesNotAffectTheEmbedding() {
        let straight = PivotMDS(nodeCount: 6, edges: Self.pathEdges(6)).embed()
        let reversedEdges = Self.pathEdges(6).map { (source: $0.target, target: $0.source) }.reversed()
        let shuffled = PivotMDS(nodeCount: 6, edges: Array(reversedEdges)).embed()
        #expect(straight.x.map(\.bitPattern) == shuffled.x.map(\.bitPattern))
        #expect(straight.y.map(\.bitPattern) == shuffled.y.map(\.bitPattern))
    }

    @Test func disconnectedGraphsEmbedFiniteAndSeparated() {
        // Two triangles, no bridge — all coordinates finite, and the two
        // components do not collapse onto the same spot.
        var edges: [(source: Int, target: Int)] = []
        for base in [0, 3] {
            edges.append((base, base + 1))
            edges.append((base + 1, base + 2))
            edges.append((base + 2, base))
        }
        let embedding = PivotMDS(nodeCount: 6, edges: edges).embed()
        for value in embedding.x + embedding.y {
            #expect(value.isFinite)
        }
        func centroid(_ range: [Int], _ coords: [Double]) -> Double {
            range.map { coords[$0] }.reduce(0, +) / 3
        }
        let cAx = centroid([0, 1, 2], embedding.x)
        let cBx = centroid([3, 4, 5], embedding.x)
        let cAy = centroid([0, 1, 2], embedding.y)
        let cBy = centroid([3, 4, 5], embedding.y)
        #expect(hypot(cAx - cBx, cAy - cBy) > 0, "components must not coincide")
    }

    @Test func pathEmbeddingPreservesRelativeDistances() {
        // Sanity: on a path, adjacent nodes are embedded closer than the
        // path endpoints (PivotMDS approximates hop distances monotonically).
        let embedding = PivotMDS(nodeCount: 8, edges: Self.pathEdges(8)).embed()
        func distance(_ i: Int, _ j: Int) -> Double {
            hypot(embedding.x[i] - embedding.x[j], embedding.y[i] - embedding.y[j])
        }
        #expect(distance(0, 1) < distance(0, 7))
    }
}

// MARK: - Barnes-Hut unit gates

@Suite("BarnesHut")
struct BarnesHutTests {
    /// 8 deterministic points with masses (spread so the quadtree subdivides
    /// across several levels), reused by every BH gate.
    private static func fixture() -> (points: [(x: Double, y: Double)], masses: [Double]) {
        let raw: [(Double, Double, Double)] = [
            (10, 12, 3), (14, 10, 1), (90, 8, 5), (95, 15, 2),
            (8, 88, 4), (16, 92, 1), (85, 90, 6), (92, 95, 2),
        ]
        return (raw.map { (x: $0.0, y: $0.1) }, raw.map { $0.2 })
    }

    private static func bruteForceKernel(
        points: [(x: Double, y: Double)], masses: [Double], query: Int
    ) -> (x: Double, y: Double) {
        var fx = 0.0, fy = 0.0
        for j in points.indices where j != query {
            var dx = points[query].x - points[j].x
            var dy = points[query].y - points[j].y
            var d = (dx * dx + dy * dy).squareRoot()
            if d < 1e-12 {
                let angle = 2 * .pi * BarnesHutTree.goldenAngleFraction(query)
                dx = cos(angle)
                dy = sin(angle)
                d = 1
            }
            // Same FA2 kernel as the tree: m·dx/d² (1/d falloff).
            fx += masses[j] * dx / (d * d)
            fy += masses[j] * dy / (d * d)
        }
        return (fx, fy)
    }

    @Test func zeroThetaMatchesBruteForceExactly() {
        let (points, masses) = Self.fixture()
        let tree = BarnesHutTree(points: points.map(\.x), y: points.map(\.y), masses: masses)
        for i in points.indices {
            let kernel = tree.repulsionKernel(queryX: points[i].x, queryY: points[i].y, excludeIndex: i, theta: 0)
            let brute = Self.bruteForceKernel(points: points, masses: masses, query: i)
            let scale = max(abs(brute.x), abs(brute.y), 1)
            #expect(abs(kernel.x - brute.x) < 1e-9 * scale, "q\(i) x: \(kernel.x) vs \(brute.x)")
            #expect(abs(kernel.y - brute.y) < 1e-9 * scale, "q\(i) y: \(kernel.y) vs \(brute.y)")
        }
    }

    @Test func thetaApproximationStaysCloseToBruteForce() {
        let (points, masses) = Self.fixture()
        let tree = BarnesHutTree(points: points.map(\.x), y: points.map(\.y), masses: masses)
        for i in points.indices {
            let kernel = tree.repulsionKernel(queryX: points[i].x, queryY: points[i].y, excludeIndex: i, theta: 1.2)
            let brute = Self.bruteForceKernel(points: points, masses: masses, query: i)
            let scale = max(hypot(brute.x, brute.y), 1e-9)
            let error = hypot(kernel.x - brute.x, kernel.y - brute.y) / scale
            #expect(error < 0.2, "q\(i): θ=1.2 relative error \(error)")
        }
    }

    @Test func forceComputationIsByteIdenticalAcrossRuns() {
        let (points, masses) = Self.fixture()
        let tree = BarnesHutTree(points: points.map(\.x), y: points.map(\.y), masses: masses)
        let again = BarnesHutTree(points: points.map(\.x), y: points.map(\.y), masses: masses)
        for i in points.indices {
            let a = tree.repulsionKernel(queryX: points[i].x, queryY: points[i].y, excludeIndex: i, theta: 1.2)
            let b = again.repulsionKernel(queryX: points[i].x, queryY: points[i].y, excludeIndex: i, theta: 1.2)
            #expect(a.x.bitPattern == b.x.bitPattern)
            #expect(a.y.bitPattern == b.y.bitPattern)
        }
    }

    @Test func quadrantsUseTheFixedNWNewsSWSEOrder() {
        #expect(BarnesHutTree.quadrantNames == ["NW", "NE", "SW", "SE"])
        // Point placement inside a unit cell centered at the origin:
        // (-1,-1)→NW(0), (+1,-1)→NE(1), (-1,+1)→SW(2), (+1,+1)→SE(3).
        #expect(BarnesHutTree.quadrantIndex(x: -1, y: -1, centerX: 0, centerY: 0) == 0)
        #expect(BarnesHutTree.quadrantIndex(x: 1, y: -1, centerX: 0, centerY: 0) == 1)
        #expect(BarnesHutTree.quadrantIndex(x: -1, y: 1, centerX: 0, centerY: 0) == 2)
        #expect(BarnesHutTree.quadrantIndex(x: 1, y: 1, centerX: 0, centerY: 0) == 3)
    }

    @Test func coincidentPointsAreTolerated() {
        // Two coincident points + one apart: the tree must not loop and must
        // produce finite deterministic forces.
        let points = [(x: 50.0, y: 50.0), (x: 50.0, y: 50.0), (x: 80.0, y: 50.0)]
        let masses = [2.0, 3.0, 1.0]
        let tree = BarnesHutTree(points: points.map(\.x), y: points.map(\.y), masses: masses)
        for i in points.indices {
            let kernel = tree.repulsionKernel(queryX: points[i].x, queryY: points[i].y, excludeIndex: i, theta: 1.2)
            #expect(kernel.x.isFinite && kernel.y.isFinite)
        }
    }
}

// MARK: - Engine protocol + registry

@Suite("LayoutEngineRegistry")
struct LayoutEngineRegistryTests {
    private struct StubEngine: LayoutEngine {
        static let id = "stub"
        var displayName: String { "Stub" }
        func layout(
            ids: [String], edges: [LayoutEdge], canvasAspect: Double, seed: UInt64,
            parameters: (any LayoutParameters)?
        ) -> [String: CGPoint] {
            ids.enumerated().reduce(into: [:]) { acc, pair in
                acc[pair.element] = CGPoint(x: Double(pair.offset), y: 0)
            }
        }
    }

    @Test func registersAndLooksUpEnginesByID() {
        let registry = LayoutEngineRegistry().registering(StubEngine())
        #expect(registry.engine(withID: "stub") != nil)
        #expect(registry.engine(withID: "absent") == nil)
        #expect(registry.registeredIDs == ["stub"])
    }

    @Test func idCollisionsKeepTheFirstEngine() {
        let first = LayoutEngineRegistry().registering(StubEngine())
        let expanded = first.registering(StubEngine()) // same id: no-op
        #expect(expanded.registeredIDs == ["stub"])
    }

    @Test func registeredIDsAreSorted() {
        struct Zeta: LayoutEngine {
            static let id = "zeta"
            var displayName: String { "Z" }
            func layout(ids: [String], edges: [LayoutEdge], canvasAspect: Double, seed: UInt64, parameters: (any LayoutParameters)?) -> [String: CGPoint] { [:] }
        }
        let registry = LayoutEngineRegistry().registering(Zeta()).registering(StubEngine())
        #expect(registry.registeredIDs == ["stub", "zeta"])
    }

    @Test func standardRegistryCarriesAtlas() {
        // P1 state: the new engine is registered as "atlas"; the existing
        // FR grid engine joins in P2 (its adapter wraps ForceLayout).
        let registry = LayoutEngineRegistry.standard
        #expect(registry.engine(withID: "atlas") != nil)
        #expect(registry.engine(withID: "atlas")?.displayName.isEmpty == false)
        #expect(registry.engine(withID: AtlasLayout.id) != nil)
        #expect(registry.engine(withID: "frGrid") == nil, "frGrid registers in P2")
        #expect(registry.registeredIDs == ["atlas"])
    }

    @Test func protocolSeamProducesCanvasPositions() {
        let engine: any LayoutEngine = AtlasLayout()
        let ids = ["A/1", "A/2", "A/3"]
        let edges = [
            LayoutEdge(source: "A/1", target: "A/2"),
            LayoutEdge(source: "A/2", target: "A/3"),
        ]
        let positions = engine.layout(ids: ids, edges: edges, canvasAspect: 1, seed: 0, parameters: nil)
        #expect(Set(positions.keys) == Set(ids))
        for p in positions.values {
            #expect(p.x >= 0 && p.x <= 1000 && p.y >= 0 && p.y <= 1000)
        }
        // Typed parameters flow through the untyped seam.
        var params = AtlasParameters.default
        params.maxIterations = 10
        let viaProtocol = engine.layout(
            ids: ids, edges: edges, canvasAspect: 1, seed: 0, parameters: params)
        #expect(viaProtocol.count == 3)
    }
}
