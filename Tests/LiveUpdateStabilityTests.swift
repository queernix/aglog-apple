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

    // MARK: - Additive updates (P2: anchored refinement — see below)

    /// P2 SEMANTICS CHANGE (spec §Live updates; report §4): with Atlas as
    /// the default ungrouped engine, an additive refresh runs a short
    /// ANCHORED refinement — existing nodes are held by springs to their
    /// prior positions (bounded slack; Mader14: ≤20% stress buys >50%
    /// movement reduction), and the new node is SEEDED at its neighbors'
    /// barycenter and settles among them. The P1 path (copy every CGPoint
    /// verbatim + compass/escape-radius clearance search) pinned nodes
    /// exactly but detached new nodes from their clusters — the escape
    /// radius grew content bounds 920 → 2146 over 60 adds (the dx probe).
    /// Exact preservation survives on the UNCHANGED-topology path (the
    /// property-only gate above) and the grouped/frGrid paths; the
    /// 60-add escape-drift gate lives in AtlasIncrementalTests.
    @Test func additionsRunAnchoredRefinementPlacingTheNewNodeAmongItsNeighbors() async throws {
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
        let newPosition = try #require(model.layoutPositions["Concept/c2"])
        #expect(newPosition.x.isFinite && newPosition.y.isFinite)
        #expect(model.layoutPositions.count == positionsBefore.count + 1)

        // The same sequence from the same initial state lands every node at
        // exactly the same point — deterministic, no hash/random dependence.
        let secondService = StubGraphService(graphResult: .success(graphA()))
        let second = GraphModel(service: { secondService })
        await second.load()
        second.canvasSize = CGSize(width: 1000, height: 800)
        secondService.graphResult = .success(graphAPlusNode)
        await second.refreshInPlace(source: "live-refresh")
        #expect(second.layoutPositions == model.layoutPositions)

        // GEOMETRY on a hub-scale fixture (the 5-node graph's working
        // scale is ~2 units — one new edge legitimately re-scales the
        // whole picture, so shift bounds are meaningless there): one new
        // satellite node joining an established 45-node atlas layout
        // must barely move it and must settle among its neighbors.
        let canvas = CGSize(width: 1600, height: 1000)
        let hubGraphFixture = hubGraph(satelliteCount: 12)
        let hubService = StubGraphService(graphResult: .success(
            makePayload(nodes: hubGraphFixture.nodes, links: hubGraphFixture.links)))
        let hubModel = GraphModel(service: { hubService })
        hubModel.canvasSize = canvas
        await hubModel.load()
        let before = hubModel.layoutPositions
        var withProbe = hubGraphFixture
        withProbe.nodes.append(("Activity/probe", "Activity", "probe"))
        withProbe.links.append(("Activity/probe", "Concept/h2", "mentions"))
        hubService.graphResult = .success(makePayload(nodes: withProbe.nodes, links: withProbe.links))
        await hubModel.refreshInPlace(source: "live-refresh")

        var maxShift: CGFloat = 0
        for (id, prior) in before {
            let after = try #require(hubModel.layoutPositions[id], "existing node vanished: \(id)")
            maxShift = max(maxShift, hypot(after.x - prior.x, after.y - prior.y))
        }
        let probe = try #require(hubModel.layoutPositions["Activity/probe"])
        var nearest = CGFloat.greatestFiniteMagnitude
        for (id, position) in hubModel.layoutPositions where id != "Activity/probe" {
            nearest = min(nearest, hypot(probe.x - position.x, probe.y - position.y))
        }
        print("[anchored] single add: maxShift=\(maxShift), probe→nearest=\(nearest), iterations=\(hubModel.layoutIterationsRun)")
        #expect(maxShift <= 150, "anchored refinement must hold existing nodes (max shift \(maxShift))")
        #expect(
            nearest <= 250,
            "the new node must sit among the graph, not beyond its edge (\(nearest)pt to the nearest node)"
        )
    }

    // MARK: - Removals (P2: anchored refinement, no full relayout)

    /// P2 (spec §Live updates): removals/rewires no longer fall through to
    /// the full relayout — that re-initialization (a fresh PivotMDS
    /// embedding) reset the whole picture on every live removal and was
    /// the fill×fit divergence loop's trigger (see
    /// `liveRemovalsNeverMakeFitToViewUnableToShowTheGraph`). The refresh
    /// now seeds the engine from the survivors' working positions
    /// (`AtlasResult.workingPositions`, the P1 anchored-increment seam)
    /// and runs a bounded anchored refinement: the removed id vanishes,
    /// its neighborhood settles locally, everything else holds.
    @Test func removalRunsAnchoredRefinementInsteadOfAFullRelayout() async throws {
        let canvas = CGSize(width: 1600, height: 1000)
        var graph = hubGraph(satelliteCount: 12)
        let service = StubGraphService(graphResult: .success(makePayload(nodes: graph.nodes, links: graph.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = canvas
        await model.load()

        let positionsBefore = model.layoutPositions
        let epochBefore = model.layoutEpoch
        #expect(positionsBefore.count == graph.nodes.count)

        // Live days-window slide: the oldest satellite of hub 1 drops out.
        let victim = "Activity/a1_0"
        graph.nodes.removeAll { $0.id == victim }
        graph.links.removeAll { $0.source == victim || $0.target == victim }
        service.graphResult = .success(makePayload(nodes: graph.nodes, links: graph.links))

        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore + 1)
        #expect(model.layoutPositions[victim] == nil)
        #expect(Set(model.layoutPositions.keys) == Set(positionsBefore.keys).subtracting([victim]))
        // Survivors hold within the anchored slack — a full relayout
        // re-initializes from PivotMDS and moves most nodes by hundreds of
        // canvas points. One genuinely-moved node is expected and fine
        // (the victim's neighbors settle); wholesale movement is not.
        var maxShift: CGFloat = 0
        for (id, before) in positionsBefore where id != victim {
            let after = try #require(model.layoutPositions[id], "survivor vanished: \(id)")
            maxShift = max(maxShift, hypot(after.x - before.x, after.y - before.y))
        }
        #expect(maxShift <= 200, "survivor moved \(maxShift)pt — removal must refine, not relayout")
        #expect(
            model.layoutIterationsRun <= 45,
            "removal ran \(model.layoutIterationsRun) iterations — the anchored pass is 10–30, a full run is hundreds"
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

    // MARK: - Fill×fit viewport divergence regression (live-removal report)

    /// Hub-heavy dogfood-shaped fixture: 2 projects, 4 sessions, 3 concept
    /// hubs with satellites each, hub-hub co-mentions — the shape whose
    /// removal-triggered full relayouts exposed the fill×fit divergence.
    private func hubGraph(
        satelliteCount: Int
    ) -> (nodes: [(id: String, type: String, label: String)], links: [(source: String, target: String, rel: String)]) {
        var nodes: [(id: String, type: String, label: String)] = [
            ("Project/p1", "Project", "p1"), ("Project/p2", "Project", "p2"),
            ("Session/s1", "Session", "s1"), ("Session/s2", "Session", "s2"),
            ("Session/s3", "Session", "s3"), ("Session/s4", "Session", "s4"),
            ("Concept/h1", "Concept", "h1"), ("Concept/h2", "Concept", "h2"),
            ("Concept/h3", "Concept", "h3"),
        ]
        var links: [(source: String, target: String, rel: String)] = [
            ("Session/s1", "Project/p1", "project"), ("Session/s2", "Project/p1", "project"),
            ("Session/s3", "Project/p2", "project"), ("Session/s4", "Project/p2", "project"),
            ("Concept/h1", "Concept/h2", "co_mention"), ("Concept/h2", "Concept/h3", "co_mention"),
            ("Concept/h1", "Project/p1", "mentions"),
        ]
        for h in 1...3 {
            for k in 0..<satelliteCount {
                let a = "Activity/a\(h)_\(k)"
                nodes.append((a, "Activity", "a\(h)_\(k)"))
                links.append((a, "Concept/h\(h)", "mentions")) // satellite → hub
                links.append((a, "Session/s\((k % 4) + 1)", "session")) // satellite → session
            }
        }
        return (nodes, links)
    }

    /// The fill×fit divergence loop (the "impossible to fit the graph"
    /// regression): ForceLayout normalized every ungrouped output to a
    /// SQUARE [40,960]² canvas, so on a non-square window the live-refresh
    /// cover-fill overfilled the short axis, and the user's ⌘0 re-fit to the
    /// overfilled bounds shrank the scale ~0.575× per cycle; the next fill
    /// then covered the enlarged visible rect — compounding until the
    /// required fit scale fell below `minimumScale` and the silent clamp
    /// made ⌘0 a no-op. Aspect-aware normalization (the layout output now
    /// carries the canvas aspect) must make the fill×fit loop idempotent:
    /// every removal+fit cycle keeps the whole graph showable.
    @Test func liveRemovalsNeverMakeFitToViewUnableToShowTheGraph() async throws {
        let canvas = CGSize(width: 1600, height: 1000) // the real app's non-square window
        var graph = hubGraph(satelliteCount: 12)
        let service = StubGraphService(graphResult: .success(makePayload(nodes: graph.nodes, links: graph.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = canvas
        await model.load()
        model.fitToView()

        for cycle in 1...12 {
            // Live days-window slide: the oldest satellite of hub 1 drops out.
            let victim = "Activity/a1_\(cycle - 1)"
            graph.nodes.removeAll { $0.id == victim }
            graph.links.removeAll { $0.source == victim || $0.target == victim }
            service.graphResult = .success(makePayload(nodes: graph.nodes, links: graph.links))
            await model.refreshInPlace(source: "live-refresh")
            model.fitToView() // the user presses ⌘0 when the fill crops content

            let bounds = model.contentBounds
            let required = min(
                (canvas.width - 2 * GraphViewport.fitPadding) / bounds.width,
                (canvas.height - 2 * GraphViewport.fitPadding) / bounds.height
            )
            let scaleMessage = "cycle \(cycle): fit now requires scale \(String(format: "%.4f", required)) "
                + "< floor \(GraphViewport.minimumScale) — ⌘0 can never show the whole graph "
                + "(bounds \(Int(bounds.width))x\(Int(bounds.height)))"
            #expect(required >= GraphViewport.minimumScale, Comment(stringLiteral: scaleMessage))
            // The stronger, user-visible form: everything on screen after fit.
            let visible = CGRect(
                x: model.viewport.toGraph(.zero).x,
                y: model.viewport.toGraph(.zero).y,
                width: canvas.width / model.viewport.scale,
                height: canvas.height / model.viewport.scale
            )
            let visibleMessage = "cycle \(cycle): after ⌘0 the content bounds \(bounds) exceed the visible rect \(visible)"
            #expect(visible.contains(bounds.insetBy(dx: -1, dy: -1)), Comment(stringLiteral: visibleMessage))
        }
    }

    /// The WHOLESALE half of the fill×fit divergence loop — the 42-node
    /// chain shape the independent review's probe reproduced the defect
    /// with (a 21-node spine with a pendant concept on every spine node —
    /// genuine 2-D extent; a BARE path embeds as a degenerate zero-height
    /// line, a different failure). Each "pin" is a distant revision whose
    /// chain shares NO ids with the previous one: a wholesale topology
    /// change (<50% shared ids — the anchored-refinement guard falls
    /// through) takes the FULL engine path, so the fill runs on EVERY
    /// cycle, and the user's ⌘0 between cycles re-fits to the filled
    /// bounds.
    ///
    /// RED at the P2 HEAD (the reproduced defect): atlas's no-distortion
    /// fit does not force the content bbox to carry the canvas aspect
    /// (unlike frGrid's anisotropic aspect map), so the cover-fill's
    /// ratioX ≠ ratioY overshoots one axis and the bounds compound
    /// (atlas ~1.7×/cycle, frGrid ~1.3×/cycle — the aspect-map clamp
    /// variant on extreme-shape content) until the required fit scale
    /// crosses below `minimumScale` and ⌘0 is permanently dead. P2's
    /// "defused at its trigger" claim only covered the INCREMENTAL
    /// (removal/addition) trigger; this gate pins the wholesale trigger
    /// closed by the fit-achievable fill guard, engine-agnostically:
    /// every cycle's fill must leave ⌘0 able to show the whole graph.
    @Test func wholesalePinBrowseCyclesNeverKillFitToView() async throws {
        let canvas = CGSize(width: 1600, height: 1000) // the real app's non-square window
        for engineID in ["atlas", "frGrid"] {
            let start = tallChain(prefix: "start")
            let service = StubGraphService(graphResult: .success(makePayload(nodes: start.nodes, links: start.links)))
            let model = GraphModel(service: { service }, layoutEngineID: engineID)
            model.canvasSize = canvas
            await model.load()
            model.fitToView()

            for cycle in 1...16 {
                // Pin-browse: revision `cycle` shows a disjoint chain — a
                // wholesale change, full engine run + fill.
                let pin = tallChain(prefix: "pin\(cycle)")
                service.graphResult = .success(makePayload(nodes: pin.nodes, links: pin.links))
                await model.refreshInPlace(source: "history")
                model.fitToView() // the user presses ⌘0 when the fill crops content

                let bounds = model.contentBounds
                let required = min(
                    (canvas.width - 2 * GraphViewport.fitPadding) / bounds.width,
                    (canvas.height - 2 * GraphViewport.fitPadding) / bounds.height
                )
                print("[wholesale] engine=\(engineID) cycle=\(cycle) bounds=\(Int(bounds.width))x\(Int(bounds.height)) required=\(String(format: "%.4f", required))")
                #expect(
                    required >= GraphViewport.minimumScale,
                    "engine \(engineID) cycle \(cycle): fit now requires scale \(String(format: "%.4f", required)) < floor \(GraphViewport.minimumScale) — ⌘0 can never show the whole graph (bounds \(Int(bounds.width))x\(Int(bounds.height)))"
                )
                // The stronger, user-visible form: everything on screen after fit.
                let visible = CGRect(
                    x: model.viewport.toGraph(.zero).x,
                    y: model.viewport.toGraph(.zero).y,
                    width: canvas.width / model.viewport.scale,
                    height: canvas.height / model.viewport.scale
                )
                #expect(
                    visible.contains(bounds.insetBy(dx: -1, dy: -1)),
                    "engine \(engineID) cycle \(cycle): after ⌘0 the content bounds \(bounds) exceed the visible rect \(visible)"
                )
            }
        }
    }

    /// The review probe's 42-node chain shape: a 21-node activity spine
    /// with a pendant concept on every spine node. The pendants give the
    /// embedding genuine 2-D extent (a bare path embeds as a degenerate
    /// zero-height line under both engines — a different failure), and the
    /// resulting bbox aspect (~2.6 atlas / ~1.35 frGrid against the 1.6
    /// canvas) is what makes the uniform cover-fill overshoot an axis.
    private func tallChain(
        prefix: String
    ) -> (nodes: [(id: String, type: String, label: String)], links: [(source: String, target: String, rel: String)]) {
        var nodes: [(id: String, type: String, label: String)] = []
        var links: [(source: String, target: String, rel: String)] = []
        for i in 0..<21 {
            let spine = "Activity/\(prefix)_c\(i)"
            nodes.append((spine, "Activity", "\(prefix)_c\(i)"))
            let pendant = "Concept/\(prefix)_p\(i)"
            nodes.append((pendant, "Concept", "\(prefix)_p\(i)"))
            links.append((spine, pendant, "mentions"))
            if i > 0 {
                links.append(("Activity/\(prefix)_c\(i - 1)", spine, "mentions"))
            }
        }
        return (nodes, links)
    }

    /// The fit floor must never be SILENT (the terminal state the divergence
    /// loop used to reach): when the content cannot fit even at
    /// `minimumScale`, ⌘0 still delivers the best-effort viewport — floor
    /// scale, the content bounds' CENTER exactly at the canvas center (a
    /// re-center, never a no-op) — and records the clamp in the trace
    /// (`ev=fit_floor`), so "⌘0 does nothing" is diagnosable from the
    /// evidence log.
    ///
    /// P2 SETUP CHANGE (justified): the original gate manufactured the
    /// overfilled-past-floor state via a live REMOVAL — the full relayout
    /// it triggered ran the fill, which cover-filled the huge zoomed-out
    /// rect. With anchored refinement (P2) a removal no longer re-runs
    /// the full engine, so the refresh path can no longer create that
    /// state — that is the divergence fix working at its trigger; the
    /// fill×fit loop gate above proves the removal path stays fittable.
    /// The FLOOR BEHAVIOR under test is unchanged, so the state is now
    /// constructed directly: a node dragged far off-canvas inflates the
    /// content bounds exactly the way the overfilling fill used to.
    @Test func fitBelowTheScaleFloorIsBestEffortCenteredAndNeverSilent() async throws {
        let canvas = CGSize(width: 1600, height: 1000)
        let graph = hubGraph(satelliteCount: 12)
        let service = StubGraphService(graphResult: .success(makePayload(nodes: graph.nodes, links: graph.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = canvas
        await model.load()
        model.fitToView()
        // The user zoomed all the way out trying to see everything…
        model.setZoomScale(GraphViewport.minimumScale)
        // …then drags one node far off-canvas — the content bounds blow
        // past what the floor can fit (the state the removal-triggered
        // fill used to create).
        model.moveNode("Concept/h1", to: CGPoint(x: 60000, y: 500))

        let bounds = model.contentBounds
        let required = min(
            (canvas.width - 2 * GraphViewport.fitPadding) / bounds.width,
            (canvas.height - 2 * GraphViewport.fitPadding) / bounds.height
        )
        #expect(
            required < GraphViewport.minimumScale,
            "fixture must overfill past the floor (required \(String(format: "%.4f", required)))"
        )

        await TraceTestSupport.withIsolatedTrace { // rethrows — the closure throws nothing; the stale `try` is gone
            _ = model.fitToView() // the user presses ⌘0

            // Best-effort geometry: floor scale, content center at the canvas
            // center — ⌘0 always re-centers, never a silent no-op.
            #expect(model.viewport.scale == GraphViewport.minimumScale)
            let drawnCenter = model.viewport.toView(CGPoint(x: bounds.midX, y: bounds.midY))
            #expect(abs(drawnCenter.x - canvas.width / 2) < 1e-6)
            #expect(abs(drawnCenter.y - canvas.height / 2) < 1e-6)
            // Diagnosable: the clamp is on the record.
            let floorLine = TraceTestSupport.lines().last { $0.contains("ev=fit_floor") }
            #expect(floorLine != nil, "the floor clamp must be traced, log: \(TraceTestSupport.lines())")
        }
    }
}