import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.5a model-level tests: group-by aggregation through the view model
/// (relayout on grouping, explode/collapse positions, grouping under type
/// filters and search dimming, selection of groups), the Select All /
/// Deselect All type-filter affordances (live-user addition), and the
/// designed all-filtered-out state.
@MainActor
@Suite("Graph model M2.5a (grouping, filter sets, recenter)")
struct GraphModelM25aTests {
    @MainActor
    final class StubGraphService: AglogServicing {
        var graphResult: Result<GraphPayload, Error>
        /// M2.6: the cluster endpoint's configurable result (the vendored
        /// fixture assignments by default — they pin the graph.json corpus).
        var clusterResult: Result<ClusterResponse, Error>

        init(
            graphResult: Result<GraphPayload, Error> = .success(try! Fixtures.decode(
                GraphPayload.self, from: "graph.json"
            )),
            clusterResult: Result<ClusterResponse, Error> = .success(try! Fixtures.decode(
                ClusterResponse.self, from: "cluster.json"
            ))
        ) {
            self.graphResult = graphResult
            self.clusterResult = clusterResult
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            try graphResult.get()
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
        }

        func projects(ref: String?) async throws -> [ProjectSummary] { [] }

        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            try Fixtures.decode(Timeline.self, from: "timeline.json")
        }

        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }

        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }

        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            try clusterResult.get()
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    private func makeModel(service: StubGraphService = StubGraphService()) -> GraphModel {
        GraphModel(service: { service })
    }

    // MARK: - Grouping through the model

    @Test func groupingBySessionAggregatesTheFixture() async throws {
        let model = makeModel()
        await model.load()
        #expect(model.displayNodes.count == 33, "no grouping: every wire node renders")

        await model.setGrouping(.session)
        // 27 individuals (the 008 corpus's Provider/Model/ModelUsage/
        // AgentHarness nodes never group by session) + 2 session super-nodes.
        #expect(model.displayNodes.count == 29)
        let group = try #require(model.displayNodes.first { $0.isSuper })
        #expect(group.label == "session 2026-11-29 — 3 activities · 2 knowledge")
        #expect(group.memberCount == 5)
        // The aggregated super-nodes feed the SAME ForceLayout: every rendered
        // item has a laid-out position.
        for node in model.displayNodes {
            #expect(model.position(of: node.id) != nil, "no laid-out position for \(node.id)")
        }
        // Edges rewire to super-nodes (see GraphAggregationTests for counts).
        #expect(model.displayLinks.count == 42)

        // Back to None restores the raw graph.
        await model.setGrouping(.none)
        #expect(model.displayNodes.count == 33)
        #expect(model.displayLinks.count == 50)
    }

    // M2.6: the semantic-mode tests moved to GraphModelM26Tests — the mode
    // is ENABLED now (server /cluster is live, spec §3.2); the old
    // "semantic is refused" pin described the M2.5a reservation contract.

    @Test func explodingAGroupRevealsMembersAroundIt() async throws {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.session)
        let groupID = "group:session:Session/s1"
        let superPosition = try #require(model.position(of: groupID))

        model.toggleGroup(groupID)
        #expect(model.aggregation.isExploded(groupID))
        // Members render individually now (27 individuals + 5 members + 2 groups).
        #expect(model.displayNodes.count == 34)
        #expect(model.displayLinks.contains { $0.source == "Activity/a1" && $0.target == "Concept/sacct" })
        // And they are laid out locally around the super-node position.
        for member in ["Activity/a1", "Activity/a2", "Activity/a4", "Knowledge/k1", "Knowledge/k2"] {
            let position = model.position(of: member)
            #expect(position != nil, "member \(member) has no position")
            #expect(hypot(position!.x - superPosition.x, position!.y - superPosition.y) >= 32, "member \(member) not on a local ring")
        }

        // Collapse removes the members again.
        model.toggleGroup(groupID)
        #expect(!model.aggregation.isExploded(groupID))
        #expect(model.displayNodes.count == 29)
        #expect(model.position(of: "Activity/a1") == nil, "collapsed members have no position")
    }

    @Test func groupingSurvivesTypeFilters() async throws {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.session)

        // Hide activities: session s2 loses its only member and disappears;
        // s1 keeps its two knowledge items.
        model.setTypeVisible(.activity, false)
        await model.refreshGroupedLayout()
        let groups = model.displayNodes.filter(\.isSuper)
        #expect(groups.count == 1, "the empty s2 group is gone: \(groups)")
        let s1 = try #require(groups.first)
        #expect(s1.memberCount == 2)
        #expect(s1.label == "session 2026-11-29 — 2 knowledge")

        // Show them again: both groups return.
        model.setTypeVisible(.activity, true)
        await model.refreshGroupedLayout()
        #expect(model.displayNodes.filter(\.isSuper).count == 2)
    }

    // MARK: - Grouping × search (FR-7 dimming over super-nodes)

    @Test func searchLightsTheGroupHoldingAMatchedMember() async {
        let model = makeModel()
        await model.load()
        model.searchText = "SACCT"
        // Ungrouped: the Concept and the Knowledge node match (12 dim).
        #expect(model.matchedDisplayIDs == ["Concept/sacct", "Knowledge/k2"])

        await model.setGrouping(.session)
        // Grouped by session: k2 folds into s1's super-node, so the GROUP
        // lights up (a3's label contains no "sacct" — s2 stays dimmed).
        #expect(model.matchedDisplayIDs == ["Concept/sacct", "group:session:Session/s1"])
    }

    // MARK: - Selection with groups

    @Test func selectionOfAGroupResolvesToItsRepresentativeMember() async {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.session)
        #expect(model.isGroupNode("group:session:Session/s1"))
        #expect(!model.isGroupNode("Concept/sacct"))
        // Deterministic: first member by sorted id keeps the FR-2 inspector
        // working on real documents.
        #expect(model.selectableID(for: "group:session:Session/s1") == "Activity/a1")
        #expect(model.selectableID(for: "Concept/sacct") == "Concept/sacct")
        // Reverse lookup for the selected-ring rendering.
        #expect(model.groupID(containing: "Activity/a1") == "group:session:Session/s1")
        #expect(model.groupID(containing: "Concept/sacct") == nil)
    }

    @Test func recenterTargetFallsBackFromCollapsedMemberToItsGroup() async throws {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.session)
        // a1 is collapsed inside s1's super-node: recentering on the selection
        // means recentering on the group.
        let target = try #require(model.recenterTarget(forSelection: "Activity/a1"))
        let superPosition = try #require(model.position(of: "group:session:Session/s1"))
        #expect(target == superPosition)
        // No selection → nil (the view falls back to the centroid).
        #expect(model.recenterTarget(forSelection: nil) == nil)
    }

    // MARK: - Aggregated layout quality (readability gates)

    @Test func aggregatedLayoutRespectsTheReadabilityGate() async {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.kind)
        // The 12 kind super-nodes alone feed the layout: separation ≥ 24pt.
        let positions = model.displayNodes.reduce(into: [String: CGPoint]()) { dict, node in
            if let position = model.position(of: node.id) { dict[node.id] = position }
        }
        #expect(positions.count == 12)
        let separation = ReadabilityMetrics.minimumSeparation(positions: positions)
        #expect(separation >= 24, "aggregated layout separation \(separation)pt < gate 24pt")
    }

    @Test func groupedLayoutIsDeterministic() async {
        let a = makeModel()
        await a.load()
        await a.setGrouping(.session)
        let b = makeModel()
        await b.load()
        await b.setGrouping(.session)
        #expect(a.displayNodes == b.displayNodes)
        #expect(Set(a.displayNodes.map(\.id)) == Set(b.displayNodes.map(\.id)))
        for node in a.displayNodes {
            #expect(a.position(of: node.id) == b.position(of: node.id), "position drift: \(node.id)")
        }
    }

    // MARK: - Select All / Deselect All (live-user addition)

    @Test func selectAllAndDeselectAllProduceExactSets() {
        var filters = GraphFilters()
        filters.hiddenTypes = [.activity, .concept]
        filters.setAllTypesVisible(true)
        #expect(filters.hiddenTypes.isEmpty)
        #expect(NodeType.allCases.allSatisfy { filters.isVisible($0) })

        filters.setAllTypesVisible(false)
        #expect(filters.hiddenTypes == Set(NodeType.allCases))
        #expect(!NodeType.allCases.contains { filters.isVisible($0) })
    }

    @Test func deselectAllRendersTheDesignedEmptyStateNotABlankCanvas() async {
        let model = makeModel()
        await model.load()
        await model.setAllTypesVisible(false)
        // All 12 types hidden → the view must show its designed empty state;
        // the model surfaces exactly that condition (displayNodes empty).
        #expect(model.displayNodes.isEmpty)
        #expect(model.displayLinks.isEmpty)
        #expect(model.phase == .populated, "the state matrix distinguishes this from .empty")

        // Select All restores the full graph.
        await model.setAllTypesVisible(true)
        #expect(model.displayNodes.count == 33)
        #expect(model.displayLinks.count == 50)
    }

    @Test func deselectAllComposesWithGroupingAndSearch() async {
        let model = makeModel()
        await model.load()
        await model.setGrouping(.session)
        model.searchText = "sacct"

        await model.setAllTypesVisible(false)
        #expect(model.displayNodes.isEmpty)
        // The dimming set over an empty visible graph is empty, not nil-crashed.
        #expect(model.matchedDisplayIDs == nil || model.matchedDisplayIDs?.isEmpty == true)

        await model.setAllTypesVisible(true)
        #expect(model.displayNodes.filter(\.isSuper).count == 2)
        // Search still dims correctly after the round trip.
        #expect(model.matchedDisplayIDs?.contains("group:session:Session/s1") == true)
    }
}
