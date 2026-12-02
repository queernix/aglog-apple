import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// FR-4 label decluttering — view-model-level tests of `LabelPolicy` against
/// the density-matched fixture (the 253-node real-graph profile) and the tuned
/// layout's actual output. The policy is the whole label decision; `GraphView`
/// only wires selection/hover/search/landmarks into it.
@Suite("Label policy")
struct LabelPolicyTests {
    // MARK: - Fixtures

    /// The tuned layout of the density-matched graph, as a policy request.
    private func densityRequest(
        scale: CGFloat,
        priorityIDs: Set<String> = [],
        landmarkIDs: Set<String> = []
    ) throws -> LabelPolicy.Request {
        let (nodes, links) = DensityMatchedGraph.make()
        let result = ForceLayout(nodes: nodes, links: links, seed: 0).compute()
        let graphNodes = try DensityMatchedGraph.graphNodes()
        return LabelPolicy.Request(
            scale: scale,
            nodeIDs: graphNodes.map(\.id),
            labels: Dictionary(uniqueKeysWithValues: graphNodes.map { ($0.id, $0.label) }),
            positions: result.positions,
            priorityIDs: priorityIDs,
            landmarkIDs: landmarkIDs
        )
    }

    // MARK: - The reported jumble, quantified: default zoom on the 250-node graph

    @Test func atDefaultZoomMostLabelsAreHidden() throws {
        // Default zoom = the auto-fit scale on a ~900pt pane (layout canvas is
        // 920pt of content in a 1000pt square) ≈ 0.8 — below the reveal zoom.
        let request = try densityRequest(scale: 0.8, landmarkIDs: DensityMatchedGraph.megaHubIDs)
        let visible = LabelPolicy.visibleIDs(request)

        // Everything shown at default zoom is a landmark or priority node;
        // "most" means all but a small minority — here: none of the other 246.
        #expect(visible.isSubset(of: request.landmarkIDs.union(request.priorityIDs)))
        #expect(visible.count <= 25, "at default zoom, labels must be the exception, not the rule")
        print("[labels] default zoom: \(visible.count) of \(request.nodeIDs.count) labels shown")
    }

    @Test func selectedHoveredAndMatchedNodesAreAlwaysLabeled() throws {
        // Zoomed far out (0.2×) — priority labels still render.
        let priority: Set<String> = [
            "Concept/go",            // selected
            "Session/mega-2",         // hovered
            "Activity/a0", "Knowledge/k29", // search-matched
        ]
        let request = try densityRequest(scale: 0.2, priorityIDs: priority)
        let visible = LabelPolicy.visibleIDs(request)
        #expect(visible.isSuperset(of: priority))
    }

    // MARK: - Progressive reveal

    @Test func labelsAppearAsTheUserZooms() throws {
        let request = try densityRequest(scale: 1.2) // past reveal, below full
        let revealed = LabelPolicy.visibleIDs(request)

        let full = try densityRequest(scale: 2.0)
        let all = LabelPolicy.visibleIDs(full)

        print("[labels] zoom 1.2×: \(revealed.count) labels; zoom 2×: \(all.count) labels")
        #expect(all.count == 253, "at full zoom every node is labeled")
        #expect(revealed.count > 0, "some labels appear past the reveal zoom")
        #expect(revealed.count < all.count, "collision hiding still applies below full zoom")
    }

    @Test func collisionAwareLabelsDoNotOverlap() throws {
        // A synthetic tight cluster: 40 nodes within a 60pt region — at 1.2×
        // zoom their labels cannot all fit; whatever the policy reveals must be
        // pairwise non-overlapping.
        var positions: [String: CGPoint] = [:]
        var labels: [String: String] = [:]
        var nodeIDs: [String] = []
        for i in 0..<40 {
            let id = "Activity/a\(i)"
            nodeIDs.append(id)
            labels[id] = "activity \(i)"
            positions[id] = CGPoint(x: 100 + Double((i * 17) % 60), y: 100 + Double((i * 31) % 60))
        }
        let request = LabelPolicy.Request(
            scale: 1.2,
            nodeIDs: nodeIDs,
            labels: labels,
            positions: positions,
            priorityIDs: [],
            landmarkIDs: []
        )
        let visible = LabelPolicy.visibleIDs(request)
        #expect(visible.count < 40, "40 stacked labels cannot all be readable")

        var boxes: [CGRect] = []
        for id in nodeIDs where visible.contains(id) {
            let box = LabelPolicy.labelBox(id: id, in: request)
            #expect(!boxes.contains(where: { box.intersects($0) }), "revealed labels must not overlap")
            boxes.append(box)
        }
        print("[labels] tight cluster at 1.2×: \(visible.count) of 40 labels survive collision hiding")
    }

    // MARK: - Determinism

    @Test func sameRequestYieldsSameLabels() throws {
        let request = try densityRequest(scale: 1.4, priorityIDs: ["Concept/go"])
        #expect(LabelPolicy.visibleIDs(request) == LabelPolicy.visibleIDs(request))
    }
}
