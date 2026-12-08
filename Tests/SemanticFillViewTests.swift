import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// THE SEMANTIC FILL-VIEW BUG (user report 2026-12-03, verbatim): "fitting
/// the graph to the current view isn't working right. in semantic clustering,
/// for instance, there are a few nodes closely grouped in the middle and the
/// rest are outside the viewport."
///
/// CONVICTED MECHANISM (the evidence pass): the fill transform itself is
/// correct — `setGrouping(.semantic)` fills, the `grouping_epoch` line carries
/// `src=grouping` with `fill_scale`, the mapped bbox EQUALS the visible rect,
/// and the viewport is never touched. What breaks is the ARRANGEMENT's SHAPE:
/// the band math lays out on a SQUARE canvas, and `fillVisibleViewport`
/// scales UNIFORMLY to COVER the visible rect — so on any non-square view
/// the overflowing axis always crops (~36% of the vertical extent on a
/// 1.56:1 canvas). The live semantic universe makes the crop land catastro-
/// phically: `/cluster` yields ONE giant cluster (264 of 369 nodes) + 105
/// singleton clusters, so the display set is ONE super-node + 105 indivi-
/// duals — the count-sized class-0 disc pinches the graph's 72% mass into
/// "a few nodes closely grouped in the middle" while the 105-node singleton
/// band sprawls across the whole outer annulus, its polar caps cropping
/// past the viewport ("the rest are outside the viewport"). Measured on the
/// live payload at 1400×900: 33 of 106 display nodes rendered OUTSIDE the
/// visible rect.
///
/// THE FIX (aspect-native arrangement — see GroupedArrangement's ASPECT-
/// NATIVE OUTPUT): the band math runs in the normalized square disc, then
/// maps anisotropically onto the visible rect's aspect, so the uniform
/// cover-fill lands the WHOLE cloud inside the view. The fill-view
/// invariants stand: no auto-fit, viewport untouched, deterministic.
///
/// The universe builder here reproduces the LIVE SHAPE deterministically
/// (one giant cluster holding ~70% of the nodes + singleton clusters for
/// the rest — the live DB at k=5: 1 cluster of 264 + 105 of 1) without
/// embedding the user's data.
@MainActor
@Suite("Semantic fill-view (aspect-native arrangement)")
struct SemanticFillViewTests {
    // MARK: - The live-shape universe (deterministic)

    /// One giant cluster (70% of the nodes, densely interlinked) + every
    /// other node its own singleton cluster; singletons link to giant
    /// members (class 1) or only to other singletons (class 2) — the live
    /// `/cluster` shape: ONE super-node + a periphery of individuals.
    private struct LiveShapeUniverse {
        let payload: GraphPayload
        let cluster: ClusterResponse

        init(nodeCount: Int = 160, giantShare: Double = 0.7) {
            let types: [NodeType] = [.activity, .knowledge, .concept, .session, .project, .actor]
            var nodes: [[String: String]] = []
            var links: [[String: String]] = []
            func id(_ i: Int) -> String {
                "\(types[i % types.count].rawValue)/n\(i)"
            }
            for i in 0..<nodeCount {
                nodes.append(["id": id(i), "type": types[i % types.count].rawValue, "label": "node \(i)"])
            }
            let giantCount = Int(Double(nodeCount) * giantShare)
            // The giant cluster: dense internal links (every member to 5
            // others — the big blob's in-cluster edges, which fold away).
            for i in 0..<giantCount {
                for step in [1, 5] {
                    let j = (i + step) % giantCount
                    if i != j {
                        links.append(["source": id(i), "target": id(j), "rel": "related_to"])
                    }
                }
            }
            // Singletons: even ones link to a giant member (direct satellites
            // — class 1); odd ones only to the previous singleton (class 2,
            // reachable only through the periphery).
            for i in giantCount..<nodeCount {
                if i % 2 == 0 {
                    links.append(["source": id(i), "target": id(i % giantCount), "rel": "mentions"])
                } else if i > giantCount {
                    links.append(["source": id(i), "target": id(i - 1), "rel": "about"])
                }
            }
            var assignments: [String: String] = [:]
            for i in 0..<giantCount { assignments[id(i)] = "giant" }
            for i in giantCount..<nodeCount { assignments[id(i)] = "s\(i)" }
            var clusterJSON: [String: Any] = [
                "assignments": assignments,
                "k": 5,
                "generated_at": "2026-12-03T12:00:00Z",
                "counts": [
                    "nodes": nodeCount,
                    "clusters": nodeCount - giantCount + 1,
                    "k": 5,
                ],
            ]
            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            payload = try! decoder.decode(
                GraphPayload.self,
                from: encoder.encode(["nodes": nodes, "links": links])
            )
            cluster = try! decoder.decode(
                ClusterResponse.self,
                from: JSONSerialization.data(withJSONObject: clusterJSON)
            )
        }
    }

    @MainActor
    private final class StubService: AglogServicing {
        let universe: LiveShapeUniverse
        init(universe: LiveShapeUniverse) { self.universe = universe }
        func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { universe.payload }
        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: await rawDocument(id: id, ref: ref))
        }
        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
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

        func cluster(k: Int?) async throws -> ClusterResponse { universe.cluster }
        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
        }
    }

    /// A loaded model on the live-shape universe with a canvas attached.
    private func loadedModel(
        universe: LiveShapeUniverse,
        canvas: CGSize = CGSize(width: 1400, height: 900)
    ) async -> GraphModel {
        let service = StubService(universe: universe)
        let model = GraphModel(service: { service })
        await model.load()
        model.canvasSize = canvas
        return model
    }

    /// The visible rect in GRAPH space at the model's current viewport.
    private func visibleRect(_ model: GraphModel) -> CGRect {
        let origin = model.viewport.toGraph(.zero)
        let size = model.canvasSize ?? .zero
        return CGRect(
            x: origin.x, y: origin.y,
            width: size.width / model.viewport.scale,
            height: size.height / model.viewport.scale
        )
    }

    // MARK: - THE SYMPTOM, REPRODUCED AND FIXED (RED → GREEN)

    @Test func semanticEpochLandsTheWholeCloudInsideTheView() async throws {
        // THE user report, quantified: at the default viewport on a 1.56:1
        // canvas, the semantic epoch's arrangement must put the display
        // set INSIDE the visible rect (the pre-aspect square arrangement
        // cropped 33 of 106 live-shape nodes past the vertical edges —
        // "the rest are outside the viewport").
        let universe = LiveShapeUniverse()
        let model = await loadedModel(universe: universe)
        await model.setGrouping(.semantic)

        let visible = visibleRect(model)
        var inside = 0
        var positioned = 0
        for node in model.displayNodes {
            guard let p = model.position(of: node.id) else { continue }
            positioned += 1
            if visible.contains(p) { inside += 1 }
        }
        // THE gate: the arrangement's aspect-native output means the
        // cover-fill's crop is bounded by the TIGHT-BBOX JITTER (no node
        // sits exactly on the ellipse's extreme — a few points of rim, and
        // the nodes within it), not by the aspect mismatch. Pre-fix on the
        // live payload this was 31% of the display set outside the view
        // (33 of 106); the gate leaves 10% for the jitter sliver.
        print("[sfill] inside=\(inside)/\(positioned) display=\(model.displayNodes.count) visible=\(visible) bounds=\(model.contentBounds)")
        #expect(
            Double(inside) >= 0.90 * Double(positioned),
            "semantic epoch left \(positioned - inside) of \(positioned) display nodes outside the visible rect"
        )
    }

    @Test func semanticEpochFillsTheViewAtTheCurrentZoomAndNeverMovesTheViewport() async throws {
        // The FILL-VIEW invariants on the live shape, at a user viewport
        // (zoomed + panned): the content's mapped bbox covers BOTH axes of
        // the visible rect (the mass fills the view) and the viewport VALUE
        // is untouched (no auto-fit). Plus the mechanism pin: the mapped
        // content bbox now CARRIES the visible rect's aspect (pre-aspect it
        // stayed square — 1400×1452 on a 1400×900 view — which is why the
        // cover-scale cropped).
        let universe = LiveShapeUniverse()
        let model = await loadedModel(universe: universe)
        model.setZoomScale(1.4)
        model.pan(by: CGSize(width: 220, height: -140))
        let viewportBefore = model.viewport

        await model.setGrouping(.semantic)

        #expect(model.viewport == viewportBefore, "a semantic epoch must never mutate the viewport")
        let visible = visibleRect(model)
        let bounds = model.contentBounds
        #expect(bounds.width * model.viewport.scale >= visible.width * model.viewport.scale - 0.5)
        #expect(bounds.height * model.viewport.scale >= visible.height * model.viewport.scale - 0.5)
        // THE mechanism pin: the content bbox's aspect ≈ the canvas aspect
        // (the aspect-native arrangement) — the cover-scale's two ratios
        // match, so nothing crops.
        let canvasAspect = Double(visible.width / visible.height)
        let contentAspect = Double(bounds.width / bounds.height)
        #expect(
            abs(contentAspect - canvasAspect) / canvasAspect < 0.12,
            "content aspect \(contentAspect) must match the visible rect's \(canvasAspect)"
        )
    }

    @Test func semanticFillIsDeterministicOnTheLiveShape() async throws {
        // The aspect ride-through must stay deterministic: identical
        // universe + canvas + viewport ⇒ identical positions.
        let universe = LiveShapeUniverse()
        let a = await loadedModel(universe: universe)
        let b = await loadedModel(universe: universe)
        a.setZoomScale(1.2)
        b.setZoomScale(1.2)
        await a.setGrouping(.semantic)
        await b.setGrouping(.semantic)
        #expect(a.displayNodes.count == b.displayNodes.count)
        for node in a.displayNodes {
            #expect(a.position(of: node.id) == b.position(of: node.id), "position drift: \(node.id)")
        }
    }

    @Test func semanticEpochTraceRecordsTheAspect() async throws {
        try await TraceTestSupport.withIsolatedTrace {
            // The user's re-check grep: the grouping_epoch line carries the
            // aspect the arrangement used (auditable end to end).
            let universe = LiveShapeUniverse()
            let model = await loadedModel(universe: universe)
            let startMarker = "sfill_start_\(UUID().uuidString.prefix(8))"
            let endMarker = "sfill_end_\(UUID().uuidString.prefix(8))"
            AglogTrace.event(startMarker)
            await model.setGrouping(.semantic)
            AglogTrace.event(endMarker)

            let lines = TraceTestSupport.lines()
            let start = try #require(lines.firstIndex { $0.contains(startMarker) })
            let end = try #require(lines.firstIndex { $0.contains(endMarker) })
            let epochLine = try #require(lines[start...end].last { $0.contains("ev=grouping_epoch") })
            #expect(epochLine.contains("mode=Semantic"))
            #expect(epochLine.contains("src=grouping"))
            #expect(epochLine.contains("aspect="), "the epoch line must record the aspect: \(epochLine)")
        }
    }

    // MARK: - The pure arrangement math (aspect-native mapping)

    private func densityFixture() throws -> (positions: [String: CGPoint], classes: [String: Int], links: [(source: String, target: String)]) {
        let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
        var state = AggregationState(mode: .none)
        state.setMode(.semantic, assignments: DensityMatchedGraph.semanticAssignments())
        let agg = GraphAggregation.build(nodes: nodes, links: links, state: state)
        let ids = agg.individualIDs + agg.groups.map(\.id)
        let layout = ForceLayout(
            nodes: ids.map(ForceLayout.LayoutNode.init(id:)),
            links: agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        )
        let positions = layout.compute().positions
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .semantic
        )
        let resolved = GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups)
        return (positions, classes, resolved)
    }

    @Test func aspectOneIsByteIdenticalToTheSquarePass() throws {
        // Default-compatibility: the pure gates' square-canvas calls are
        // unchanged — `aspect: 1` (the default) is the pre-aspect pass.
        let fixture = try densityFixture()
        let square = GroupedArrangement.arrange(
            positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0
        )
        let explicit = GroupedArrangement.arrange(
            positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0, aspect: 1
        )
        #expect(square == explicit)
    }

    @Test func aspectMatchedArrangementCarriesTheVisibleRectAspect() throws {
        let fixture = try densityFixture()
        for aspect in [1.56, 1.25, 0.8] {
            let arranged = GroupedArrangement.arrange(
                positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0, aspect: aspect
            )
            var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
            var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
            for (_, p) in arranged {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let mapped = Double((maxX - minX) / (maxY - minY))
            #expect(
                abs(mapped - aspect) / aspect < 0.12,
                "aspect \(aspect): mapped bbox aspect \(mapped) must match"
            )
            // Band ordering survives the anisotropic map: every class-0
            // node stays inside every class-2 node's NORMALIZED radius
            // (the band clamps ran in the normalized disc; the map is
            // monotone per axis — order holds when measured normalized).
            let center = CGPoint(x: 500, y: 500)
            func normalizedRadius(_ p: CGPoint) -> Double {
                let sx = aspect >= 1 ? aspect : 1.0
                let sy = aspect >= 1 ? 1.0 : 1 / aspect
                return hypot(Double(p.x - center.x) / sx, Double(p.y - center.y) / sy)
            }
            let c0 = arranged.filter { fixture.classes[$0.key] == 0 }.map { normalizedRadius($0.value) }
            let c2 = arranged.filter { fixture.classes[$0.key] == 2 }.map { normalizedRadius($0.value) }
            if !c0.isEmpty, !c2.isEmpty {
                #expect(c0.max()! < c2.min()!, "aspect \(aspect): class 0 must contract inside class 2")
            }
        }
    }

    @Test func aspectMatchedArrangementIsDeterministic() throws {
        let fixture = try densityFixture()
        let a = GroupedArrangement.arrange(
            positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0, aspect: 1.56
        )
        let b = GroupedArrangement.arrange(
            positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0, aspect: 1.56
        )
        #expect(a == b, "identical aspect input ⇒ byte-identical output")
        // Link order must not matter (canonical iteration — same as square).
        let shuffled = GroupedArrangement.arrange(
            positions: fixture.positions, classes: fixture.classes, links: fixture.links.reversed(), seed: 0, aspect: 1.56
        )
        #expect(shuffled == a, "link order must not change the aspect arrangement")
    }

    @Test func aspectNeverShrinksSeparationBelowTheSquareFloor() throws {
        // Both stretch factors are ≥ 1 (the larger axis stretches, the other
        // stays): no pairwise distance can shrink, so the 24pt readability
        // gate holds for every aspect. Measured, not assumed.
        let fixture = try densityFixture()
        for aspect in [1.56, 0.8] {
            let arranged = GroupedArrangement.arrange(
                positions: fixture.positions, classes: fixture.classes, links: fixture.links, seed: 0, aspect: aspect
            )
            let separation = ReadabilityMetrics.minimumSeparation(positions: arranged)
            #expect(separation >= 24, "aspect \(aspect): separation \(separation)pt < 24pt gate")
        }
    }
}
