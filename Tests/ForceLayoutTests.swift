import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// Unit tests for the pure force-directed layout value type (spec §6.5:
/// "ForceLayout is a pure value type with unit tests before GraphView exists").
///
/// Covers: determinism, id-ordering stability, disconnected components, dangling
/// links, output normalization, and the NFR-1 stabilization bound on a SYNTHETIC
/// 1k-node graph (the vendored fixtures are small, so the synthetic graph is
/// generated here — this is the perf smoke for NFR-1).
@Suite("ForceLayout")
struct ForceLayoutTests {
    // MARK: - Determinism

    @Test func sameInputProducesIdenticalOutput() {
        let layout = Self.smallConnectedLayout()
        let first = layout.compute()
        let second = layout.compute()
        #expect(first == second)
        #expect(first.positions == second.positions)
        #expect(first.iterationsRun == second.iterationsRun)
    }

    @Test func differentSeedsProduceDifferentArrangements() {
        let nodes = (0..<6).map { ForceLayout.LayoutNode(id: "N/\($0)") }
        let links = (0..<5).map { ForceLayout.LayoutLink(source: "N/\($0)", target: "N/\($0 + 1)") }
        let a = ForceLayout(nodes: nodes, links: links, seed: 1).compute()
        let b = ForceLayout(nodes: nodes, links: links, seed: 2).compute()
        #expect(a.positions != b.positions)
    }

    // MARK: - Id-ordering stability (server order is unspecified, spec §3.2)

    @Test func inputOrderDoesNotAffectPositionsPerID() {
        let ids = (0..<12).map { "N/\(String(format: "%02d", $0))" }
        let nodes = ids.map(ForceLayout.LayoutNode.init(id:))
        let links = (0..<11).map { ForceLayout.LayoutLink(source: ids[$0], target: ids[$0 + 1]) }

        let straight = ForceLayout(nodes: nodes, links: links, seed: 7).compute()
        let shuffled = ForceLayout(
            nodes: nodes.reversed(),
            links: links.reversed().map { ForceLayout.LayoutLink(source: $0.target, target: $0.source) },
            seed: 7
        ).compute()

        #expect(straight.positions == shuffled.positions)
        #expect(straight.iterationsRun == shuffled.iterationsRun)
        #expect(straight.converged == shuffled.converged)
    }

    // MARK: - Degenerate inputs

    @Test func emptyGraphYieldsEmptyPositions() {
        let result = ForceLayout(nodes: [], links: []).compute()
        #expect(result.positions.isEmpty)
        #expect(result.converged)
    }

    @Test func singleNodeLandsCentered() {
        let result = ForceLayout(nodes: [ForceLayout.LayoutNode(id: "Concept/only")], links: []).compute()
        #expect(result.positions["Concept/only"] == CGPoint(x: 500, y: 500))
    }

    @Test func danglingLinksAreSkippedWithoutError() {
        // Spec §3.2: links may reference endpoints outside the node set — tolerated.
        let nodes = [ForceLayout.LayoutNode(id: "A/1"), ForceLayout.LayoutNode(id: "A/2")]
        let links = [
            ForceLayout.LayoutLink(source: "A/1", target: "A/2"),
            ForceLayout.LayoutLink(source: "A/1", target: "Concept/missing"),
            ForceLayout.LayoutLink(source: "Session/absent", target: "A/2"),
            ForceLayout.LayoutLink(source: "A/1", target: "A/1"), // self-loop
        ]
        let layout = ForceLayout(nodes: nodes, links: links)
        #expect(layout.edgeCount == 1)
        let result = layout.compute()
        #expect(result.positions.count == 2)
    }

    // MARK: - Output space

    @Test func positionsAreWithinTheNormalizedCanvas() {
        let result = Self.smallConnectedLayout().compute()
        #expect(result.positions.count == 9)
        for (id, position) in result.positions {
            #expect(position.x >= 0 && position.x <= 1000, "node \(id) x=\(position.x)")
            #expect(position.y >= 0 && position.y <= 1000, "node \(id) y=\(position.y)")
        }
        // Distinct, finite positions (no two nodes collapsed onto each other).
        let points = Set(result.positions.values.map { "\(Int($0.x)),\(Int($0.y))" })
        #expect(points.count == result.positions.count)
    }

    @Test func connectedPairEndsUpSpreadButOnCanvas() throws {
        let result = ForceLayout(
            nodes: [ForceLayout.LayoutNode(id: "A/x"), ForceLayout.LayoutNode(id: "A/y")],
            links: [ForceLayout.LayoutLink(source: "A/x", target: "A/y")]
        ).compute()
        let x = try #require(result.positions["A/x"])
        let y = try #require(result.positions["A/y"])
        let distance = hypot(x.x - y.x, x.y - y.y)
        #expect(distance > 40, "pair distance \(distance) — should spread")
        #expect(distance <= 1300, "pair distance \(distance) — beyond the normalized canvas diagonal")
    }

    // MARK: - Disconnected components

    @Test func disconnectedComponentsSettleIntoSeparatedClusters() throws {
        // Two 6-node rings with no cross links.
        let componentA = (0..<6).map { "A/n\($0)" }
        let componentB = (0..<6).map { "B/n\($0)" }
        let nodes = (componentA + componentB).map(ForceLayout.LayoutNode.init(id:))
        var links: [ForceLayout.LayoutLink] = []
        for ring in [componentA, componentB] {
            for index in ring.indices {
                links.append(ForceLayout.LayoutLink(
                    source: ring[index], target: ring[(index + 1) % ring.count]
                ))
            }
        }
        let result = ForceLayout(nodes: nodes, links: links, seed: 3).compute()
        #expect(result.positions.count == 12)

        func bounds(_ ids: [String]) throws -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
            var minX = Double.greatestFiniteMagnitude, maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude, maxY = -Double.greatestFiniteMagnitude
            for id in ids {
                let p = try #require(result.positions[id])
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return (minX, maxX, minY, maxY)
        }

        let a = try bounds(componentA)
        let b = try bounds(componentB)
        // Repulsion pushes components apart: their bounding boxes must not overlap
        // (components drift until beyond the repulsion cutoff).
        let separatedHorizontally = a.maxX < b.minX || b.maxX < a.minX
        let separatedVertically = a.maxY < b.minY || b.maxY < a.minY
        #expect(separatedHorizontally || separatedVertically)
    }

    // MARK: - NFR-1 perf smoke: synthetic 1k-node stabilization bound

    /// Deterministic synthetic workload shaped like a real activity graph:
    /// 50 sessions × 18 activities (star around the session) + 50 concepts
    /// mentioned across sessions — 1000 nodes, ~1150 links.
    static func syntheticGraph(nodeCount: Int = 1000) -> (nodes: [ForceLayout.LayoutNode], links: [ForceLayout.LayoutLink]) {
        let sessionCount = nodeCount / 20
        let activitiesPerSession = 18
        let conceptCount = nodeCount - sessionCount - sessionCount * activitiesPerSession

        var nodes: [ForceLayout.LayoutNode] = []
        var links: [ForceLayout.LayoutLink] = []
        for session in 0..<sessionCount {
            let sessionID = "Session/s\(session)"
            nodes.append(ForceLayout.LayoutNode(id: sessionID))
            for activity in 0..<activitiesPerSession {
                let activityID = "Activity/a\(session)-\(activity)"
                nodes.append(ForceLayout.LayoutNode(id: activityID))
                links.append(ForceLayout.LayoutLink(source: activityID, target: sessionID))
                // Mention a couple of shared concepts (cross-session coupling).
                let concept = (session * activitiesPerSession + activity) % conceptCount
                links.append(ForceLayout.LayoutLink(
                    source: activityID, target: "Concept/c\(concept)"
                ))
            }
        }
        for concept in 0..<conceptCount {
            nodes.append(ForceLayout.LayoutNode(id: "Concept/c\(concept)"))
        }
        return (nodes, links)
    }

    // P2 RE-PIN (default-engine switch): this NFR-1 smoke's subject is the
    // app's DEFAULT layout engine — atlas since P2 (frGrid remains
    // selectable; the FR engine's own unit/determinism gates above and the
    // FR-baseline comparisons in ReadabilityGateTests/AtlasLayoutTests
    // still cover it). Same synthetic workload, new expectations: the
    // DEFAULT engine must CONVERGENCE-stop (the FR engine never
    // converged — its picture was a function of the iteration budget, the
    // P1 review's design smell) and stabilize inside the same 3s budget
    // (atlas measures well under it; the documented synthetic1k timing
    // flake discipline stays).
    @Test func synthetic1kNodeGraphStabilizesWithinThreeSeconds() throws {
        let (nodes, links) = Self.syntheticGraph()
        #expect(nodes.count == 1000)
        #expect(links.count > 1000)
        let ids = nodes.map(\.id)
        let edges = links.map { LayoutEdge(source: $0.source, target: $0.target) }

        let clock = ContinuousClock()
        let start = clock.now
        let result = AtlasLayout().compute(ids: ids, edges: edges)
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18

        print("[perf] 1k-node default engine (atlas): \(result.iterationsRun) iterations, converged=\(result.converged), \(String(format: "%.3f", seconds))s")
        #expect(result.positions.count == 1000)
        #expect(
            result.converged,
            "the default engine must report convergence — the anchored-increment contract depends on a stable plateau"
        )
        #expect(seconds < 3.0, "NFR-1: stabilization must be ≤ 3s, measured \(seconds)s")
    }
}

// MARK: - Helpers

private extension ForceLayoutTests {
    /// Small connected 9-node graph (a session star plus a concept chain).
    static func smallConnectedLayout() -> ForceLayout {
        ForceLayout(nodes: Self.smallNodes, links: Self.smallLinks, seed: 0)
    }

    static let smallNodes: [ForceLayout.LayoutNode] = [
        .init(id: "Session/s1"),
        .init(id: "Activity/a1"),
        .init(id: "Activity/a2"),
        .init(id: "Activity/a3"),
        .init(id: "Activity/a4"),
        .init(id: "Concept/sacct"),
        .init(id: "Concept/slurm"),
        .init(id: "Knowledge/k1"),
        .init(id: "Project/xdmod"),
    ]

    static let smallLinks: [ForceLayout.LayoutLink] = [
        .init(source: "Activity/a1", target: "Session/s1"),
        .init(source: "Activity/a2", target: "Session/s1"),
        .init(source: "Activity/a3", target: "Session/s1"),
        .init(source: "Activity/a4", target: "Session/s1"),
        .init(source: "Activity/a1", target: "Concept/sacct"),
        .init(source: "Activity/a2", target: "Concept/sacct"),
        .init(source: "Activity/a3", target: "Concept/slurm"),
        .init(source: "Knowledge/k1", target: "Activity/a1"),
        .init(source: "Knowledge/k1", target: "Concept/sacct"),
        .init(source: "Session/s1", target: "Project/xdmod"),
    ]
}
