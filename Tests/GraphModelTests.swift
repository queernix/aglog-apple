import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// View-model tests for the graph's filter/search state logic (FR-6/FR-7) and
/// the state matrix — all against a stub `AglogServicing` (spec §6.5: views
/// depend on the protocol; fixture-driven tests need no server).
@MainActor
@Suite("Graph model (filters, search, state matrix)")
struct GraphModelTests {
    // MARK: - Stub service

    @MainActor
    final class StubGraphService: AglogServicing {
        private(set) var graphCalls: [(days: Int?, project: String?)] = []

        var graphResult: Result<GraphPayload, Error>

        /// Phase-capture hook (the RecoveryResyncTests phasesAtCall
        /// discipline): run at the start of each graph call.
        var onGraphCall: (() -> Void)?

        init(graphResult: Result<GraphPayload, Error> = .success(try! Fixtures.decode(
            GraphPayload.self, from: "graph.json"
        ))) {
            self.graphResult = graphResult
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            onGraphCall?()
            graphCalls.append((days, project))
            return try graphResult.get()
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
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    private func makeModel(service: StubGraphService) -> GraphModel {
        GraphModel(service: { service })
    }

    // MARK: - Fixture graph facts used by the assertions below

    /// The vendored graph fixture: 33 nodes (4 Activity), 50 links.
    private var fixtureGraph: GraphPayload {
        try! Fixtures.decode(GraphPayload.self, from: "graph.json")
    }

    // MARK: - Load + state matrix

    @Test func loadPopulatesWithLayoutForEveryNode() async throws {
        let graph = fixtureGraph
        let service = StubGraphService(graphResult: .success(graph))
        let model = makeModel(service: service)

        #expect(model.phase == .loading)
        await model.load()

        #expect(model.phase == .populated)
        #expect(model.visibleNodes.count == 33)
        // 50 links: the 008 corpus carries the four structural rels plus
        // the ModelUsage→Session session rendering and a co_mention pair.
        #expect(model.visibleLinks.count == 50)
        // Layout positions exist for every fetched node (normalized canvas).
        for node in graph.nodes {
            let position = try #require(model.position(of: node.id))
            #expect(position.x >= 0 && position.x <= 1000)
            #expect(position.y >= 0 && position.y <= 1000)
        }
    }

    @Test func emptyGraphYieldsTheEmptyPhase() async {
        let service = StubGraphService(graphResult: .success(try! Fixtures.decode(
            GraphPayload.self, from: "graph-empty.json"
        )))
        let model = makeModel(service: service)
        await model.load()
        #expect(model.phase == .empty)
    }

    @Test func apiFailureYieldsFailedPhaseWithVerbatimMessage() async {
        let service = StubGraphService(graphResult: .failure(AglogAPIError(
            code: .notFound, message: "Project/p1 not found", httpStatusCode: 404
        )))
        let model = makeModel(service: service)
        await model.load()

        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed phase, got \(model.phase)")
            return
        }
        // Spec §3.1: the envelope message renders verbatim.
        #expect(message.contains("Project/p1 not found"))
        #expect(message.contains("not_found"))
    }

    // MARK: - M2.12 in-place refresh (the reconnect resync's graph heal)

    /// The 2026-12-10 resync follow-up drives `refreshInPlace(source:)` on a
    /// poll-driven reconnect (resyncLibrarySurfaces' first line) — this pins
    /// the model-level heal property the wiring depends on: a FAILED graph
    /// fetch heals IN PLACE, the stale picture visible throughout (the
    /// timeline heal pin's mirror, RecoveryResyncTests). A regression pin,
    /// not a RED driver: the primitive already existed; this suite had no
    /// refreshInPlace coverage.
    @Test func refreshInPlaceHealsAFailedFetchKeepingThePayloadVisible() async throws {
        let service = StubGraphService()
        let model = makeModel(service: service)
        await model.load()
        #expect(model.phase == .populated)
        #expect(model.payload != nil)

        // The outage shape: a refresh while the server is down fails OVER
        // the visible payload (stale-under-banner, FR-17).
        service.graphResult = .failure(URLError(.cannotConnectToHost))
        await model.refreshInPlace(source: "test")
        guard case .failed = model.phase else {
            Issue.record("the outage refresh must surface the failure")
            return
        }
        #expect(model.payload != nil, "the stale picture stays visible under the failure banner")

        // The reconnect refetch — the exact call resyncLibrarySurfaces makes.
        let failedPhase = model.phase
        var phasesAtCall: [GraphModel.Phase] = []
        service.onGraphCall = { phasesAtCall.append(model.phase) }
        service.graphResult = .success(fixtureGraph)
        await model.refreshInPlace(source: "test")

        #expect(phasesAtCall == [failedPhase],
                "the in-place heal never flips the loading skeleton over the stale picture")
        #expect(model.phase == .populated)
    }

    // MARK: - FR-6 filters

    @Test func timeWindowChangeRequeriesTheAPIWithTheDaysParameter() async {
        let service = StubGraphService()
        let model = makeModel(service: service)
        await model.load()
        #expect(service.graphCalls.map(\.days) == [nil]) // All time → parameter omitted

        await model.setTimeWindow(.week)
        #expect(service.graphCalls.map(\.days) == [nil, 7])

        await model.setTimeWindow(.quarter)
        #expect(service.graphCalls.map(\.days) == [nil, 7, 90])

        // Back to All: parameter omitted again.
        await model.setTimeWindow(.all)
        #expect(service.graphCalls.map(\.days) == [nil, 7, 90, nil])
        // A redundant set is a no-op (no extra fetch).
        await model.setTimeWindow(.all)
        #expect(service.graphCalls.count == 4)
    }

    @Test func typeFiltersHideNodesAndIncidentLinks() async {
        let graph = fixtureGraph
        let service = StubGraphService(graphResult: .success(graph))
        let model = makeModel(service: service)
        await model.load()

        model.setTypeVisible(.activity, false)
        #expect(model.visibleNodes.count == 29) // 33 − 4 activities
        #expect(model.visibleNodes.allSatisfy { $0.type != .activity })

        let visibleIDs = Set(model.visibleNodes.map(\.id))
        // Links render only when BOTH endpoints are visible (incident edges drop).
        let expected = graph.links.filter {
            visibleIDs.contains($0.source) && visibleIDs.contains($0.target)
        }
        #expect(model.visibleLinks == expected)

        // Toggling back restores the full graph.
        model.setTypeVisible(.activity, true)
        #expect(model.visibleNodes.count == 33)
        #expect(model.visibleLinks.count == 50)
    }

    @Test func danglingLinksAreTolerated() async throws {
        // Spec §3.2: /graph may emit links whose other endpoint is not in the node
        // set — clients skip them without error.
        let payload = try JSONDecoder().decode(GraphPayload.self, from: Data(#"""
        {
          "nodes": [
            { "id": "Activity/a1", "type": "Activity", "label": "one" },
            { "id": "Concept/c1", "type": "Concept", "label": "c1" }
          ],
          "links": [
            { "source": "Activity/a1", "target": "Concept/c1", "rel": "mentions" },
            { "source": "Activity/a1", "target": "Concept/missing", "rel": "mentions" },
            { "source": "Session/absent", "target": "Activity/a1", "rel": "session" }
          ]
        }
        """#.utf8))
        let service = StubGraphService(graphResult: .success(payload))
        let model = makeModel(service: service)
        await model.load()

        #expect(model.phase == .populated)
        #expect(model.visibleLinks.count == 1)
        #expect(model.visibleLinks.first?.rel == .mentions)
    }

    // MARK: - FR-7 search

    @Test func searchMatchesLabelOrIdCaseInsensitively() {
        // GraphNode has no public memberwise init — build test nodes from literals.
        let decoded = try! JSONDecoder().decode([GraphNode].self, from: Data(#"""
        [
          { "id": "Concept/sacct", "type": "Concept", "label": "sacct" },
          { "id": "Knowledge/k2", "type": "Knowledge", "label": "sacct Elapsed counts wall-clock seconds" },
          { "id": "Activity/a1", "type": "Activity", "label": "fix: fixed parser regex" }
        ]
        """#.utf8))

        // Label match, case-insensitive.
        #expect(GraphSearch.matches("SACCT", node: decoded[0]))
        #expect(GraphSearch.matches("sacct", node: decoded[1]))
        // Id match.
        #expect(GraphSearch.matches("a1", node: decoded[2]))
        #expect(!GraphSearch.matches("sacct", node: decoded[2]))
        // Empty query matches everything.
        #expect(decoded.allSatisfy { GraphSearch.matches("  ", node: $0) })
    }

    @Test func searchDimsNonMatchesWithoutRequerying() async throws {
        let service = StubGraphService()
        let model = makeModel(service: service)
        await model.load()
        let callsAfterLoad = service.graphCalls.count

        // "sacct" matches the Concept (label) and the Knowledge item (label),
        // not the other 12 nodes.
        model.searchText = "SACCT"
        let matched = try #require(model.matchedNodeIDs)
        #expect(matched == ["Concept/sacct", "Knowledge/k2"])
        #expect(service.graphCalls.count == callsAfterLoad) // FR-7: no re-query

        // Clearing the query clears the dimming set.
        model.searchText = ""
        #expect(model.matchedNodeIDs == nil)
        #expect(service.graphCalls.count == callsAfterLoad)
    }

    // MARK: - FR-5 node drag

    @Test func dragOverridesPersistForTheSession() async throws {
        let service = StubGraphService()
        let model = makeModel(service: service)
        await model.load()

        let node = try #require(model.visibleNodes.first)
        let before = try #require(model.position(of: node.id))
        let target = CGPoint(x: 123, y: 456)
        model.moveNode(node.id, to: target)

        // The override wins and survives type filtering.
        #expect(model.position(of: node.id) == target)
        #expect(model.position(of: node.id) != before)
        model.setTypeVisible(node.type, false)
        #expect(model.position(of: node.id) == target)
    }
}

/// GraphFilters pure-enum coverage.
@Suite("GraphFilters")
struct GraphFiltersTests {
    @Test func daysParameterFollowsTheAPISemantics() {
        #expect(GraphFilters().daysParameter == nil) // All time → omit
        var filters = GraphFilters()
        filters.daysWindow = .week
        #expect(filters.daysParameter == 7)
        filters.daysWindow = .month
        #expect(filters.daysParameter == 30)
        filters.daysWindow = .quarter
        #expect(filters.daysParameter == 90)
        filters.daysWindow = .all
        #expect(filters.daysParameter == nil)
    }

    @Test func typeVisibilityStartsFullyVisible() {
        let filters = GraphFilters()
        #expect(NodeType.allCases.allSatisfy { filters.isVisible($0) })
        #expect(filters.hiddenTypes.isEmpty)
    }
}
