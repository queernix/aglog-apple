import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.7 graph affordances: the context-menu affordance model (which actions
/// exist/enabled per target + app state), the menu-bar/toolbar command paths
/// through the view model (zoom/fit/recenter/wheel — the same paths the
/// on-canvas controls drive), and the exploded-group visual binding regions
/// (hull + spokes) through the model — including the many-groups-exploded
/// check and the label-policy interaction.
@MainActor
@Suite("Graph affordances (context menu, menu-bar paths, group binding)")
struct GraphAffordanceTests {
    @MainActor
    final class StubGraphService: AglogServicing {
        var graphResult: Result<GraphPayload, Error>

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

    private func makeModel(service: StubGraphService = StubGraphService()) -> GraphModel {
        GraphModel(service: { service })
    }

    /// A loaded, laid-out model with a canvas to render into.
    private func loadedModel(canvas: CGSize = CGSize(width: 1000, height: 800)) async -> GraphModel {
        let model = makeModel()
        await model.load()
        model.canvasSize = canvas
        return model
    }

    // MARK: - Context-menu affordance model (per target + app state)

    @Test func nodeTargetOffersInspectPanelCopyAndRecenter() {
        let actions = GraphContextMenu.actions(target: .node(id: "Activity/a1"), payloadLoaded: true)
        #expect(actions.map(\.title) == ["Inspect", "Inspect in Panel", "Copy ID", "Copy JSON", "Recenter Here"])
        let allEnabled = actions.allSatisfy(\.isEnabled)
        #expect(allEnabled, "with a payload every node action is enabled")
        // No payload: the affordances stay VISIBLE but disable honestly.
        let disabled = GraphContextMenu.actions(target: .node(id: "Activity/a1"), payloadLoaded: false)
        #expect(disabled.map(\.kind) == actions.map(\.kind))
        let noneEnabled = disabled.allSatisfy { !$0.isEnabled }
        #expect(noneEnabled)
    }

    @Test func groupTargetTitlesStateTheCurrentToggleState() {
        let collapsed = GraphContextMenu.actions(target: .group(id: "group:session:Session/s1"), payloadLoaded: true)
        #expect(collapsed.map(\.title) == ["Explode Group", "Inspect Representative", "Copy Group ID"])
        let exploded = GraphContextMenu.actions(
            target: .group(id: "group:session:Session/s1"),
            payloadLoaded: true,
            isGroupExploded: true
        )
        #expect(exploded.map(\.title) == ["Collapse Group", "Inspect Representative", "Copy Group ID"])
        let allEnabled = exploded.allSatisfy(\.isEnabled)
        #expect(allEnabled)
    }

    @Test func canvasTargetOffersViewportGroupingFiltersAndPanel() {
        let actions = GraphContextMenu.actions(target: .canvas, payloadLoaded: true)
        #expect(Array(actions.map(\.kind).prefix(3)) == [.fitToView, .recenter, .showInspectorPanel])
        #expect(actions.filter { if case .setGrouping = $0.kind { true } else { false } }.count == 5,
                "None/Project/Session/Kind + the M2.6 Semantic slot")
        #expect(actions.contains { $0.kind == .selectAllTypes })
        #expect(actions.contains { $0.kind == .deselectAllTypes })
        let allEnabled = actions.allSatisfy(\.isEnabled)
        #expect(allEnabled)
        // The disabled rule the menu bar follows too: no payload → all off.
        let disabled = GraphContextMenu.actions(target: .canvas, payloadLoaded: false)
        let noneEnabled = disabled.allSatisfy { !$0.isEnabled }
        #expect(noneEnabled)
    }

    // MARK: - The command paths (menu bar + toolbar drive these, headless)

    @Test func zoomInZoomOutAreTheSameStepAsTheButtons() async {
        let model = await loadedModel()
        let initial = model.viewport.scale
        model.zoomIn()
        #expect(abs(model.viewport.scale - initial * GraphViewport.zoomStepFactor) < 1e-9)
        model.zoomOut()
        model.zoomOut()
        #expect(abs(model.viewport.scale - initial / GraphViewport.zoomStepFactor) < 1e-9)
    }

    @Test func fitToViewProducesTheFittedViewportAndReportsIt() async {
        let model = await loadedModel()
        #expect(model.fitToView(), "a payload + canvas fits")
        let expected = GraphViewport.fitting(contentBounds: model.contentBounds, in: CGSize(width: 1000, height: 800))
        #expect(model.viewport == expected)
        // Without content, nothing fits — the honest-disabled rule's model side.
        let empty = makeModel()
        empty.canvasSize = CGSize(width: 1000, height: 800)
        #expect(empty.hasPayload == false)
        #expect(empty.fitToView() == false)
        #expect(empty.recenter() == false)
    }

    @Test func recenterCentersTheSelectionAtTheCurrentZoom() async throws {
        let model = await loadedModel()
        model.fitToView()
        model.selection = "Activity/a1"
        let zoomBefore = model.viewport.scale
        #expect(model.recenter())
        #expect(abs(model.viewport.scale - zoomBefore) < 1e-12, "recenter never changes the zoom")
        let target = try #require(model.recenterTarget(forSelection: "Activity/a1"))
        let screen = model.viewport.toView(target)
        #expect(screen.x >= 0 && screen.x <= 1000 && screen.y >= 0 && screen.y <= 800,
                "the selection is on screen after recentering on it")
        // Explicit target (the context menu's Recenter Here): same path.
        model.recenter(on: try #require(model.position(of: "Concept/sacct")))
        let here = model.viewport.toView(try #require(model.position(of: "Concept/sacct")))
        #expect(here.x >= 0 && here.x <= 1000 && here.y >= 0 && here.y <= 800)
    }

    @Test func wheelZoomPathIsEventRateIndependent() async {
        // One notch at once vs the same notch delivered as five smaller deltas
        // — the model-seam equivalence (PanSessionSeamTests pin the same for pan).
        let fast = await loadedModel()
        let slow = await loadedModel()
        let location = CGPoint(x: 500, y: 400)
        fast.handleWheel(delta: CGPoint(x: 0, y: -10), location: location, commandPressed: false)
        for _ in 0..<5 {
            slow.handleWheel(delta: CGPoint(x: 0, y: -2), location: location, commandPressed: false)
        }
        #expect(abs(fast.viewport.scale - slow.viewport.scale) < 1e-9,
                "wheel zoom must not depend on event delivery rate")
    }

    @Test func commandWheelIsPanNotZoom() async {
        let model = await loadedModel()
        model.fitToView()
        let scaleBefore = model.viewport.scale
        let panBefore = model.viewport.pan
        model.handleWheel(delta: CGPoint(x: 30, y: 12), location: CGPoint(x: 500, y: 400), commandPressed: true)
        #expect(abs(model.viewport.scale - scaleBefore) < 1e-12, "⌘+wheel never zooms")
        #expect(model.viewport.pan != panBefore, "⌘+wheel pans")
    }

    @Test func refreshGraphIsTheSameFetchPathAsRetry() async {
        let service = StubGraphService()
        let model = GraphModel(service: { service })
        await model.refresh()
        #expect(model.phase == .populated, "the menu's Refresh Graph fetched")
        #expect(model.displayNodes.count == 33)
    }

    // MARK: - The visual binding regions (explode ⇄ collapse toggles them)

    @Test func explodeCollapseTogglesTheVisualBindingRegions() async throws {
        let model = await loadedModel()
        await model.setGrouping(.session)
        #expect(model.explodedGroupRegions.isEmpty, "collapsed groups draw no boundary")

        model.toggleGroup("group:session:Session/s1")
        let regions = model.explodedGroupRegions
        #expect(regions.count == 1, "one region per exploded group")
        let region = regions[0]
        #expect(region.groupID == "group:session:Session/s1")
        #expect(region.memberIDs == ["Activity/a1", "Activity/a2", "Activity/a4", "Knowledge/k1", "Knowledge/k2"])
        #expect(region.memberPositions.count == 5, "spokes reach every positioned member")
        #expect(region.colorType == .activity, "the group's dominant-type color")

        // The super-node anchors the spokes at its CURRENT position, and the
        // hull contains every member at the canvas's drawn-radius padding.
        let anchor = try #require(model.position(of: "group:session:Session/s1"))
        #expect(region.superNodePosition == anchor)
        let padding = GraphViewport.nodeRadius(at: 1) + 6
        for (member, position) in zip(region.memberIDs, region.memberPositions) {
            #expect(hypot(position.x - anchor.x, position.y - anchor.y) >= 32,
                    "member \(member) is not on a local ring")
            #expect(region.hull.contains(position, padding: padding),
                    "member \(member) sits outside its own group's boundary")
        }

        // Collapse removes the indication again.
        model.toggleGroup("group:session:Session/s1")
        #expect(model.explodedGroupRegions.isEmpty)
    }

    @Test func regionsAreDeterministicAndCheapWithEveryGroupExploded() async {
        // The real graph's shape: 22 session groups, ALL exploded at once.
        let a = await loadedModel()
        await a.setGrouping(.kind) // the fixture's 12 kind groups — explode every one
        for group in a.displayNodes where group.isSuper {
            a.toggleGroup(group.id)
        }
        #expect(a.aggregation.explodedGroupIDs.count == 12)
        let regions = a.explodedGroupRegions
        #expect(regions.count == 12, "every exploded group has a region")
        let anyEmpty = regions.contains { $0.memberPositions.isEmpty }
        #expect(!anyEmpty)

        // Same state built independently → identical regions.
        let b = await loadedModel()
        await b.setGrouping(.kind)
        for group in b.displayNodes where group.isSuper {
            b.toggleGroup(group.id)
        }
        #expect(b.explodedGroupRegions == regions, "deterministic")

        // The pure-geometry stress: 22 groups × 12 members, built twice —
        // O(m log m) per group; the bound is 1000× the expected runtime, so
        // it only trips on a complexity regression, never on machine noise.
        var groupPoints: [[CGPoint]] = []
        for group in 0..<22 {
            groupPoints.append((0..<12).map { member in
                let angle = Double(member) / 12 * 2 * .pi
                return CGPoint(
                    x: 120 * CGFloat(group) + 60 * CGFloat(cos(angle)) + CGFloat((member * 37) % 13),
                    y: 80 * CGFloat(group) + 60 * CGFloat(sin(angle)) + CGFloat((member * 53) % 11)
                )
            })
        }
        let start = Date()
        let first = groupPoints.map { GroupBoundary(points: $0) }
        let elapsed = Date().timeIntervalSince(start)
        #expect(first.count == 22)
        #expect(elapsed < 1, "22 hulls of 12 members took \(elapsed)s — a complexity regression")
        let second = groupPoints.map { GroupBoundary(points: $0.shuffled()) }
        #expect(first == second, "input order never matters")
    }

    @Test func explodingGroupsAddsNoOverlapToTheSeparationMetric() async {
        // The binding is pure decoration UNDER the nodes: exploding ADDS the
        // ring members to the display set (that's the feature), but no node
        // that existed before the explode moves — the readability gate's
        // inputs are untouched by the hulls/spokes.
        let model = await loadedModel()
        await model.setGrouping(.session)
        var before: [String: CGPoint] = [:]
        for node in model.displayNodes {
            if let position = model.position(of: node.id) { before[node.id] = position }
        }
        #expect(!before.isEmpty)

        for group in model.displayNodes where group.isSuper {
            model.toggleGroup(group.id)
        }
        #expect(!model.explodedGroupRegions.isEmpty)
        for (id, position) in before {
            #expect(model.position(of: id) == position,
                    "the visual binding moved \(id) — decoration must not touch layout")
        }
        // And the pre-existing arrangement keeps its readability-gate separation.
        #expect(ReadabilityMetrics.minimumSeparation(positions: before) >= 24)
    }

    @Test func explodedMemberLabelsFollowTheNormalLODPolicy() {
        // The canvas builds label priority from selection/hover/matches plus
        // super-nodes — exploded members are NOT auto-priority, so their
        // labels follow the same progressive reveal as every other node.
        let nodeIDs = [
            "group:session:Session/s1",
            "Activity/a1", "Activity/a2", "Knowledge/k1",
        ]
        let positions: [String: CGPoint] = [
            "group:session:Session/s1": CGPoint(x: 500, y: 400),
            "Activity/a1": CGPoint(x: 560, y: 400),
            "Activity/a2": CGPoint(x: 440, y: 400),
            "Knowledge/k1": CGPoint(x: 500, y: 460),
        ]
        let labels = Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, "label \($0)") })
        let request = LabelPolicy.Request(
            scale: 0.6, // below revealZoom — the default auto-fit zoom
            nodeIDs: nodeIDs,
            labels: labels,
            positions: positions,
            priorityIDs: ["group:session:Session/s1"] // super-nodes only
        )
        #expect(LabelPolicy.visibleIDs(request) == ["group:session:Session/s1"],
                "members hide at fit zoom like every non-priority node")
        // A member the user asked about (selection) is always labeled.
        var selected = request
        selected.priorityIDs = ["group:session:Session/s1", "Activity/a2"]
        #expect(LabelPolicy.visibleIDs(selected).contains("Activity/a2"))
        // Zoomed far in: every member is labeled.
        var zoomed = request
        zoomed.scale = 2
        #expect(LabelPolicy.visibleIDs(zoomed).count == 4)
    }
}
