import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// P2 integration gates — Atlas as the DEFAULT ungrouped engine with
/// ANCHORED INCREMENTAL updates (spec 2026-12-22 §Live updates; literature
/// report §4: position inheritance + anchor springs [Lyons 1992 via
/// Mader14 ch. 3], neighbor-barycenter seeding, high-energy local
/// refinement [Crnovrsanin et al. 2017]).
///
/// The behavioral contract under test, end to end through GraphModel:
/// - Live refreshes (refreshInPlace) with an UNGROUPED atlas layout NO
///   LONGER re-run the full engine for removals/rewires/additions — they
///   refine in place, seeded from the survivors' working positions
///   (`AtlasResult.workingPositions`, the P1 anchored-increment seam).
/// - New nodes are seeded at their neighbors' barycenter and settle among
///   them — replacing the compass/escape-radius search whose escape drift
///   grew the content bounds 920 → 2146 over 60 adds (the dx probe).
/// - Full AtlasLayout runs only on the non-fill fetch paths (initial load,
///   Cmd-R, project/time-window/mode changes).
/// - Same payload → same positions through the INTEGRATED path, including
///   across server-side input order.
/// - frGrid stays selectable and byte-matches the legacy FR output; the
///   persisted setting coerces unknown values to the default (the
///   DistributionMethod/UpdateInterval forward-compat discipline).

// MARK: - Stub service (same surface as LiveUpdateStabilityTests' stub)

@MainActor
private final class StubAtlasService: AglogServicing {
    var graphResult: Result<GraphPayload, Error>

    init(graphResult: Result<GraphPayload, Error>) {
        self.graphResult = graphResult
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
        try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
    }

    func link(_ request: LinkRequest) async throws -> LinkResponse {
        try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
    }
}

// MARK: - Fixture helpers

@MainActor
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

/// The live-update workload shape: project/session/concept hubs with
/// activity satellites (the same skeleton as the fill×fit regression's
/// `hubGraph`, local so this suite owns its copy).
private func hubFixture(satelliteCount: Int) -> (nodes: [(id: String, type: String, label: String)], links: [(source: String, target: String, rel: String)]) {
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
            links.append((a, "Concept/h\(h)", "mentions"))
            links.append((a, "Session/s\((k % 4) + 1)", "session"))
        }
    }
    return (nodes, links)
}

/// The synthetic 1k workload (ForceLayoutTests' generator) as tuples the
/// refresh loop can extend.
private func syntheticFixtureTuples() -> (nodes: [(id: String, type: String, label: String)], links: [(source: String, target: String, rel: String)]) {
    let (nodes, links) = ForceLayoutTests.syntheticGraph()
    return (
        nodes.map { ($0.id, "Concept", $0.id) },
        links.map { ($0.source, $0.target, "mentions") }
    )
}

@MainActor
private func syntheticPayloadNodes() -> [(id: String, type: String, label: String)] {
    syntheticFixtureTuples().nodes
}

@MainActor
private func syntheticPayloadLinks() -> [(source: String, target: String, rel: String)] {
    syntheticFixtureTuples().links
}

// MARK: - GraphModel integration: anchored live updates

@MainActor
@Suite("Atlas incremental integration (GraphModel)")
struct AtlasIncrementalTests {
    // MARK: Removals → anchored refinement (RED pre-P2: full relayout)

    /// RED pre-P2: the removal path re-ran the FULL engine (fresh
    /// PivotMDS init) — every survivor jumped, and the iteration count was
    /// the full-run budget. The anchored refinement must instead hold
    /// every survivor within a bounded slack of its prior position and run
    /// a short pass (the removal's neighborhood settles locally).
    @Test func removalRefinesInPlaceInsteadOfRelayouting() async throws {
        let fixture = hubFixture(satelliteCount: 12)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = CGSize(width: 1600, height: 1000)
        await model.load()

        let positionsBefore = model.layoutPositions
        let boundsBefore = model.contentBounds
        let epochBefore = model.layoutEpoch
        #expect(positionsBefore.count == fixture.nodes.count)

        // Live days-window slide: the oldest satellite of hub 1 drops out.
        var pruned = fixture
        pruned.nodes.removeAll { $0.id == "Activity/a1_0" }
        pruned.links.removeAll { $0.source == "Activity/a1_0" || $0.target == "Activity/a1_0" }
        service.graphResult = .success(makePayload(nodes: pruned.nodes, links: pruned.links))

        await model.refreshInPlace(source: "live-refresh")

        #expect(model.layoutEpoch == epochBefore + 1)
        #expect(model.layoutPositions["Activity/a1_0"] == nil)
        #expect(model.layoutPositions.count == positionsBefore.count - 1)
        // Anchored slack: every survivor stays near its prior position — a
        // full relayout re-initializes from PivotMDS and moves most of the
        // graph by hundreds of canvas points.
        var maxShift: CGFloat = 0
        var meanShift: Double = 0
        for (id, before) in positionsBefore where id != "Activity/a1_0" {
            let after = try #require(model.layoutPositions[id], "survivor vanished: \(id)")
            let shift = hypot(after.x - before.x, after.y - before.y)
            maxShift = max(maxShift, shift)
            meanShift += Double(shift) / Double(positionsBefore.count - 1)
        }
        print("[anchored] removal: maxShift=\(maxShift) meanShift=\(meanShift) iterations=\(model.layoutIterationsRun)")
        #expect(maxShift <= 150, "survivor \(maxShift)pt — removal must refine, not relayout")
        #expect(meanShift <= 40, "mean survivor shift \(meanShift)pt — the picture must hold")
        // A short refinement pass, not a full engine run (a full atlas run
        // on this fixture reports hundreds of iterations).
        #expect(
            model.layoutIterationsRun <= 45,
            "removal ran \(model.layoutIterationsRun) iterations — the anchored pass is 10–30"
        )
        // No refit either way: the frame the user is looking at persists.
        let boundsAfter = model.contentBounds
        #expect(
            boundsAfter.width <= boundsBefore.width * 1.25 && boundsAfter.height <= boundsBefore.height * 1.25,
            "removal must not re-fit or fill: bounds \(boundsBefore) → \(boundsAfter)"
        )
    }

    // MARK: Additions → barycenter + anchored refinement (RED pre-P2: escape drift)

    /// RED pre-P2: the additions path copied every existing position and
    /// placed new nodes via the compass/escape-radius search — new nodes
    /// detached from their clusters and the escape radius pushed content
    /// bounds 920 → 2146 over 60 adds (the dx probe). The anchored path
    /// must keep every new node NEAR its positioned graph neighbors and
    /// the content bounds bounded.
    @Test func additiveUpdatesKeepNewNodesNearNeighborsAndBoundsBounded() async throws {
        let fixture = hubFixture(satelliteCount: 12)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = CGSize(width: 1600, height: 1000)
        await model.load()

        let boundsBefore = model.contentBounds
        var nodes = fixture.nodes
        var links = fixture.links
        let addCount = 60
        var newIDs: [String] = []

        for k in 0..<addCount {
            let id = "Activity/extra\(k)"
            newIDs.append(id)
            nodes.append((id, "Activity", "extra\(k)"))
            links.append((id, "Concept/h2", "mentions"))
            links.append((id, "Session/s\((k % 4) + 1)", "session"))
            service.graphResult = .success(makePayload(nodes: nodes, links: links))
            await model.refreshInPlace(source: "live-refresh")
            #expect(model.layoutPositions[id] != nil, "add \(k): the new node was never placed")
        }

        let boundsAfter = model.contentBounds
        print("[anchored] \(addCount) adds: bounds \(boundsBefore) → \(boundsAfter)")
        // Bounded, two signals:
        // 1. ABSOLUTE: the anchored frame breathes with genuine cluster
        //    growth but cannot ESCAPE the canvas neighborhood — the
        //    pre-P2 escape radius put new nodes beyond the farthest point
        //    and grew bounds 920 → 2146 on a comparable fixture.
        // 2. MEMBERSHIP: every new node sits near its positioned
        //    neighbors (barycenter seeding) — the escape path measured
        //    374pt to the nearest node; anchoring measures ~203.
        // (A relative bound is deliberately NOT asserted: 60 nodes
        // joining a 45-node cluster legitimately grow its bounds ~2×,
        // up to the canvas envelope — that is growth, not drift.)
        #expect(
            boundsAfter.width <= 1200 && boundsAfter.height <= 1200,
            "content bounds drifted to \(boundsAfter) — escape drift (the pre-P2 probe reached 2146)"
        )
        // Every new node sits near its positioned graph neighbors (the
        // old escape placement parked them beyond the FARTHEST node).
        var worstNeighborDistance: CGFloat = 0
        let positioned = model.layoutPositions
        for id in newIDs {
            let point = try #require(positioned[id])
            var nearest: CGFloat = .greatestFiniteMagnitude
            for link in links where link.source == id || link.target == id {
                let otherID = link.source == id ? link.target : link.source
                guard let other = positioned[otherID] else { continue }
                nearest = min(nearest, hypot(point.x - other.x, point.y - other.y))
            }
            #expect(nearest < .greatestFiniteMagnitude, "\(id) has no positioned neighbor")
            worstNeighborDistance = max(worstNeighborDistance, nearest)
        }
        print("[anchored] worst new-node → nearest-neighbor distance: \(worstNeighborDistance)")
        #expect(
            worstNeighborDistance <= 250,
            "new node parked \(worstNeighborDistance)pt from its cluster — must sit among its neighbors"
        )
    }

    // MARK: Determinism through the integrated path (pin)

    /// Same payload → same positions through the WHOLE GraphModel path
    /// (fetch → runLayout → engine), including a mixed live-update
    /// sequence (add, remove, rewire) and across server-side input order.
    @Test func integratedPathIsDeterministicAcrossPayloadOrderAndUpdateSequences() async throws {
        let fixture = hubFixture(satelliteCount: 8)
        let base = makePayload(nodes: fixture.nodes, links: fixture.links)
        // Server order is unspecified (spec §3.2): reversed nodes + reversed,
        // direction-flipped links must produce the identical picture.
        let shuffled = makePayload(
            nodes: fixture.nodes.reversed().map { $0 },
            links: fixture.links.reversed().map { ($0.source, $0.target, $0.rel) }
        )
        #expect(Set(base.nodes.map(\.id)) == Set(shuffled.nodes.map(\.id)))

        // Sequence: +2 nodes, −1 node, rewire one link.
        var step1Nodes = fixture.nodes
        var step1Links = fixture.links
        step1Nodes.append(("Activity/n1", "Activity", "n1"))
        step1Nodes.append(("Activity/n2", "Activity", "n2"))
        step1Links.append(("Activity/n1", "Concept/h2", "mentions"))
        step1Links.append(("Activity/n2", "Concept/h3", "mentions"))
        let step1 = makePayload(nodes: step1Nodes, links: step1Links)

        var step2Nodes = step1Nodes
        var step2Links = step1Links
        step2Nodes.removeAll { $0.id == "Activity/a1_0" }
        step2Links.removeAll { $0.source == "Activity/a1_0" || $0.target == "Activity/a1_0" }
        let step2 = makePayload(nodes: step2Nodes, links: step2Links)

        var step3Links = step2Links
        step3Links.removeAll { $0.source == "Activity/a1_1" || $0.target == "Activity/a1_1" }
        step3Links.append(("Activity/a1_1", "Concept/h3", "mentions")) // rewire
        let step3 = makePayload(nodes: step2Nodes, links: step3Links)

        func replay(_ initial: GraphPayload) async -> GraphModel {
            let service = StubAtlasService(graphResult: .success(initial))
            let model = GraphModel(service: { service })
            model.canvasSize = CGSize(width: 1600, height: 1000)
            await model.load()
            service.graphResult = .success(step1)
            await model.refreshInPlace(source: "live-refresh")
            service.graphResult = .success(step2)
            await model.refreshInPlace(source: "live-refresh")
            service.graphResult = .success(step3)
            await model.refreshInPlace(source: "live-refresh")
            return model
        }

        let a = await replay(base)
        let b = await replay(base)
        #expect(a.layoutPositions == b.layoutPositions, "same sequence, different picture")
        let c = await replay(shuffled)
        #expect(a.layoutPositions == c.layoutPositions, "server input order changed the integrated output")
        // And the mixed sequence left a sane, fully positioned graph.
        #expect(a.layoutPositions.count == step2Nodes.count)
        for point in a.layoutPositions.values {
            #expect(point.x.isFinite && point.y.isFinite)
        }
    }

    // MARK: Perf through the integrated refresh path (lenient, documented)

    /// NFR-1 through the GraphModel path on the realistic synthetic 1k
    /// workload: one full atlas load + a burst of anchored refreshes.
    /// Debug-configured host — deliberately LENIENT bounds (the engine
    /// gates in AtlasLayoutTests carry the tight Release-only timing);
    /// this gate exists to catch complexity regressions in the integration
    /// seam (per-update work must be a short anchored pass, not a hidden
    /// full relayout).
    @Test func graphModelRefreshPathStaysWithinTheLenientBudget() async throws {
        let service = StubAtlasService(graphResult: .success(makePayload(
            nodes: syntheticPayloadNodes(), links: syntheticPayloadLinks())))
        let model = GraphModel(service: { service })
        model.canvasSize = CGSize(width: 1600, height: 1000)

        let clock = ContinuousClock()
        func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        let loadStart = clock.now
        await model.load()
        let loadSeconds = seconds(clock.now - loadStart)
        var refreshSeconds: [Double] = []
        for k in 0..<5 {
            // Append one satellite to the synthetic payload per refresh.
            var nodeTuples: [(id: String, type: String, label: String)] =
                syntheticPayloadNodes()
            var linkTuples: [(source: String, target: String, rel: String)] =
                syntheticPayloadLinks()
            let extraID = "Activity/burst\(k)"
            nodeTuples.append((extraID, "Activity", extraID))
            linkTuples.append((extraID, "Concept/c\(k)", "mentions"))
            service.graphResult = .success(makePayload(nodes: nodeTuples, links: linkTuples))
            let start = clock.now
            await model.refreshInPlace(source: "live-refresh")
            refreshSeconds.append(seconds(clock.now - start))
        }
        print("[perf] integrated 1k: load \(String(format: "%.2f", loadSeconds))s, refreshes \(refreshSeconds.map { String(format: "%.2f", $0) })")
        // CONTENTION-IMMUNE budgets: absolute wall-clock gates flake under
        // full-suite parallel load (measured: the same load runs 1.6s
        // isolated, 15s contended — the documented synthetic1k timing-flake
        // discipline). The honest regression signal is RELATIVE: an
        // anchored refresh must be much cheaper than the initial full
        // atlas run. A full-relayout-per-refresh regression (the failure
        // mode this gate exists for) makes refresh ≈ load at ANY
        // contention level, so 0.5× catches it deterministically; the
        // absolute ceilings are sanity only.
        #expect(loadSeconds < 45, "full atlas load took \(loadSeconds)s (sanity ceiling)")
        #expect(
            refreshSeconds.allSatisfy { $0 < 15 },
            "an anchored refresh took \(refreshSeconds)s — sanity ceiling"
        )
        #expect(
            refreshSeconds.allSatisfy { $0 < 0.5 * loadSeconds },
            "an anchored refresh must be a short pass, not a full relayout (refreshes \(refreshSeconds.map { String(format: "%.2f", $0) }) vs load \(String(format: "%.2f", loadSeconds))s)"
        )
    }
}

// MARK: - Engine-level anchored refinement gates

/// The `AtlasLayout.refine` contract (the P2 anchored-increment engine):
/// survivors held by anchor springs within bounded slack, new nodes
/// seeded at their neighbors' barycenter, Crnovrsanin-style local slack
/// when a new node bridges distant components, canvas continuity via the
/// caller-supplied normalization (no refit), determinism throughout.
@Suite("AtlasRefinement (engine)")
struct AtlasRefinementEngineTests {
    /// Two disconnected hub-stars (5 satellites each) — the bridge case:
    /// the added node links hub A and hub B across the gap.
    private static func twoStars() -> (ids: [String], edges: [LayoutEdge]) {
        var ids = ["Concept/hubA", "Concept/hubB"]
        var edges: [LayoutEdge] = []
        for hub in ["hubA", "hubB"] {
            for k in 0..<5 {
                let satellite = "Activity/\(hub)s\(k)"
                ids.append(satellite)
                edges.append(LayoutEdge(source: satellite, target: "Concept/\(hub)", kind: "mentions"))
            }
        }
        return (ids, edges)
    }

    @Test func refineHoldsSurvivorsAndSeedsNewNodesAmongNeighbors() {
        let base = Self.twoStars()
        // v2: drop one satellite of hub A, add two nodes that attach to
        // existing positioned nodes.
        var ids = base.ids.filter { $0 != "Activity/hubAs0" }
        var edges = base.edges.filter { $0.source != "Activity/hubAs0" && $0.target != "Activity/hubAs0" }
        ids.append("Activity/new1")
        ids.append("Activity/new2")
        edges.append(LayoutEdge(source: "Activity/new1", target: "Concept/hubB", kind: "mentions"))
        edges.append(LayoutEdge(source: "Activity/new2", target: "Activity/hubAs1", kind: "mentions"))
        edges.append(LayoutEdge(source: "Activity/new2", target: "Concept/hubA", kind: "mentions"))

        let full = AtlasLayout().compute(ids: base.ids, edges: base.edges)
        var anchors = full.workingPositions
        anchors["Activity/hubAs0"] = nil

        let refined = AtlasLayout().refine(ids: ids, edges: edges, anchors: anchors, normalization: full.normalization)
        #expect(refined.positions.count == ids.count)

        // Survivors hold (canvas space, comparable via the shared frame):
        // bounded slack, not a re-fit.
        var maxShift: Double = 0
        for (id, before) in full.positions where refined.positions[id] != nil {
            let after = refined.positions[id]!
            maxShift = max(maxShift, hypot(after.x - before.x, after.y - before.y))
        }
        // New nodes sit near their positioned neighbors (barycenter seed
        // + bounded settle — never an escape radius).
        func nearestNeighborDistance(_ id: String) -> Double {
            let point = refined.positions[id]!
            var nearest = Double.greatestFiniteMagnitude
            for edge in edges where edge.source == id || edge.target == id {
                let other = edge.source == id ? edge.target : edge.source
                guard let otherPoint = refined.positions[other] else { continue }
                nearest = min(nearest, hypot(point.x - otherPoint.x, point.y - otherPoint.y))
            }
            return nearest
        }
        let new1 = nearestNeighborDistance("Activity/new1")
        let new2 = nearestNeighborDistance("Activity/new2")
        print("[refine] maxSurvivorShift=\(maxShift) new1→neighbors=\(new1) new2→neighbors=\(new2) iterations=\(refined.iterationsRun)")
        #expect(maxShift <= 150, "survivors must hold (max shift \(maxShift))")
        #expect(new1 <= 200, "new1 parked \(new1) from its neighbor")
        #expect(new2 <= 200, "new2 parked \(new2) from its neighbors")

        // Determinism: the same refinement is byte-identical, and input
        // order/direction never matters.
        let again = AtlasLayout().refine(ids: ids, edges: edges, anchors: anchors, normalization: full.normalization)
        #expect(refined.positions == again.positions)
        #expect(refined.workingPositions == again.workingPositions)
        #expect(refined.iterationsRun == again.iterationsRun)
        let shuffled = AtlasLayout().refine(
            ids: ids.reversed(),
            edges: edges.reversed().map { LayoutEdge(source: $0.target, target: $0.source, kind: $0.kind) },
            anchors: anchors,
            normalization: full.normalization)
        #expect(refined.positions == shuffled.positions)
    }

    @Test func bridgeNodeGetsHighEnergyLocalSlack() {
        // The bridge node links hub A and hub B across the gap between the
        // two stars. Pure position inheritance freezes the components in
        // place and parks the bridge on a long-edge ridge (the known
        // failure of pure anchoring — Crnovrsanin et al. 2017, Fig 1).
        // The refinement's disturbance set (bridge ∪ 1-hop, reduced anchor
        // stiffness, ×4 displacement cap) gives the merged region room to
        // RELAX toward the bridge — a bounded settle, not a component
        // merge (the mental map holds; the full engine remains one ⌘R
        // away). Gates: the bridge lands BETWEEN its components; the span
        // never grows; the slack is wired (its value changes the outcome).
        let base = Self.twoStars()
        var ids = base.ids + ["Activity/bridge"]
        var edges = base.edges
        edges.append(LayoutEdge(source: "Activity/bridge", target: "Concept/hubA", kind: "mentions"))
        edges.append(LayoutEdge(source: "Activity/bridge", target: "Concept/hubB", kind: "mentions"))

        let full = AtlasLayout().compute(ids: base.ids, edges: base.edges)
        let refined = AtlasLayout().refine(
            ids: ids, edges: edges, anchors: full.workingPositions, normalization: full.normalization)

        let hubA0 = full.positions["Concept/hubA"]!
        let hubB0 = full.positions["Concept/hubB"]!
        let hubA1 = refined.positions["Concept/hubA"]!
        let hubB1 = refined.positions["Concept/hubB"]!
        let spanBefore = hypot(hubA0.x - hubB0.x, hubA0.y - hubB0.y)
        let spanAfter = hypot(hubA1.x - hubB1.x, hubA1.y - hubB1.y)
        // The bridge lands between its neighbors — reachable from both.
        let bridge = refined.positions["Activity/bridge"]!
        let bridgeToA = hypot(bridge.x - hubA1.x, bridge.y - hubA1.y)
        let bridgeToB = hypot(bridge.x - hubB1.x, bridge.y - hubB1.y)
        print("[refine] bridge: hub span \(spanBefore) → \(spanAfter); bridge→A \(bridgeToA), bridge→B \(bridgeToB)")
        #expect(spanAfter <= spanBefore, "the merged region must relax toward the bridge, never spread (\(spanBefore) → \(spanAfter))")
        #expect(bridgeToA <= spanAfter * 0.75 && bridgeToB <= spanAfter * 0.75,
                "bridge must sit between its neighbors (A \(bridgeToA), B \(bridgeToB), span \(spanAfter))")
        // Far nodes (satellites not adjacent to the bridge) hold still.
        var worstControlShift: Double = 0
        for k in 1..<5 {
            let id = "Activity/hubAs\(k)"
            let before = full.positions[id]!
            let after = refined.positions[id]!
            worstControlShift = max(worstControlShift, hypot(after.x - before.x, after.y - before.y))
        }
        print("[refine] worst control-satellite shift: \(worstControlShift)")
        #expect(worstControlShift <= 100, "control nodes must hold (\(worstControlShift))")
        // The slack is WIRED: with full anchor stiffness on the disturbance
        // set (bridgeSlackFraction 1) the outcome differs — determinism
        // makes exact comparison the honest wiring probe.
        let noSlack = AtlasLayout().refine(
            ids: ids, edges: edges, anchors: full.workingPositions,
            bridgeSlackFraction: 1, normalization: full.normalization)
        #expect(noSlack.positions != refined.positions, "bridge slack must materially participate in the refinement")
        #expect(noSlack.positions == noSlack.positions) // (determinism sanity)
        let again = AtlasLayout().refine(
            ids: ids, edges: edges, anchors: full.workingPositions, normalization: full.normalization)
        #expect(again.positions == refined.positions)
    }
}

// MARK: - Review fix-forward pins (wholesale fill×fit hole + routing)

/// The review's two missing pins, both mutation-verified:
/// (i) the ungrouped ATLAS path's canvas-aspect awareness was only
///     incidentally covered (reverting any aspect handling in the atlas
///     path passed every existing gate 10/10) — pinned here by the
///     aspect-adjusted output rect, tied to the fill-safety guard;
/// (ii) the ROUTING of live additions to the anchored refinement had no
///     gate with teeth (the legacy compass/escape placement does not drift
///     on the atlas engine, so the 60-add geometry gate passed under a
///     routing revert) — pinned here by the refinement's own observable
///     footprint (short-pass iteration count + non-frozen survivors).
@MainActor
@Suite("Atlas review pins (fix-forward)")
struct AtlasReviewPinTests {
    /// The aspect-pin fixture: a 42-node star (one concept hub + 41
    /// activity satellites). Its atlas embedding is radially balanced
    /// (bbox aspect ≈ 1.24 < the 1.6 canvas), so the no-distortion fit
    /// binds the SHORT axis — the one shape whose published bounds
    /// observably change when the canvas-aspect-aware fit is lost.
    private static func starFixture(
        prefix: String
    ) -> (nodes: [(id: String, type: String, label: String)], links: [(source: String, target: String, rel: String)]) {
        var nodes: [(id: String, type: String, label: String)] = [("Concept/\(prefix)_hub", "Concept", "\(prefix)_hub")]
        var links: [(source: String, target: String, rel: String)] = []
        for i in 0..<41 {
            let satellite = "Activity/\(prefix)_s\(i)"
            nodes.append((satellite, "Activity", "\(prefix)_s\(i)"))
            links.append((satellite, "Concept/\(prefix)_hub", "mentions"))
        }
        return (nodes, links)
    }

    /// PIN (i), part A — canvas-aspect-aware geometry: a full atlas run on
    /// a 1600×1000 canvas must fit its output into the ASPECT-ADJUSTED rect
    /// inside the shared [40, 960]² canvas (usable 920, short axis
    /// 920/1.6 = 575) — the no-distortion fit's canvas-aspect-aware form.
    /// The star fixture binds the short axis (its output is ~711×575), so
    /// reverting the atlas path's aspect handling (a square 920×920 fit)
    /// publishes a ~742pt-tall bbox and FAILS. (On HEAD this passed only
    /// incidentally — reverting the aspect handling passed every
    /// pre-fix-forward gate 10/10, the review's false-claim finding.)
    ///
    /// PIN (i), part B — the fill-safety invariant on a NORMAL-shape
    /// fixture (the parent's guidance): after a full atlas run, every
    /// ungrouped fill (⇧⌘F refit) + ⌘0 cycle must keep the published
    /// bounds FIT-ACHIEVABLE — ⌘0 can always show the whole graph. On a
    /// radially balanced hub graph the atlas bbox carries the CONTENT's
    /// aspect (~1), so the uniform cover-fill overshoots the short axis
    /// 1.6× per cycle and compounds (scale ×0.625/cycle, crossing the
    /// floor at ~cycle 7) until the fit-achievable guard caps the fill.
    @Test func atlasOutputCarriesTheCanvasAspectAndFillsKeepFitAchievable() async throws {
        let canvas = CGSize(width: 1600, height: 1000)

        // A: aspect-aware geometry on the short-axis-binding star fixture.
        let star = Self.starFixture(prefix: "star")
        let chainService = StubAtlasService(graphResult: .success(makePayload(nodes: star.nodes, links: star.links)))
        let chainModel = GraphModel(service: { chainService })
        chainModel.canvasSize = canvas
        await chainModel.load()
        let chainBounds = chainModel.contentBounds
        print("[aspect] star fixture atlas bounds: \(Int(chainBounds.width))x\(Int(chainBounds.height))")
        #expect(
            chainBounds.width <= 921 && chainBounds.height <= 576,
            "the ungrouped atlas output must fit the canvas-aspect rect (920x575 on a 1600x1000 canvas) — bounds \(Int(chainBounds.width))x\(Int(chainBounds.height)) mean the aspect-aware fit was lost"
        )

        // B: fill-safety on the normal-shape hub fixture.
        let fixture = hubFixture(satelliteCount: 12)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = canvas
        await model.load()
        model.fitToView()
        for cycle in 1...10 {
            model.refitDistribution() // ⇧⌘F: the ungrouped fill at the current zoom
            model.fitToView() // the user presses ⌘0 when the fill crops content
            let bounds = model.contentBounds
            let required = min(
                (canvas.width - 2 * GraphViewport.fitPadding) / bounds.width,
                (canvas.height - 2 * GraphViewport.fitPadding) / bounds.height
            )
            print("[fill-safety] cycle=\(cycle) bounds=\(Int(bounds.width))x\(Int(bounds.height)) required=\(String(format: "%.4f", required))")
            #expect(
                required >= GraphViewport.minimumScale,
                "cycle \(cycle): fit now requires scale \(String(format: "%.4f", required)) < floor \(GraphViewport.minimumScale) — the fill broke ⌘0 (bounds \(Int(bounds.width))x\(Int(bounds.height)))"
            )
            let visible = CGRect(
                x: model.viewport.toGraph(.zero).x,
                y: model.viewport.toGraph(.zero).y,
                width: canvas.width / model.viewport.scale,
                height: canvas.height / model.viewport.scale
            )
            #expect(
                visible.contains(bounds.insetBy(dx: -1, dy: -1)),
                "cycle \(cycle): after ⌘0 the content bounds \(bounds) exceed the visible rect \(visible)"
            )
        }
    }

    /// PIN (ii) — the ROUTING of a live single add: on the ungrouped atlas
    /// path an addition must run the ANCHORED REFINEMENT, not the legacy
    /// compass/escape placement. The routing is pinned by the
    /// refinement's observable footprint on the single-add path:
    /// - `layoutIterationsRun` is the refinement's SHORT pass (bounded,
    ///   and different from the full run's count) — the legacy placement
    ///   never touches it, and a full relayout reports the full budget;
    /// - the survivors are HELD but not FROZEN — the refinement's anchor
    ///   springs let them settle within slack (max shift > 0), while the
    ///   legacy placement copies every existing CGPoint byte-for-byte.
    /// Mutation-verified: routing additions to the legacy placement
    /// (dropping the anchored branch) makes both assertions FAIL.
    @Test func singleAddRunsTheAnchoredRefinementNotTheLegacyPlacement() async throws {
        let fixture = hubFixture(satelliteCount: 12)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        let model = GraphModel(service: { service })
        model.canvasSize = CGSize(width: 1600, height: 1000)
        await model.load()

        let positionsBefore = model.layoutPositions
        let iterationsAfterFullRun = model.layoutIterationsRun
        print("[routing] full-run iterations on load: \(iterationsAfterFullRun)")

        var withProbe = fixture
        withProbe.nodes.append(("Activity/probe", "Activity", "probe"))
        withProbe.links.append(("Activity/probe", "Concept/h2", "mentions"))
        service.graphResult = .success(makePayload(nodes: withProbe.nodes, links: withProbe.links))
        await model.refreshInPlace(source: "live-refresh")

        // The new node is placed among its neighbors (both paths must do
        // this — it is the shared floor).
        let probe = try #require(model.layoutPositions["Activity/probe"], "the new node was never placed")
        let hub = try #require(model.layoutPositions["Concept/h2"])
        #expect(
            hypot(probe.x - hub.x, probe.y - hub.y) <= 250,
            "the new node must settle near its neighbor (\(hypot(probe.x - hub.x, probe.y - hub.y))pt)"
        )
        // ROUTING teeth 1: the short refinement pass ran. The legacy
        // placement leaves the FULL run's iteration count in place; the
        // anchored refinement replaces it with its own short budget.
        print("[routing] single add: iterations=\(model.layoutIterationsRun) (full run was \(iterationsAfterFullRun))")
        #expect(
            model.layoutIterationsRun >= 1 && model.layoutIterationsRun <= 45,
            "a single add ran \(model.layoutIterationsRun) iterations — the anchored refinement is a short pass (10–30); the count is the full run's \(iterationsAfterFullRun) only if the add was routed to the legacy placement or a full relayout"
        )
        #expect(
            model.layoutIterationsRun != iterationsAfterFullRun,
            "the iteration count did not change — nothing ran (the legacy placement never touches it)"
        )
        // ROUTING teeth 2: survivors HELD but not FROZEN. The legacy
        // placement copies every existing CGPoint exactly (max shift 0);
        // the refinement's anchor springs let the neighborhood settle.
        var maxShift: CGFloat = 0
        for (id, before) in positionsBefore {
            let after = try #require(model.layoutPositions[id], "survivor vanished: \(id)")
            maxShift = max(maxShift, hypot(after.x - before.x, after.y - before.y))
        }
        print("[routing] single add: maxSurvivorShift=\(maxShift)")
        #expect(
            maxShift > 0,
            "every survivor is byte-identical — nothing refined; the legacy compass/escape placement freezes the picture instead of running the anchored refinement"
        )
        #expect(
            maxShift <= 150,
            "survivor moved \(maxShift)pt — the refinement must hold the picture (a full relayout re-initializes from PivotMDS)"
        )
    }
}

// MARK: - Engine selection (setting seam + persistence)

@MainActor
@Suite("Layout engine selection")
struct LayoutEngineSelectionTests {
    @Test func unknownEngineIDCoercesToTheDefault() async {
        let service = StubAtlasService(graphResult: .success(makePayload(
            nodes: [("Concept/c1", "Concept", "c1")], links: [])))
        let model = GraphModel(service: { service }, layoutEngineID: "hyperion")
        #expect(model.layoutEngineID == "atlas", "unknown engine must coerce to the default")
        await model.load()
        #expect(model.layoutPositions["Concept/c1"] != nil)
    }

    @Test func frGridSelectionReproducesTheLegacyFROutput() async {
        let fixture = hubFixture(satelliteCount: 6)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        let model = GraphModel(service: { service }, layoutEngineID: "frGrid")
        await model.load()
        // The legacy ungrouped path, byte for byte: ForceLayout seed 0,
        // square aspect (no canvas in tests) — the pre-P2 default.
        let legacy = ForceLayout(
            nodes: fixture.nodes.map { ForceLayout.LayoutNode(id: $0.id) },
            links: fixture.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        ).compute().positions
        #expect(model.layoutPositions == legacy)
    }

    @Test func setLayoutEngineCoercesPersistsAndRelayouts() async {
        let fixture = hubFixture(satelliteCount: 6)
        let service = StubAtlasService(graphResult: .success(makePayload(nodes: fixture.nodes, links: fixture.links)))
        var persisted: [String] = []
        let model = GraphModel(service: { service }, persistLayoutEngine: { persisted.append($0) })
        await model.load()
        let atlasPositions = model.layoutPositions
        #expect(!atlasPositions.isEmpty)

        await model.setLayoutEngine("frGrid")
        #expect(persisted == ["frGrid"])
        #expect(model.layoutEngineID == "frGrid")
        #expect(model.layoutPositions != atlasPositions, "engine switch must relayout")

        // Unknown id: coerced to the default and persisted as the coerced
        // value — never the junk token.
        await model.setLayoutEngine("hyperion")
        #expect(model.layoutEngineID == "atlas")
        #expect(persisted == ["frGrid", "atlas"])
    }

    @Test func engineSettingPersistsWithCoercionThroughAppConfig() {
        let suiteName = "AtlasIncrementalTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Nothing stored → the default engine.
        #expect(AppConfig(defaults: defaults).layoutEngine == "atlas")
        // A known engine round-trips through persistence.
        defaults.set("frGrid", forKey: "graph.layoutEngine")
        #expect(AppConfig(defaults: defaults).layoutEngine == "frGrid")
        // An unknown stored value coerces to the default (forward-compat
        // with future engines — the DistributionMethod pattern).
        defaults.set("hyperion", forKey: "graph.layoutEngine")
        #expect(AppConfig(defaults: defaults).layoutEngine == "atlas")

        let config = AppConfig(defaults: defaults)
        config.layoutEngine = "frGrid"
        #expect(defaults.string(forKey: "graph.layoutEngine") == "frGrid")
    }
}

