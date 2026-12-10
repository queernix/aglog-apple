import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.6 (plan Task 21 Step 2c + the user-directed fill-view rule): the
/// inspector tiers (transient anchored quick-look popover with ONE escalate
/// path; the docked surface receiving escalations; the pop-out panel as an
/// alternative presentation of the same selection), the Semantic grouping
/// mode (typed `/api/v1/cluster` fetch, k control, friendly inline errors),
/// and GROUP-BY FILLS THE VIEW AT THE CURRENT ZOOM — a grouping change must
/// never mutate the viewport; the fresh layout is transformed to cover the
/// visible rect instead, and the trace records that honestly.
@MainActor
@Suite("Graph model M2.6 (inspector tiers, semantic grouping, fill-view)")
struct GraphModelM26Tests {
    @MainActor
    final class StubGraphService: AglogServicing {
        var graphResult: Result<GraphPayload, Error>
        var clusterResult: Result<ClusterResponse, Error>
        /// The k values the client actually sent (0 = omitted → nil).
        private(set) var sentK: [Int?] = []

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
            // A real Activity doc for the fixture's a1 (kind/at/summary —
            // the quick-look fields), a generic stub otherwise.
            if id == "Activity/a1" {
                return Data(#"""
                {"@id": "Activity/a1", "@type": "Activity", "kind": "fix",
                 "at": "2026-11-29T10:00:00Z", "summary": "fixed parser regex",
                 "actors": ["Actor/hermes"], "mentions": ["Concept/sacct"],
                 "produced": [], "session": "Session/s1"}
                """#.utf8)
            }
            return Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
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
            sentK.append(k)
            return try clusterResult.get()
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    private func makeModel(
        service: StubGraphService = StubGraphService(),
        semanticK: Int = 0
    ) -> GraphModel {
        GraphModel(service: { service }, semanticK: semanticK)
    }

    /// A loaded, laid-out model with a canvas to render into (the fill-view
    /// tests need the visible-rect geometry).
    private func loadedModel(
        service: StubGraphService = StubGraphService(),
        canvas: CGSize = CGSize(width: 1000, height: 800)
    ) async -> GraphModel {
        let model = makeModel(service: service)
        await model.load()
        model.canvasSize = canvas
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

    /// THIS test's trace lines only — its task-local sink keeps sibling
    /// suites (parallel, same process) out of the marker window. The launch
    /// filter remains as cross-process defense in depth.
    private func traceLines() -> [String] {
        TraceTestSupport.lines()
    }

    // MARK: - Semantic grouping (M2.6 enable)

    @Test func semanticGroupingAggregatesTheFixtureViaClusterAssignments() async throws {
        let model = await loadedModel()
        let epochBefore = model.groupingEpoch
        await model.setGrouping(.semantic)

        #expect(model.aggregation.mode == .semantic)
        #expect(model.groupingEpoch == epochBefore + 1)
        // C1 (a1, Concept/sacct, k1, k2) and C2 (a2,a3,a4 + both projects)
        // fold into super-nodes; the 24 singleton nodes stay individual →
        // 26 display items (concepts/projects embed post-migration-003).
        #expect(model.displayNodes.count == 26)
        let c1 = try #require(model.displayNodes.first { $0.id == "group:semantic:C1" })
        #expect(c1.isSuper)
        #expect(c1.label == "semantic cluster C1 — 1 activity · 2 knowledge")
        #expect(c1.memberCount == 4)
        let c2 = try #require(model.displayNodes.first { $0.id == "group:semantic:C2" })
        #expect(c2.memberCount == 5)
        // The aggregated set feeds the SAME layout: every item positioned.
        for node in model.displayNodes {
            #expect(model.position(of: node.id) != nil, "no position for \(node.id)")
        }
        // The server's counts surface for the UI/tests.
        #expect(model.semanticClusterCounts?.nodes == 33)
        #expect(model.semanticClusterCounts?.clusters == 26)

        // Explode/collapse works exactly as with the structural modes: the
        // exploded cluster's members render individually around the super-
        // node (which stays as the ring anchor), and the visual binding
        // (hull + spokes) appears.
        model.toggleGroup("group:semantic:C1")
        #expect(model.displayNodes.filter(\.isSuper).count == 2, "the exploded super-node stays as the ring anchor")
        #expect(model.displayNodes.contains { $0.id == "Knowledge/k1" && !$0.isSuper })
        #expect(model.explodedGroupRegions.count == 1)
        #expect(model.explodedGroupRegions[0].groupID == "group:semantic:C1")
        #expect(model.explodedGroupRegions[0].colorType == .knowledge, "dominant member type color")
        model.toggleGroup("group:semantic:C1")
        #expect(model.explodedGroupRegions.isEmpty)

        // Clicking a semantic super-node selects its representative member.
        #expect(model.isGroupNode("group:semantic:C1"))
        #expect(model.selectableID(for: "group:semantic:C1") == "Activity/a1")
    }

    @Test func semanticGroupingComposesWithSearchDimming() async throws {
        let model = await loadedModel()
        await model.setGrouping(.semantic)
        // "sacct" matches Concept/sacct and Knowledge/k2 on the wire — but
        // post-migration-003 sacct embeds and folds into C1 too, so only the
        // SUPER-NODE lights up (members never match individually).
        model.searchText = "sacct"
        #expect(model.matchedDisplayIDs?.contains("group:semantic:C1") == true)
        #expect(model.matchedDisplayIDs?.contains("Concept/sacct") == false)
        #expect(model.matchedDisplayIDs?.contains("group:semantic:C2") == false)
    }

    @Test func semanticFetchFailureKeepsTheModeAndSurfacesAFriendlyError() async throws {
        let service = StubGraphService(clusterResult: .failure(
            AglogAPIError(code: .serverError, message: "vector index unavailable", httpStatusCode: 500)
        ))
        let model = await loadedModel(service: service)
        await model.setGrouping(.semantic)

        // The mode stays where it was; the graph is untouched; the error is
        // friendly and retryable (spec §3.2: clients surface the 500).
        #expect(model.aggregation.mode == .none)
        #expect(model.displayNodes.count == 33)
        #expect(model.groupingError?.contains("Semantic grouping is unavailable") == true)
        #expect(model.groupingError?.contains("vector index unavailable") == true, "the server's message rides along verbatim")

        // Retry after the server recovers completes the interrupted switch.
        service.clusterResult = .success(try! Fixtures.decode(ClusterResponse.self, from: "cluster.json"))
        await model.retrySemanticGrouping()
        #expect(model.aggregation.mode == .semantic)
        #expect(model.groupingError == nil)
        #expect(model.displayNodes.count == 26)
    }

    @Test func kControlSendsPersistsAndRegroupsWhileSemanticIsActive() async throws {
        var persisted: [Int] = []
        let service = StubGraphService()
        let model = GraphModel(
            service: { service },
            semanticK: 0,
            persistSemanticK: { persisted.append($0) }
        )
        await model.load()
        model.canvasSize = CGSize(width: 1000, height: 800)

        // Out of semantic mode, changing k only persists (no fetch, no epoch).
        await model.setSemanticK(3)
        #expect(model.semanticK == 3)
        #expect(persisted == [3])
        #expect(service.sentK.isEmpty, "no cluster fetch outside semantic mode")
        #expect(model.semanticKParameter == 3)

        // Entering semantic mode fetches with the persisted k.
        await model.setGrouping(.semantic)
        #expect(service.sentK == [3])
        let epoch = model.groupingEpoch

        // Changing k while active: persist + re-fetch + re-group.
        await model.setSemanticK(2)
        #expect(service.sentK == [3, 2])
        #expect(model.groupingEpoch == epoch + 1)
        #expect(model.displayNodes.count == 26)

        // Default (0) omits the parameter on the wire — the server's k=5.
        await model.setSemanticK(0)
        #expect(model.semanticKParameter == nil)
        #expect(service.sentK.count == 3, "the k-change re-fetched once")
        #expect(service.sentK[2] == nil, "Default omits the k parameter on the wire")
    }

    // MARK: - Tier 1: the anchored quick-look popover

    @Test func clickingPresentsTheQuickLookAndFetchesItsDocument() async throws {
        let model = await loadedModel()
        model.presentQuickLook(for: "Activity/a1")

        // The click drives the shared selection AND the popover state.
        #expect(model.selection == "Activity/a1")
        #expect(model.quickLookID == "Activity/a1")
        #expect(model.quickLookAnchorID == "Activity/a1")
        // The docked surface is NOT auto-presented — presenting it is the
        // deliberate escalate act (the tier model).
        #expect(model.inspectorPresented == false)

        // The /doc fetch lands (generation-guarded async task).
        try await waitForQuickLookDocument(model, id: "Activity/a1")
        let document = try #require(model.quickLookDocument)
        #expect(document.kind == "fix")
        let fields = QuickLookFields.fields(in: document)
        #expect(fields.map(\.key) == ["summary", "kind", "at"], "2–4 key fields, display order")
        #expect(fields[0].value == "fixed parser regex")
        #expect(fields[1].value == "fix")
        #expect(fields[2].title == "At")

        // Dismiss clears everything (outside interaction path).
        model.dismissQuickLook()
        #expect(model.quickLookID == nil)
        #expect(model.quickLookAnchorID == nil)
        #expect(model.quickLookDocument == nil)
    }

    @Test func superNodesQuickLookTheirRepresentativeButAnchorAtTheClickedGroup() async throws {
        let model = await loadedModel()
        await model.setGrouping(.session)
        model.presentQuickLook(for: "group:session:Session/s1")

        // The popover DESCRIBES the representative member (a real document)
        // but ANCHORS at the clicked super-node (the arrow points at what
        // the user clicked — the collapsed member has no position).
        #expect(model.quickLookID == "Activity/a1")
        #expect(model.quickLookAnchorID == "group:session:Session/s1")
        #expect(model.selection == "Activity/a1")
    }

    @Test func escalatingDismissesThePopoverAndPresentsTheDockedSurface() async throws {
        let model = await loadedModel()
        model.presentQuickLook(for: "Concept/sacct")
        model.escalateFromQuickLook()

        // The anchor-divergence rule: navigating beyond the summary moves to
        // the study surface — the popover never hosts drill-down.
        #expect(model.quickLookID == nil)
        #expect(model.selection == "Concept/sacct")
        #expect(model.inspectorPresented == true)
    }

    @Test func inspectRoutesThroughTheSamePathAsTheContextMenuAndPopover() async {
        let model = makeModel()
        model.inspect("Concept/sacct")
        #expect(model.selection == "Concept/sacct")
        #expect(model.inspectorPresented == true)
        #expect(model.quickLookID == nil)
    }

    @Test func degreeCountsTheWireLinksTouchingTheNode() async throws {
        let model = await loadedModel()
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph.json")
        let expected = graph.links.filter { $0.source == "Activity/a1" || $0.target == "Activity/a1" }.count
        #expect(expected > 0)
        #expect(model.degree(of: "Activity/a1") == expected)
        #expect(model.degree(of: "nope") == 0)
    }

    // MARK: - Tier 3: the pop-out panel

    @Test func openingThePanelHidesTheDockAndSharesTheSelection() async {
        let model = makeModel()
        var opened = 0
        model.openInspectorPanel = { opened += 1 }
        model.inspect("Concept/sacct")
        #expect(model.inspectorPresented == true)

        // The panel is the alternative presentation: opening it hides the
        // docked column (two presentations of ONE selection, never both).
        model.showInspectorPanel()
        #expect(opened == 1)
        #expect(model.inspectorPresented == false)

        // While the panel is the active surface, escalations present IT (the
        // selection still updates; the dock is not forced back).
        model.setInspectorPanelVisible(true)
        model.inspect("Activity/a2")
        #expect(model.selection == "Activity/a2")
        #expect(model.inspectorPresented == false, "the panel is the active study surface")

        // Closing the panel does NOT auto re-dock — one-action way back is
        // Toggle Inspector (⌘I) / any escalation, both explicit.
        model.setInspectorPanelVisible(false)
        #expect(model.inspectorPresented == false)
        model.inspect("Activity/a3")
        #expect(model.inspectorPresented == true)
    }

    // MARK: - GROUP-BY FILLS THE VIEW AT THE CURRENT ZOOM (user-directed)

    @Test func groupingChangeKeepsTheViewportAndFillsTheVisibleRect() async throws {
        let model = await loadedModel()
        // A deliberately non-default view: zoomed in, panned.
        model.setZoomScale(1.75)
        model.pan(by: CGSize(width: 140, height: -90))
        let viewportBefore = model.viewport
        let epochBefore = model.groupingEpoch

        await model.setGrouping(.kind)

        // THE rule: the zoom/pan the user set stay EXACTLY.
        #expect(model.viewport == viewportBefore, "a grouping change must never mutate the viewport")
        #expect(model.groupingEpoch == epochBefore + 1)
        // The aggregated layout FILLS the visible viewport: the content,
        // at the current zoom, covers both canvas axes.
        let bounds = onScreenBounds(model)
        #expect(bounds.width >= 1000 - 0.5, "content width \(bounds.width)pt does not fill the 1000pt canvas")
        #expect(bounds.height >= 800 - 0.5, "content height \(bounds.height)pt does not fill the 800pt canvas")

        // Back to None is also a grouping change: same rule.
        await model.setGrouping(.none)
        #expect(model.viewport == viewportBefore)
        let ungrouped = onScreenBounds(model)
        #expect(ungrouped.width >= 1000 - 0.5 && ungrouped.height >= 800 - 0.5)
    }

    @Test func kChangeFillsAtTheCurrentZoomToo() async throws {
        let model = await loadedModel()
        await model.setGrouping(.semantic)
        model.setZoomScale(0.6)
        let viewportBefore = model.viewport

        await model.setSemanticK(2)

        #expect(model.viewport == viewportBefore, "a k-change epoch must never mutate the viewport")
        let bounds = onScreenBounds(model)
        #expect(bounds.width >= 1000 - 0.5 && bounds.height >= 800 - 0.5)
    }

    @Test func fillIsSkippedWithoutACanvasAndStillNeverZooms() async throws {
        // No view wiring (tests, previews): the fill transform has no visible
        // rect to target — grouping still works, the viewport stays put.
        let model = makeModel()
        await model.load()
        #expect(model.canvasSize == nil)
        let viewportBefore = model.viewport
        await model.setGrouping(.kind)
        #expect(model.viewport == viewportBefore)
        #expect(model.aggregation.mode == .kind)
        #expect(model.displayNodes.count == 12, "kind super-nodes without a fill transform")
    }

    @Test func filledLayoutsAreDeterministic() async {
        // Same inputs (canvas + viewport) → identical filled positions.
        let a = await loadedModel()
        let b = await loadedModel()
        a.setZoomScale(1.3)
        b.setZoomScale(1.3)
        await a.setGrouping(.session)
        await b.setGrouping(.session)
        for node in a.displayNodes {
            #expect(a.position(of: node.id) == b.position(of: node.id), "position drift: \(node.id)")
        }
    }

    @Test func groupingEpochTraceHonestlyRecordsTheUnchangedViewport() async throws {
        try await TraceTestSupport.withIsolatedTrace {
            // The instrumentation gate (M2.8 discipline): a grouping epoch must
            // show NO silent fit — the `grouping_epoch` line between our markers
            // carries the viewport unchanged, and no fit mutation happened.
            let model = await loadedModel()
            model.setZoomScale(2)
            let viewportBefore = model.viewport
            let startMarker = "m26_fill_start_\(UUID().uuidString.prefix(8))"
            let endMarker = "m26_fill_end_\(UUID().uuidString.prefix(8))"
            let beforeCount = traceLines().count

            AglogTrace.event(startMarker)
            await model.setGrouping(.kind)
            AglogTrace.event(endMarker)

            // Model-level truth first: the viewport never moved.
            #expect(model.viewport == viewportBefore)

            // Trace-level honesty: the grouping_epoch line exists between the
            // markers and records the SAME viewport (the no-fit proof).
            let lines = Array(traceLines().dropFirst(beforeCount))
            let start = try #require(lines.firstIndex { $0.contains(startMarker) })
            let end = try #require(lines.firstIndex { $0.contains(endMarker) })
            let scoped = lines[start...end]
            let epochLine = try #require(scoped.last { $0.contains("ev=grouping_epoch") })
            #expect(epochLine.contains("mode=Kind"))
            #expect(epochLine.contains("viewport=\(AglogTrace.vp(viewportBefore))"),
                    "the epoch line must carry the unchanged viewport: \(epochLine)")
        }
    }

    // MARK: - Helpers

    private func waitForQuickLookDocument(_ model: GraphModel, id: String) async throws {
        // 5s budget: the fetch is a stub call (0.02s in isolation) but the FULL
        // suite saturates the cooperative pool — the grouped-arrangement sweeps
        // run in parallel suites and can starve this poll loop past the old 2s
        // deadline (~50% flake observed). A broken fetch never lands at ANY
        // budget (the generation-guard tests cover correctness); this budget
        // only absorbs scheduler contention.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if model.quickLookDocument?.id == id { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("quick-look document fetch did not land within 5s")
    }
}

/// The Tier-1 popover's key-field selection (pure value — the popover's
/// 2–4 rows, display order, telemetry-free).
@Suite("Quick-look fields (M2.6 Tier 1)")
struct QuickLookFieldsTests {
    @Test func activityYieldsSummaryKindAndAtInOrder() throws {
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        let activity = try #require(timeline.activities.first { $0.id == "Activity/a1" })
        let fields = QuickLookFields.fields(in: activity)
        #expect(fields.map(\.key) == ["summary", "kind", "at"])
        #expect(fields[0].title == "Summary")
        #expect(fields[0].value == "fixed parser regex")
        #expect(fields[1].value == "fix")
        #expect(fields[2].value == "2026-11-29T10:00:00Z")
    }

    @Test func knowledgeUsesTheStatementTitle() throws {
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        let knowledge = try #require(timeline.knowledge.first { $0.id == "Knowledge/k1" })
        let fields = QuickLookFields.fields(in: knowledge)
        #expect(fields.map(\.key) == ["summary", "at"])
        #expect(fields[0].title == "Statement", "knowledge summarizes its statement")
        #expect(fields[0].value == "ElapsedRaw is seconds")
    }

    @Test func sparseDocumentsStaySparseAndNeverExceedFourRows() throws {
        // doc.json's Concept has a label only — no key fields.
        let concept = try Fixtures.decode(AglogDocument.self, from: "doc.json")
        #expect(QuickLookFields.fields(in: concept).isEmpty)

        // A document with every candidate present caps at 4 rows, display order.
        let rich = Data(#"""
        {"@id": "X", "@type": "Activity", "kind": "implement",
         "status": "active", "at": "2026-12-02T09:00:00Z",
         "summary": "did things", "statement": "not used when summary exists"}
        """#.utf8)
        let fields = QuickLookFields.fields(in: try JSONDecoder().decode(AglogDocument.self, from: rich))
        #expect(fields.count == 4)
        #expect(fields.map(\.key) == ["summary", "kind", "status", "at"])
    }
}
