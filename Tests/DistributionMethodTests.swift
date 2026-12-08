import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.11 (plan Task 21 Step 2e, USER-DIRECTED 2026-12-03): the distribution
/// method selector — Strict Bands (the topology-aware arrangement, shipped
/// default) / Force Only (the raw force layout, cover-scaled) / Auto (the
/// crossing-pressure heuristic picks per payload) — plus the Refit
/// Distribution command (⇧⌘F: the fill transform re-applied at the CURRENT
/// zoom and pan as an explicit user action).
///
/// Gates here:
/// - AUTO HONESTY: the heuristic is the regression gate's own metric
///   (`ReadabilityMetrics.edgeNodeCrossings`) run on both candidates over
///   the ACTUAL payload — lower wins, ties resolve to the shipped default,
///   and the result is trace-auditable (`dist=`/`pick=` on grouping_epoch);
/// - DETERMINISM: the method choice is a pure function of the payload —
///   identical payloads resolve identically;
/// - FILL-VIEW INVARIANTS hold for EVERY method: viewport untouched,
///   visible rect covered at the current zoom, no auto-fit on change;
/// - REFIT: re-covers the visible rect at the CURRENT zoom/pan without
///   touching the viewport, and traces `src=control-refit` (the automatic
///   path keeps `src=grouping` — the sibling-path detector stays honest);
/// - PERSISTENCE: the choice round-trips through AppConfig's defaults.
@MainActor
@Suite("Distribution method (selector, auto heuristic, refit — M2.11)")
struct DistributionMethodTests {
    /// The drawn node radius at scale 1 — the crossing-pressure stick (the
    /// regression gate's own metric radius).
    static let crossingRadius: Double = GraphViewport.baseNodeRadius

    // MARK: - Fixtures / helpers

    /// The density-matched graph grouped by project: the aggregation, the
    /// FORCE-ONLY candidate positions, the STRICT-BANDS candidate positions,
    /// the classification, and the member-resolved links. Deterministic
    /// (seed 0, id-canonical orders) — the pinned crossing pressures from
    /// GroupedArrangementTests (RED 293 → GREEN 242) reproduce exactly.
    private func densityProjectFixture() throws -> (
        agg: GraphAggregation,
        force: [String: CGPoint],
        strict: [String: CGPoint],
        classes: [String: Int],
        resolvedLinks: [(source: String, target: String)]
    ) {
        let (nodes, wireLinks) = try DensityMatchedGraph.groupedWireGraph()
        var state = AggregationState(mode: .none)
        state.setMode(.project)
        let agg = GraphAggregation.build(nodes: nodes, links: wireLinks, state: state)
        let ids = agg.individualIDs + agg.groups.map(\.id)
        let layout = ForceLayout(
            nodes: ids.map(ForceLayout.LayoutNode.init(id:)),
            links: agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        )
        let force = layout.compute().positions
        let classes = GroupedArrangement.classes(
            groups: agg.groups,
            individualIDs: agg.individualIDs,
            links: agg.links,
            mode: .project
        )
        let resolved = GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups)
        let strict = GroupedArrangement.arrange(positions: force, classes: classes, links: resolved, seed: 0)
        return (agg, force, strict, classes, resolved)
    }

    private func pressure(_ positions: [String: CGPoint], _ agg: GraphAggregation) -> Int {
        ReadabilityMetrics.edgeNodeCrossings(
            positions: positions,
            links: agg.links.map { (source: $0.source, target: $0.target) },
            nodeRadius: Self.crossingRadius
        )
    }

    @MainActor
    private final class DistributionStubService: AglogServicing {
        let graph: GraphPayload
        init(nodes: [GraphNode], links: [GraphLink]) {
            self.graph = GraphPayload(nodes: nodes, links: links)
        }
        func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { graph }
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
            ClusterResponse(assignments: DensityMatchedGraph.semanticAssignments(), k: k ?? 5, generatedAt: "test")
        }
        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    /// A loaded, laid-out density-graph model, optionally canvas-wired (the
    /// fill-view geometry needs a canvas) and built with a distribution method.
    @MainActor
    private func densityModel(
        canvas: CGSize? = nil,
        method: DistributionMethod = .defaultMethod,
        persisted: ((DistributionMethod) -> Void)? = nil
    ) async throws -> GraphModel {
        let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
        let service = DistributionStubService(nodes: nodes, links: links)
        let model = GraphModel(
            service: { service },
            distributionMethod: method,
            persistDistributionMethod: persisted
        )
        await model.load()
        if let canvas { model.canvasSize = canvas }
        return model
    }

    /// The model's content, in VIEW points at the current zoom — the
    /// fill-view coverage assertion's measuring stick.
    private func onScreenBounds(_ model: GraphModel) -> CGSize {
        let bounds = model.contentBounds
        return CGSize(
            width: bounds.width * model.viewport.scale,
            height: bounds.height * model.viewport.scale
        )
    }

    /// THIS test's trace lines only. Each trace-reading test installs its own
    /// task-local sink (`TraceTestSupport.withIsolatedTrace`), so sibling
    /// tests running in parallel in this process cannot interleave their
    /// events into the marker window. The launch filter remains as a second
    /// line of defense against another process sharing the same file.
    private func traceLines() -> [String] {
        TraceTestSupport.lines()
    }

    /// The grouping_epoch lines between two unique trace markers.
    private func scopedEpochLines(startMarker: String, endMarker: String) throws -> [String] {
        let lines = traceLines()
        let start = try #require(lines.lastIndex { $0.contains(startMarker) })
        let end = try #require(lines.lastIndex { $0.contains(endMarker) })
        return Array(lines[(start + 1)..<end]).filter { $0.contains("ev=grouping_epoch") }
    }

    // MARK: - Auto heuristic (pure value math)

    @Test func autoResolvesToTheMeasuredWinnerOnTheDensityFixture() throws {
        // The deterministic-winner fixture: the real-graph-scale density
        // fixture grouped by project. The strict bands candidate measures
        // 242 vs the force candidate's 293 (pinned in
        // GroupedArrangementTests) — Auto must resolve to Strict Bands and
        // hand back exactly the arranged positions.
        let fixture = try densityProjectFixture()
        let forcePressure = pressure(fixture.force, fixture.agg)
        let strictPressure = pressure(fixture.strict, fixture.agg)
        print("[auto] density/project: force=\(forcePressure) strict=\(strictPressure)")
        #expect(strictPressure < forcePressure, "fixture winner must be strict (pinned 242 < 293)")

        let auto = GroupedArrangement.autoArrangement(
            positions: fixture.force,
            classes: fixture.classes,
            links: fixture.resolvedLinks,
            nodeRadius: Self.crossingRadius,
            seed: 0
        )
        #expect(auto.method == .strictBands)
        #expect(auto.positions == fixture.strict, "the strict candidate is computed once and reused")
    }

    @Test func autoTieResolvesToTheShippedDefault() {
        // Single-class input (kind mode's shape): the arrangement is the
        // identity, both candidates are byte-identical, pressures tie —
        // the tie-break is Strict Bands, the shipped default, and the
        // positions are the strict candidate's either way.
        let positions: [String: CGPoint] = [
            "a": CGPoint(x: 100, y: 100), "b": CGPoint(x: 400, y: 300), "c": CGPoint(x: 800, y: 700),
        ]
        let classes = ["a": 0, "b": 0, "c": 0]
        let auto = GroupedArrangement.autoArrangement(
            positions: positions,
            classes: classes,
            links: [],
            nodeRadius: Self.crossingRadius
        )
        #expect(auto.method == .strictBands)
        #expect(auto.positions == positions)
    }

    @Test func autoPicksForceOnlyWhenBandingIsDenser() {
        // The constructed fixture (the task's "a fixture whose winner is
        // deterministic"): a category hub sitting OFF-CENTER with 40
        // satellites ringing it at 120pt and 10 second-order nodes at
        // 260pt — hand-computed positions, crossing-free by construction
        // (9°-spaced rings keep every edge ≥18pt from every non-endpoint).
        // The bands compress this neighborhood into a ~40° wedge (bearings
        // are preserved, radii remapped into the middle annulus), so the
        // arranged candidate is far denser and crosses more — Auto must
        // resolve to Force Only and keep the input positions. This is the
        // user's "some of the clustering is still maybe a bit dense"
        // case: banding is not universally better, which is exactly why
        // the selector exists.
        let hub = CGPoint(x: 200, y: 300)
        var positions: [String: CGPoint] = ["hub": hub]
        var classes: [String: Int] = ["hub": 0]
        var links: [(source: String, target: String)] = []
        for i in 0..<40 {
            let angle = -Double.pi / 2 + 2 * .pi * Double(i) / 40
            let id = "s\(i)"
            positions[id] = CGPoint(x: hub.x + 120 * cos(angle), y: hub.y + 120 * sin(angle))
            classes[id] = 1
            links.append((source: "hub", target: id))
        }
        for j in 0..<10 {
            let angle = -Double.pi / 2 + 2 * .pi * Double(j) / 10
            let id = "t\(j)"
            positions[id] = CGPoint(x: hub.x + 260 * cos(angle), y: hub.y + 260 * sin(angle))
            classes[id] = 2
            links.append((source: "s\(j * 4)", target: id))
        }

        let strict = GroupedArrangement.arrange(positions: positions, classes: classes, links: links, seed: 0)
        let strictPressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: strict, links: links, nodeRadius: Self.crossingRadius
        )
        let forcePressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: positions, links: links, nodeRadius: Self.crossingRadius
        )
        print("[auto] constructed off-center-hub fixture: force=\(forcePressure) strict=\(strictPressure)")
        #expect(forcePressure == 0, "the input must be crossing-free by construction")
        #expect(strictPressure > forcePressure, "banding must be measurably worse here")

        let auto = GroupedArrangement.autoArrangement(
            positions: positions,
            classes: classes,
            links: links,
            nodeRadius: Self.crossingRadius,
            seed: 0
        )
        #expect(auto.method == .forceOnly, "Auto must take the lower-crossing candidate")
        #expect(auto.positions == positions, "the force candidate is the input positions, untouched")
    }

    @Test func autoHeuristicCostAtRealGraphScale() throws {
        // Calibrate the compute cost (plan Step 2e: "the metric is cheap —
        // the gate runs it; report the measured cost on the real-graph
        // scale"). The Auto overhead over Strict Bands is exactly ONE extra
        // arrangement pass (the strict candidate, reused as the result when
        // it wins) plus TWO metric evaluations (both candidates) — pure
        // O(E·n) math, no allocation beyond the candidate positions.
        let fixture = try densityProjectFixture()
        let clock = ContinuousClock()

        let metricStart = clock.now
        _ = ReadabilityMetrics.edgeNodeCrossings(
            positions: fixture.force,
            links: fixture.agg.links.map { (source: $0.source, target: $0.target) },
            nodeRadius: Self.crossingRadius
        )
        let metricElapsed = clock.now - metricStart

        // The strict-only baseline (what the default already pays).
        let strictStart = clock.now
        _ = GroupedArrangement.arrange(
            positions: fixture.force,
            classes: fixture.classes,
            links: fixture.resolvedLinks,
            seed: 0
        )
        let strictElapsed = clock.now - strictStart

        let autoStart = clock.now
        let auto = GroupedArrangement.autoArrangement(
            positions: fixture.force,
            classes: fixture.classes,
            links: fixture.resolvedLinks,
            nodeRadius: Self.crossingRadius,
            seed: 0
        )
        let autoElapsed = clock.now - autoStart

        func milliseconds(_ d: Duration) -> String {
            String(format: "%.1f", Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        let nodeCount = fixture.agg.individualIDs.count + fixture.agg.groups.count
        let linkCount = fixture.agg.links.count
        print("[auto-perf] real-graph scale (project-grouped: \(nodeCount) display nodes, \(linkCount) links): one metric pass = \(milliseconds(metricElapsed))ms, strict-bands arrange = \(milliseconds(strictElapsed))ms, full auto resolution = \(milliseconds(autoElapsed))ms (auto overhead over strict ≈ \(milliseconds(autoElapsed - strictElapsed))ms)")
        #expect(auto.method == .strictBands)
        // Loose ceiling (measured in the low double-digit ms — see the
        // printed numbers): this gate pins that the heuristic is
        // interactive-speed, not a precise budget.
        #expect(autoElapsed < .milliseconds(500))
    }

    // MARK: - Selector through the model (one source of truth)

    @Test func methodChangePersistsAndRegroupsThroughTheSamePath() async throws {
        var persisted: [DistributionMethod] = []
        let model = try await densityModel(
            canvas: CGSize(width: 1000, height: 800),
            persisted: { persisted.append($0) }
        )
        await model.setGrouping(.project)
        let epochAfterGrouping = model.groupingEpoch
        let strictPositions = model.displayNodes.map { ($0.id, model.position(of: $0.id)) }
        #expect(model.appliedDistributionMethod == .strictBands)

        // Auto on this payload resolves to Strict Bands (the pinned
        // winner) — the re-run layout is byte-identical, and the trace's
        // `pick=` records the resolution.
        await model.setDistributionMethod(.auto)
        #expect(persisted == [.auto])
        #expect(model.distributionMethod == .auto)
        #expect(model.appliedDistributionMethod == .strictBands, "the per-payload winner")
        #expect(model.groupingEpoch == epochAfterGrouping + 1)
        for (id, position) in strictPositions {
            #expect(model.position(of: id) == position, "auto==strict on this fixture: \(id)")
        }

        // Force Only: the SAME runLayout path, raw force output — the
        // documented cover-scale (pre-particle-cloud) behavior.
        await model.setDistributionMethod(.forceOnly)
        #expect(persisted == [.auto, .forceOnly])
        #expect(model.appliedDistributionMethod == .forceOnly)
        #expect(model.groupingEpoch == epochAfterGrouping + 2)
        let forceModelPositions = Dictionary(uniqueKeysWithValues: model.displayNodes.compactMap { id in
            model.position(of: id.id).map { (id.id, $0) }
        })
        #expect(forceModelPositions != Dictionary(uniqueKeysWithValues: strictPositions.compactMap { pair in
            pair.1.map { (pair.0, $0) }
        }), "force-only must differ from the arranged positions")

        // Re-selecting the current method is a no-op (no epoch, no persist).
        await model.setDistributionMethod(.forceOnly)
        #expect(persisted == [.auto, .forceOnly])
        #expect(model.groupingEpoch == epochAfterGrouping + 2)
    }

    @Test func forceOnlyModelProducesTheRawForceLayout() async throws {
        // No canvas wiring → no fill transform: the raw grouped positions
        // are observable and must EQUAL the independent force-layout
        // recomputation — the pre-particle-cloud behavior, live in the
        // model (the inverse of GroupedArrangementTests'
        // modelGroupedPositionsAreTheArrangedLayoutNotTheForceBlob).
        let model = try await densityModel(canvas: nil, method: .forceOnly)
        await model.setGrouping(.project)
        #expect(model.appliedDistributionMethod == .forceOnly)

        let (nodes, wireLinks) = try DensityMatchedGraph.groupedWireGraph()
        var state = AggregationState(mode: .none)
        state.setMode(.project)
        let agg = GraphAggregation.build(nodes: nodes, links: wireLinks, state: state)
        let ids = agg.individualIDs + agg.groups.map(\.id)
        let layout = ForceLayout(
            nodes: ids.map(ForceLayout.LayoutNode.init(id:)),
            links: agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        )
        let red = layout.compute().positions
        for id in ids {
            let position = try #require(model.position(of: id), "\(id) positioned")
            #expect(position == red[id], "\(id) must sit at the RAW force position under Force Only")
        }
        // The crossing gate's own stick stays honest: the force-only
        // candidate measures the pinned RED value.
        let modelPressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                model.position(of: id).map { (id, $0) }
            }),
            links: agg.links.map { (source: $0.source, target: $0.target) },
            nodeRadius: Self.crossingRadius
        )
        #expect(modelPressure == 293, "the pinned RED baseline (was measured 293): \(modelPressure)")
    }

    @Test func fillViewInvariantsHoldForEveryMethod() async throws {
        // THE fill-view rule, parameterized over the selector: a grouping
        // change under ANY distribution method keeps the viewport EXACTLY
        // and covers the visible rect at the current zoom — no silent fit.
        for method in DistributionMethod.allCases {
            let model = try await densityModel(
                canvas: CGSize(width: 1000, height: 800),
                method: method
            )
            model.setZoomScale(1.75)
            model.pan(by: CGSize(width: 140, height: -90))
            let viewportBefore = model.viewport

            await model.setGrouping(.project)

            #expect(model.viewport == viewportBefore, "\(method.rawValue): a grouping change must never mutate the viewport")
            let bounds = onScreenBounds(model)
            #expect(bounds.width >= 1000 - 0.5, "\(method.rawValue): content width \(bounds.width)pt does not fill the 1000pt canvas")
            #expect(bounds.height >= 800 - 0.5, "\(method.rawValue): content height \(bounds.height)pt does not fill the 800pt canvas")
        }
    }

    @Test func autoMethodChoiceIsDeterministic() async throws {
        // Determinism extends to the METHOD CHOICE: two Auto models over
        // the same payload resolve the same winner and byte-identical
        // positions — a pure function of the payload (no wall-clock, no
        // unseeded randomness).
        let a = try await densityModel(canvas: CGSize(width: 1000, height: 800), method: .auto)
        let b = try await densityModel(canvas: CGSize(width: 1000, height: 800), method: .auto)
        a.setZoomScale(1.3)
        b.setZoomScale(1.3)
        await a.setGrouping(.project)
        await b.setGrouping(.project)
        #expect(a.appliedDistributionMethod == b.appliedDistributionMethod)
        #expect(a.appliedDistributionMethod != nil, "grouped: a method is in play")
        #expect(a.displayNodes.count == b.displayNodes.count)
        for node in a.displayNodes {
            #expect(a.position(of: node.id) == b.position(of: node.id), "position drift: \(node.id)")
        }
    }

    @Test func ungroupedMethodChangeOnlyPersists() async throws {
        // Ungrouped: the method is inert (the plain force layout stands,
        // the FR-4 readability gates on it unchanged) — persist only, no
        // epoch, no relayout.
        var persisted: [DistributionMethod] = []
        let model = try await densityModel(canvas: nil, persisted: { persisted.append($0) })
        let epoch = model.groupingEpoch
        let positionsBefore = model.displayNodes.map { ($0.id, model.position(of: $0.id)) }

        await model.setDistributionMethod(.forceOnly)

        #expect(persisted == [.forceOnly])
        #expect(model.distributionMethod == .forceOnly)
        #expect(model.groupingEpoch == epoch, "ungrouped: no grouping epoch")
        #expect(model.appliedDistributionMethod == nil, "ungrouped: no distribution in play")
        for (id, position) in positionsBefore {
            #expect(model.position(of: id) == position, "ungrouped positions must be untouched: \(id)")
        }
    }

    // MARK: - Refit Distribution (⇧⌘F)

    @Test func refitReappliesTheFillAtTheCurrentZoomWithoutTouchingTheViewport() async throws {
        let model = try await densityModel(canvas: CGSize(width: 1000, height: 800))
        await model.setGrouping(.kind)
        let epoch = model.groupingEpoch

        // The user then zooms OUT and pans — the visible graph-space rect
        // grows, the content no longer covers it.
        model.setZoomScale(0.5)
        model.pan(by: CGSize(width: -200, height: 120))
        let viewportBefore = model.viewport
        let positionsBefore = model.displayNodes.map { ($0.id, model.position(of: $0.id)) }

        model.refitDistribution()

        // THE rule, as an explicit user action: the CURRENT zoom and pan
        // stay EXACTLY; the distribution re-covers the visible rect.
        #expect(model.viewport == viewportBefore, "refit must never mutate the viewport (⌘0 Fit stays the scale-reset)")
        #expect(model.groupingEpoch == epoch, "refit is not a grouping change")
        let bounds = onScreenBounds(model)
        #expect(bounds.width >= 1000 - 0.5, "refit must re-cover the visible width: \(bounds.width)pt")
        #expect(bounds.height >= 800 - 0.5, "refit must re-cover the visible height: \(bounds.height)pt")
        // The fill actually re-applied at the new zoom (content scaled up
        // to cover the larger visible rect).
        #expect(
            model.displayNodes.contains { node in
                positionsBefore.first { $0.0 == node.id }?.1 != model.position(of: node.id)
            },
            "refit at a changed zoom must move positions"
        )

        // Ungrouped refit works too — the fill rule re-applies to whatever
        // picture is showing (the command is honest about its scope).
        await model.setGrouping(.none)
        model.setZoomScale(0.4)
        let ungroupedViewport = model.viewport
        model.refitDistribution()
        #expect(model.viewport == ungroupedViewport)
        let ungrouped = onScreenBounds(model)
        #expect(ungrouped.width >= 1000 - 0.5 && ungrouped.height >= 800 - 0.5)
    }

    @Test func refitIsAnHonestNoOpWithoutAPayload() async throws {
        try TraceTestSupport.withIsolatedTrace {
            // No payload → nothing to refit: the model path no-ops and traces
            // nothing (the menu item disables on the same rule).
            let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
            let service = DistributionStubService(nodes: nodes, links: links)
            let model = GraphModel(service: { service })
            #expect(model.payload == nil)
            let startMarker = "m211_refitnop_start_\(UUID().uuidString.prefix(8))"
            let endMarker = "m211_refitnop_end_\(UUID().uuidString.prefix(8))"

            AglogTrace.event(startMarker)
            model.refitDistribution()
            AglogTrace.event(endMarker)

            let lines = traceLines()
            let start = try #require(lines.lastIndex { $0.contains(startMarker) })
            let end = try #require(lines.lastIndex { $0.contains(endMarker) })
            let scoped = Array(lines[(start + 1)..<end])
            #expect(!scoped.contains { $0.contains("grouping_epoch") }, "no payload → no refit epoch")
            #expect(!scoped.contains { $0.contains("ev=viewport") }, "no payload → no viewport mutation")
        }
    }

    @Test func traceFieldsRecordMethodSourceAndAutoPick() async throws {
        try await TraceTestSupport.withIsolatedTrace {
            // TRACE HONESTY (the M2.8 discipline): the grouping_epoch line
            // carries the distribution fields — `dist=` the resolved method,
            // `pick=` the Auto winner (Auto only), `src=` the source path —
            // and NO viewport mutation ever rides any of these paths.
            let model = try await densityModel(canvas: CGSize(width: 1000, height: 800))
            let marker = "m211_trace_\(UUID().uuidString.prefix(8))"
            let startMarker = marker + "_start"
            let endMarker = marker + "_end"

            AglogTrace.event(startMarker)
            await model.setGrouping(.project)
            await model.setDistributionMethod(.auto)
            model.setZoomScale(0.6)
            model.refitDistribution()
            AglogTrace.event(endMarker)

            let epochs = try scopedEpochLines(startMarker: startMarker, endMarker: endMarker)
            // This test's sink is task-local: sibling suites running in
            // parallel cannot land events inside this marker window, and the
            // exact-shape FINDS below stay strict (no count tolerance).

            // The grouping epoch: the default method, the automatic source.
            let groupingLine = try #require(epochs.first {
                $0.contains("src=grouping") && $0.contains("mode=Project")
                    && $0.contains("dist=strict-bands") && !$0.contains("pick=")
            })
            #expect(groupingLine.contains("dist=strict-bands"), "the default method rides the epoch line")
            #expect(!groupingLine.contains("pick="), "pick= rides Auto lines only")

            // The Auto method change: selector=auto, the per-payload resolution
            // is auditable in `pick=`.
            let autoLine = try #require(epochs.first { $0.contains("dist=auto") })
            #expect(autoLine.contains("pick=strict-bands"), "the chosen method must be trace-logged: \(autoLine)")
            #expect(autoLine.contains("src=grouping"), "the method-change re-group is the automatic path")

            // The refit: an EXPLICIT user action — its own source tag, the
            // same dist/pick fields, and the viewport unchanged in the line.
            let refitLine = try #require(epochs.first { $0.contains("src=control-refit") && $0.contains("dist=auto") })
            #expect(refitLine.contains("dist=auto"), "the refit line carries the current method")
            #expect(refitLine.contains("pick=strict-bands"), "the refit line carries the Auto resolution")
            #expect(refitLine.contains("viewport=\(AglogTrace.vp(model.viewport))"), "the refit line must carry the unchanged viewport")

            // And no fit mutation anywhere in scope — ⌘0 stays the scale-reset.
            let lines = traceLines()
            let start = try #require(lines.lastIndex { $0.contains(startMarker) })
            let end = try #require(lines.lastIndex { $0.contains(endMarker) })
            let scoped = Array(lines[(start + 1)..<end])
            #expect(!scoped.contains { $0.contains("ev=viewport") && $0.contains("src=fit") },
                    "no silent fit may ride a grouping epoch or refit")
        }
    }

    // MARK: - Persistence (AppConfig)

    @Test func distributionMethodRoundTripsThroughDefaults() {
        let suiteName = "aglog-distribution-tests"
        let keychainService = "edu.upenn.parcc.aglog.tests.distribution"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let defaults = UserDefaults(suiteName: suiteName)!

        // First run: nothing stored → the shipped default.
        let config = AppConfig(defaults: defaults, keychainService: keychainService)
        #expect(config.distributionMethod == .strictBands)

        // The choice persists (the same key pattern as semanticK).
        config.distributionMethod = .auto
        #expect(defaults.string(forKey: "graph.distributionMethod") == "Auto")

        // Relaunch reads it back.
        let relaunched = AppConfig(defaults: defaults, keychainService: keychainService)
        #expect(relaunched.distributionMethod == .auto)

        // An unknown stored value (a future method's rawValue on an older
        // bundle) falls back to the default — never a crash.
        defaults.set("Spiral", forKey: "graph.distributionMethod")
        let future = AppConfig(defaults: defaults, keychainService: keychainService)
        #expect(future.distributionMethod == .strictBands)
    }
}
