import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// FR-4 readability gates — QUANTIFIED arrangement quality on the
/// density-matched fixture (the measured profile of the real 253/526 graph the
/// first user called "very jumbled").
///
/// The thresholds are the test design: each is calibrated so the PRE-tuning
/// layout (plain FR, constant k) FAILS it and the hub-aware layout passes with
/// margin. See the README/report for the measured RED → GREEN deltas.
///
/// Gate (a) minimum node separation at rest: no two node centers closer than
/// `Self.minimumSeparationGate` output-canvas points. Calibrated from the node
/// radius the view draws (`GraphView.baseNodeRadius` = 8pt at scale 1): 24pt
/// center distance keeps two 8pt-radius circles (16pt combined) 8pt apart — at
/// the auto-fit zoom (~0.7) still non-overlapping — while the pre-tuning layout
/// packs hub neighbors ~5-10pt apart.
///
/// Gate (b) hub-neighborhood spread: each mega-hub's direct neighbors must
/// cover at least `Self.hubSpreadGateDegrees` of arc around the hub (measured
/// as 360° minus the largest empty angular sector between consecutive
/// neighbors) — i.e. they fan around the hub instead of stacking in one
/// direction.
///
/// Gate (c) disconnected components stay separated (the existing
/// ForceLayoutTests case — kept there, still green).
@Suite("Readability gates")
struct ReadabilityGateTests {
    /// Minimum center-to-center node separation at rest (output-canvas points).
    static let minimumSeparationGate: Double = 24
    /// Minimum fan of each mega-hub's neighbors (degrees of covered arc).
    /// 300° ⇒ no empty sector wider than 60° between consecutive neighbors —
    /// the RED measurement had Concept/go at 280° and Actor/hermes at 299°.
    static let hubSpreadGateDegrees: Double = 300

    // MARK: - Fixture conformance (the generator IS the real-graph profile)

    @Test func fixtureMatchesTheRealGraphProfile() throws {
        let (nodes, links) = DensityMatchedGraph.make()
        let layout = ForceLayout(nodes: nodes, links: links, seed: 0)

        #expect(layout.nodeCount == 253, "real graph: 253 nodes")
        #expect(layout.edgeCount == DensityMatchedGraph.expectedLinkCount, "real graph: 526 unique links")

        // Exact kind mix (kinds ride the id prefix: "Concept/…", "Artifact/…", …).
        var kindCounts: [String: Int] = [:]
        for node in nodes { kindCounts[String(node.id.prefix(while: { $0 != "/" })), default: 0] += 1 }
        #expect(kindCounts["Concept"] == 78)
        #expect(kindCounts["Artifact"] == 48)
        #expect(kindCounts["Activity"] == 69)
        #expect(kindCounts["Knowledge"] == 30)
        #expect(kindCounts["Session"] == 22)
        #expect(kindCounts["Project"] == 3)
        #expect(kindCounts["Repository"] == 2)
        #expect(kindCounts["Actor"] == 1)

        // The seven mega-hubs at their exact measured degrees…
        let degrees = DensityMatchedGraph.degrees(links: links)
        for (id, degree) in DensityMatchedGraph.megaHubs {
            #expect(degrees[id] == degree, "\(id) must have degree \(degree), got \(degrees[id] ?? 0)")
        }
        // …and the long low-degree tail: every non-hub node below degree 10.
        let hubs = DensityMatchedGraph.megaHubIDs
        let tailAbove10 = degrees.filter { !hubs.contains($0.key) && $0.value >= 10 }
        #expect(tailAbove10.isEmpty, "non-hub nodes must stay low-degree: \(tailAbove10)")

        // Deterministic generator: byte-identical on every run.
        let again = DensityMatchedGraph.make()
        #expect(again.nodes == nodes)
        #expect(again.links == links)
    }

    // MARK: - Gate (a): minimum node separation at rest

    @Test func minimumNodeSeparationAtRestExceedsGate() throws {
        let (nodes, links) = DensityMatchedGraph.make()
        let result = ForceLayout(nodes: nodes, links: links, seed: 0).compute()
        let separation = ReadabilityMetrics.minimumSeparation(positions: result.positions)
        print("[readability] min separation = \(String(format: "%.1f", separation))pt (gate \(Self.minimumSeparationGate)pt)")
        #expect(
            separation >= Self.minimumSeparationGate,
            "min node separation \(String(format: "%.1f", separation))pt < gate \(Self.minimumSeparationGate)pt — the graph is jumbled"
        )
    }

    // MARK: - Gate (b): mega-hub neighborhoods fan around their hub

    @Test func megaHubNeighborsSpreadAroundTheHub() throws {
        let (nodes, links) = DensityMatchedGraph.make()
        let result = ForceLayout(nodes: nodes, links: links, seed: 0).compute()

        var spreads: [String: Double] = [:]
        var mean = 0.0
        for (id, _) in DensityMatchedGraph.megaHubs {
            let neighbors = DensityMatchedGraph.neighbors(of: id, links: links)
            let spread = try #require(
                ReadabilityMetrics.hubSpreadDegrees(hubID: id, neighborIDs: neighbors, positions: result.positions)
            )
            spreads[id] = spread
            mean += spread / Double(DensityMatchedGraph.megaHubs.count)
        }
        for (id, spread) in spreads {
            print("[readability] hub spread \(id) = \(String(format: "%.0f", spread))° (gate \(Int(Self.hubSpreadGateDegrees))°)")
        }
        print("[readability] mean hub spread = \(String(format: "%.0f", mean))°")

        for (id, spread) in spreads {
            #expect(
                spread >= Self.hubSpreadGateDegrees,
                "\(id) neighbors stack in one direction: spread \(String(format: "%.0f", spread))° < gate \(Int(Self.hubSpreadGateDegrees))°"
            )
        }
        #expect(mean >= Self.hubSpreadGateDegrees)
    }

    // MARK: - Layout stays deterministic on the density-matched graph

    @Test func densityMatchedLayoutIsDeterministic() {
        let (nodes, links) = DensityMatchedGraph.make()
        let a = ForceLayout(nodes: nodes, links: links, seed: 0).compute()
        let b = ForceLayout(nodes: nodes, links: links, seed: 0).compute()
        #expect(a == b)
        #expect(a.positions == b.positions)
    }

    // MARK: - NFR-1 perf on the density-matched fixture

    @Test func densityMatchedGraphStabilizesQuickly() throws {
        let (nodes, links) = DensityMatchedGraph.make()
        let layout = ForceLayout(nodes: nodes, links: links, seed: 0)

        let clock = ContinuousClock()
        let start = clock.now
        let result = layout.compute()
        let elapsed = clock.now - start
        let seconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18

        print("[perf] density-matched 253-node layout: \(result.iterationsRun) iterations, converged=\(result.converged), \(String(format: "%.3f", seconds))s")
        #expect(seconds < 3.0, "NFR-1: stabilization must be ≤ 3s, measured \(seconds)s")
    }
}
