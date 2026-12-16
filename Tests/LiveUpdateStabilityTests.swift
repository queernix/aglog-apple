import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// Live-refresh layout stability: a populated phase must never expose a
/// blank canvas, an unchanged layout topology must not re-run ForceLayout,
/// and additive updates must pin every existing position.
@MainActor
@Suite("Graph model live-update stability")
struct LiveUpdateStabilityTests {
    // MARK: - Stub service

    @MainActor
    final class StubGraphService: AglogServicing {
        var graphResult: Result<GraphPayload, Error>
        var onGraphCall: (() -> Void)?

        init(graphResult: Result<GraphPayload, Error>) {
            self.graphResult = graphResult
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            onGraphCall?()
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

    /// A graph call that blocks until the test releases it. This makes the
    /// loading phase observable without sleeps or scheduler-dependent polling.
    @MainActor
    final class GatedGraphService: AglogServicing {
        var graphResult: Result<GraphPayload, Error>

        private var graphCallCount = 0
        private var graphCallWaiter: CheckedContinuation<Void, Never>?
        private var releaseWaiter: CheckedContinuation<Void, Never>?
        private var released = false

        init(graphResult: Result<GraphPayload, Error>) {
            self.graphResult = graphResult
        }

        func waitUntilGraphCalled() async {
            if graphCallCount > 0 { return }
            await withCheckedContinuation { graphCallWaiter = $0 }
        }

        func releaseGraph() {
            released = true
            releaseWaiter?.resume()
            releaseWaiter = nil
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            graphCallCount += 1
            graphCallWaiter?.resume()
            graphCallWaiter = nil
            if !released {
                await withCheckedContinuation { releaseWaiter = $0 }
            }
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

    // MARK: - Payload construction

    private func makePayload(
        nodes: [(id: String, type: String, label: String)],
        links: [(source: String, target: String, rel: String)]
    ) -> GraphPayload {
        let nodeObjects = nodes.map { ["id": $0.id, "type": $0.type, "label": $0.label] }
        let linkObjects = links.map { ["source": $0.source, "target": $0.target, "rel": $0.rel] }
        let data = try! JSONSerialization.data(withJSONObject: [
            "nodes": nodeObjects,
            "links": linkObjects,
        ])
        return try! JSONDecoder().decode(GraphPayload.self, from: data)
    }

    private func graphA(labelSuffix: String = "") -> GraphPayload {
        makePayload(
            nodes: [
                ("Activity/a1", "Activity", "a1\(labelSuffix)"),
                ("Activity/a2", "Activity", "a2\(labelSuffix)"),
                ("Concept/c1", "Concept", "c1\(labelSuffix)"),
                ("Session/s1", "Session", "s1\(labelSuffix)"),
            ],
            links: [
                ("Activity/a1", "Concept/c1", "mentions"),
                ("Activity/a2", "Concept/c1", "mentions"),
            ]
        )
    }

    private var graphAPlusNode: GraphPayload {
        makePayload(
            nodes: [
                ("Activity/a1", "Activity", "a1"),
                ("Activity/a2", "Activity", "a2"),
                ("Concept/c1", "Concept", "c1"),
                ("Concept/c2", "Concept", "c2"),
                ("Session/s1", "Session", "s1"),
            ],
            links: [
                ("Activity/a1", "Concept/c1", "mentions"),
                ("Activity/a2", "Concept/c1", "mentions"),
                ("Activity/a1", "Concept/c2", "mentions"),
            ]
        )
    }

    private var graphAMinusNode: GraphPayload {
        makePayload(
            nodes: [
                ("Activity/a1", "Activity", "a1"),
                ("Concept/c1", "Concept", "c1"),
                ("Session/s1", "Session", "s1"),
            ],
            links: [
                ("Activity/a1", "Concept/c1", "mentions"),
            ]
        )
    }

    private func groupedGraph(extraActivity: Bool) -> GraphPayload {
        var nodes = [
            (id: "Activity/a1", type: "Activity", label: "a1"),
            (id: "Activity/a2", type: "Activity", label: "a2"),
            (id: "Session/s1", type: "Session", label: "s1"),
            (id: "Project/p1", type: "Project", label: "p1"),
            (id: "Concept/c1", type: "Concept", label: "c1"),
        ]
        var links = [
            (source: "Activity/a1", target: "Session/s1", rel: "session"),
            (source: "Activity/a2", target: "Session/s1", rel: "session"),
            (source: "Session/s1", target: "Project/p1", rel: "project"),
            (source: "Activity/a1", target: "Concept/c1", rel: "mentions"),
        ]
        if extraActivity {
            // Joins the existing project group; every aggregated edge it
            // produces duplicates one the group already has.
            nodes.append(("Activity/a3", "Activity", "a3"))
            links.append(("Activity/a3", "Session/s1", "session"))
            links.append(("Activity/a3", "Concept/c1", "mentions"))
        }
        return makePayload(nodes: nodes, links: links)
    }

    /// Exact exploded-group repro: both founding activities mention the concept,
    /// so the project's aggregated topology is already complete before `a3`
    /// arrives through the same session/project and concept edges.
    private func explodedProjectGraph(
        extraActivity: Bool,
        labelSuffix: String = ""
    ) -> GraphPayload {
        var nodes = [
            (id: "Activity/a1", type: "Activity", label: "a1\(labelSuffix)"),
            (id: "Activity/a2", type: "Activity", label: "a2\(labelSuffix)"),
            (id: "Session/s1", type: "Session", label: "s1\(labelSuffix)"),
            (id: "Project/p1", type: "Project", label: "p1\(labelSuffix)"),
            (id: "Concept/c1", type: "Concept", label: "c1\(labelSuffix)"),
        ]
        var links = [
            (source: "Activity/a1", target: "Session/s1", rel: "session"),
            (source: "Activity/a2", target: "Session/s1", rel: "session"),
            (source: "Session/s1", target: "Project/p1", rel: "project"),
            (source: "Activity/a1", target: "Concept/c1", rel: "mentions"),
            (source: "Activity/a2", target: "Concept/c1", rel: "mentions"),
        ]
        if extraActivity {
            nodes.append(("Activity/a3", "Activity", "a3\(labelSuffix)"))
            links.append(("Activity/a3", "Session/s1", "session"))
            links.append(("Activity/a3", "Concept/c1", "mentions"))
        }
        return makePayload(nodes: nodes, links: links)
    }

    private func payload(
        nodes: [GraphNode],
        links: [GraphLink]
    ) -> GraphPayload {
        makePayload(
            nodes: nodes.map { ($0.id, $0.type.rawValue, $0.label) },
            links: links.map { ($0.source, $0.target, $0.rel.rawValue) }
        )
    }

    // MARK: - Loading invariant

    @Test func populatedNeverObservesAnEmptyLayout() async throws {
        let service = GatedGraphService(graphResult: .success(graphA()))
        let model = GraphModel(service: { service })
        var phases: [GraphModel.Phase] = []
        var populatedPositionCounts: [Int] = []
        model.onDidSetPhase = { [weak model] phase in
            phases.append(phase)
            if phase == .populated {
                populatedPositionCounts.append(model?.layoutPositions.count ?? -1)
            }
        }

        let load = Task { await model.load() }
        await service.waitUntilGraphCalled()
        #expect(model.phase == .loading, "the first non-empty load must show loading while the fetch is in flight")
        #expect(model.layoutPositions.isEmpty)

        service.releaseGraph()
        await load.value

        #expect(phases.first == .loading)
        #expect(phases.last == .populated)
        #expect(!populatedPositionCounts.isEmpty)
        #expect(populatedPositionCounts.allSatisfy { $0 > 0 },
                "populated was published before layout positions existed: \(populatedPositionCounts)")
        #expect(model.layoutPositions.count == graphA().nodes.count)
    }

    // MARK: - Unchanged topology

    @Test func propertyOnlyRefreshSkipsRelayoutAndPreservesEveryPosition() async throws {
        let service = StubGraphService(graphResult: .success(graphA()))
        let model = GraphModel(service: { service })
        await model.load()
        model.canvasSize = CGSize(width: 1000, height: 800)
        model.setZoomScale(1.4)
        model.pan(by: CGSize(width: 70, height: -35))

        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        var phasesAtCall: [GraphModel.Phase] = []
        service.onGraphCall = { phasesAtCall.append(model.phase) }
        service.graphResult = .success(graphA(labelSuffix: " — property-only revision"))

        await model.refreshInPlace(source: "live-refresh")

        #expect(phasesAtCall == [.populated], "an in-place refresh must never flash .loading")
        #expect(model.phase == .populated)
        #expect(model.layoutEpoch == epochBefore)
        #expect(model.layoutPositions == positionsBefore)
    }

    // MARK: - Additive updates

    @Test func additionsKeepEveryExistingPositionAndPlaceOnlyTheNewNode() async throws {
        let service = StubGraphService(graphResult: .success(graphA()))
        let model = GraphModel(service: { service })
        await model.load()
        model.canvasSize = CGSize(width: 1000, height: 800)

        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        service.graphResult = .success(graphAPlusNode)

        await model.refreshInPlace(source: "live-refresh")

        #expect(model.phase == .populated)
        #expect(model.layoutEpoch == epochBefore + 1)
        for (id, position) in positionsBefore {
            #expect(model.layoutPositions[id] == position, "existing node moved: \(id)")
        }
        let newPosition = try #require(model.layoutPositions["Concept/c2"])
        #expect(newPosition.x.isFinite && newPosition.y.isFinite)
        #expect(model.layoutPositions.count == positionsBefore.count + 1)

        // The same sequence from the same initial state lands the new node at
        // exactly the same point — deterministic, no hash/random dependence.
        let secondService = StubGraphService(graphResult: .success(graphA()))
        let second = GraphModel(service: { secondService })
        await second.load()
        second.canvasSize = CGSize(width: 1000, height: 800)
        secondService.graphResult = .success(graphAPlusNode)
        await second.refreshInPlace(source: "live-refresh")
        #expect(second.layoutPositions == model.layoutPositions)
    }

    // MARK: - Removals

    @Test func removalFallsBackToFullRelayout() async throws {
        let service = StubGraphService(graphResult: .success(graphA()))
        let model = GraphModel(service: { service })
        await model.load()
        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        service.graphResult = .success(graphAMinusNode)

        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore + 1)
        #expect(model.layoutPositions["Activity/a2"] == nil)
        #expect(Set(model.layoutPositions.keys) == ["Activity/a1", "Concept/c1", "Session/s1"])
        #expect(
            model.layoutPositions.contains { id, position in
                positionsBefore[id] != nil && positionsBefore[id] != position
            },
            "removal must force a genuine full relayout, not just change keys/epoch"
        )
    }

    // MARK: - Exploded groups

    @Test func explodedGroupMemberAddOnUnchangedTopologyIsVisibleAndStable() async throws {
        let groupID = "group:project:Project/p1"
        let service = StubGraphService(
            graphResult: .success(explodedProjectGraph(extraActivity: false))
        )
        let model = GraphModel(service: { service })
        await model.load()
        await model.setGrouping(.project)
        model.toggleGroup(groupID)

        // Snapshot EVERY exploded member position, then add a3 with the
        // exact same session/project and concept edges the founding members
        // already have. The canonical collapsed topology is unchanged, so
        // this must be the .unchanged path — no relayout, no re-slotting.
        let existingMemberIDs = ["Activity/a1", "Activity/a2"]
        let positionsBefore = model.explodedPositions
        #expect(Set(positionsBefore.keys) == Set(existingMemberIDs))
        let layoutBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch

        service.graphResult = .success(explodedProjectGraph(extraActivity: true))
        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore, "a member add must not relayout")
        #expect(model.layoutPositions == layoutBefore)
        #expect(model.displayNodes.contains { $0.id == "Activity/a3" })
        let a3 = try #require(model.explodedPositions["Activity/a3"])
        #expect(a3.x.isFinite && a3.y.isFinite)
        for (id, position) in positionsBefore {
            #expect(
                model.explodedPositions[id] == position,
                "existing exploded member moved: \(id)"
            )
        }
        #expect(model.explodedPositions.count == positionsBefore.count + 1)

        // A property-only refresh re-derives nothing: same anchor, same
        // members, same positions.
        let explodedBeforePropertyRefresh = model.explodedPositions
        service.graphResult = .success(
            explodedProjectGraph(extraActivity: true, labelSuffix: " — property-only revision")
        )
        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore)
        #expect(model.explodedPositions == explodedBeforePropertyRefresh)
    }

    @Test func propertyOnlyRefreshImmediatelyAfterExplodeLeavesLayoutUntouched() async throws {
        let groupID = "group:project:Project/p1"
        let service = StubGraphService(
            graphResult: .success(explodedProjectGraph(extraActivity: false))
        )
        let model = GraphModel(service: { service })
        await model.load()
        await model.setGrouping(.project)
        model.toggleGroup(groupID)

        let layoutBefore = model.layoutPositions
        let explodedBefore = model.explodedPositions
        let epochBefore = model.layoutEpoch
        #expect(!explodedBefore.isEmpty)

        // Explode changed only the RENDER state, not the canonical collapsed
        // topology, so the very next refresh must be `.unchanged`.
        service.graphResult = .success(
            explodedProjectGraph(extraActivity: false, labelSuffix: " — property-only revision")
        )
        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore)
        #expect(model.layoutPositions == layoutBefore)
        #expect(model.explodedPositions == explodedBefore)
    }

    // MARK: - Additive readability

    @Test func additivePlacementKeepsEveryExistingPositionAndClearsTheReadabilityFloor() async throws {
        let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
        let service = StubGraphService(
            graphResult: .success(payload(nodes: nodes, links: links))
        )
        let model = GraphModel(service: { service })
        await model.load()
        await model.setGrouping(.project)

        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        service.graphResult = .success(
            makePayload(
                nodes: nodes.map { ($0.id, $0.type.rawValue, $0.label) }
                    + [("Concept/probe", "Concept", "probe")],
                links: links.map { ($0.source, $0.target, $0.rel.rawValue) }
                    + [("Artifact/f1", "Concept/probe", "mentions")]
            )
        )
        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore + 1)
        for (id, position) in positionsBefore {
            #expect(model.layoutPositions[id] == position, "existing node moved: \(id)")
        }
        #expect(model.layoutPositions["Concept/probe"] != nil)
        let separation = ReadabilityMetrics.minimumSeparation(positions: model.layoutPositions)
        #expect(
            separation >= 24,
            "additive placement left only \(separation)pt clearance; floor is 24pt"
        )
    }

    // MARK: - Grouped aggregation

    @Test func groupedPayloadChangeWithIdenticalAggregatedTopologyIsANoOp() async throws {
        let service = StubGraphService(graphResult: .success(groupedGraph(extraActivity: false)))
        let model = GraphModel(service: { service })
        await model.load()
        await model.setGrouping(.project)
        model.canvasSize = CGSize(width: 1000, height: 800)

        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        service.graphResult = .success(groupedGraph(extraActivity: true))

        await model.refreshInPlace(source: "live-refresh")

        #expect(model.phase == .populated)
        #expect(model.layoutEpoch == epochBefore)
        #expect(model.layoutPositions == positionsBefore)
    }
}