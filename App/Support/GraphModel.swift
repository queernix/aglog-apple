import Foundation
import Observation
import CoreGraphics

// MARK: - Pure filter/search logic (unit-tested without a view or server)

/// FR-6: time-window + per-type visibility filters.
struct GraphFilters: Equatable, Sendable {
    /// The API `days` window (spec §3.2): All / 7 / 30 / 90.
    enum DaysWindow: Int, CaseIterable, Hashable, Sendable {
        case all = 0
        case week = 7
        case month = 30
        case quarter = 90

        var title: String {
            switch self {
            case .all: "All"
            case .week: "7d"
            case .month: "30d"
            case .quarter: "90d"
            }
        }
    }

    var daysWindow: DaysWindow = .all
    var hiddenTypes: Set<NodeType> = []

    /// `nil` = omit the parameter (server default: all time).
    var daysParameter: Int? { daysWindow == .all ? nil : daysWindow.rawValue }

    func isVisible(_ type: NodeType) -> Bool { !hiddenTypes.contains(type) }

    /// M2.5a (live-user addition): Select All / Deselect All produce the exact
    /// full-set / empty-set states.
    mutating func setAllTypesVisible(_ visible: Bool) {
        hiddenTypes = visible ? [] : Set(NodeType.allCases)
    }
}

/// FR-7: search matches node label/id, case-insensitive substring; the scope is
/// the current filtered graph and it never re-queries.
enum GraphSearch {
    static func matches(_ rawQuery: String, node: GraphNode) -> Bool {
        matches(rawQuery, label: node.label, id: node.id)
    }

    /// Label/id substring match, case-insensitive (the group-by super-node
    /// labels search through this same rule — M2.5a).
    static func matches(_ rawQuery: String, label: String, id: String) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return true }
        return label.lowercased().contains(query)
            || id.lowercased().contains(query)
    }

    /// The set of matching node ids, or `nil` when the query is empty (no dimming).
    static func matchedIDs(in nodes: [GraphNode], query: String) -> Set<String>? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Set(nodes.filter { matches(query, node: $0) }.map(\.id))
    }
}

// MARK: - Graph view model

/// State matrix (loading / empty / populated / failed) + filters + grouping +
/// layout for the graph view. All state is main-actor; the heavy layout
/// computation runs off the main actor (`ForceLayout` is a pure `Sendable`
/// value type).
@MainActor
@Observable
final class GraphModel {
    enum Phase: Equatable {
        case loading
        case empty
        case populated
        case failed(String)
    }

    /// Views build models with a provider (not a captured client) so config-driven
    /// client rebuilds stay visible; tests inject a stub service.
    typealias ServiceProvider = @MainActor () -> any AglogServicing

    private let service: ServiceProvider

    private(set) var phase: Phase = .loading
    /// The last full `/graph` payload (FR-5: view state survives filter errors).
    private(set) var payload: GraphPayload?

    private(set) var layoutPositions: [String: CGPoint] = [:]
    private(set) var layoutConverged = false
    private(set) var layoutIterationsRun = 0
    /// Bumped once per completed layout — a stable change signal for view effects.
    private(set) var layoutEpoch = 0

    var filters = GraphFilters()
    /// FR-7 search text; matching is client-side (never re-queries).
    var searchText = ""
    /// FR-5: session-scoped node repositions from pointer drags.
    private(set) var dragPositions: [String: CGPoint] = [:]

    // MARK: - Scene state hoisted from the view (M2.7)
    //
    // The menu bar (`.commands`) must drive the SAME paths as the on-canvas
    // controls — one source of truth — so the state it needs to reach lives
    // here, not in view-local `@State`. The view keeps only gesture wiring
    // (PanSession, hover, drag classification); every mutation still goes
    // through the `GraphViewport` value below.

    /// THE pan/zoom state — one `GraphViewport` for every input modality:
    /// slider, −/+ buttons, keyboard, wheel, pinch, drag-pan, and now the
    /// View menu (Zoom In/Out, Fit to View, Recenter).
    var viewport = GraphViewport()
    /// Canvas size in screen points (the view's geometry wiring sets it).
    var canvasSize: CGSize?
    /// THE selection (drives the FR-2 inspector; Recenter falls back to it).
    var selection: String?
    /// Inspector presentation (the View menu's Toggle Inspector drives the
    /// same flag as the in-content toggle button).
    var inspectorPresented = false

    // MARK: - Group-by aggregation (M2.5a)

    /// Toolbar "Group by" state (mode + exploded super-nodes).
    private(set) var aggregation = AggregationState()
    /// Bumped once per grouping-mode change — the view re-fits on it.
    private(set) var groupingEpoch = 0
    /// Exploded-group member positions: a local ring around the super-node.
    private var explodedPositions: [String: CGPoint] = [:]

    /// What the canvas renders: individual wire nodes, exploded members, and
    /// labeled super-nodes with counts (draw order: payload order, then
    /// id-sorted groups — deterministic).
    struct DisplayNode: Hashable, Sendable {
        let id: String
        let label: String
        let type: NodeType
        let isSuper: Bool
        let memberCount: Int
    }

    private var fetchGeneration = 0

    init(service: @escaping ServiceProvider) {
        self.service = service
    }

    // MARK: Fetching (FR-6 re-query)

    func load() async { await fetch() }
    func retry() async { await fetch() }

    /// FR-6: the time window re-queries `/api/v1/graph` (API `days` parameter).
    func setTimeWindow(_ window: GraphFilters.DaysWindow) async {
        guard filters.daysWindow != window else { return }
        filters.daysWindow = window
        await fetch()
    }

    // MARK: Type filters (client-side — the API has no type parameter)

    func setTypeVisible(_ type: NodeType, _ visible: Bool) {
        if visible {
            filters.hiddenTypes.remove(type)
        } else {
            filters.hiddenTypes.insert(type)
        }
    }

    /// M2.5a (live-user addition): Select All / Deselect All for the type
    /// filters. Under grouping, membership changes so the aggregated layout
    /// rebuilds; ungrouped, this is a pure client-side toggle.
    func setAllTypesVisible(_ visible: Bool) async {
        filters.setAllTypesVisible(visible)
        await refreshGroupedLayout()
    }

    // MARK: Node drag (FR-5)

    func moveNode(_ id: String, to position: CGPoint) {
        dragPositions[id] = position
    }

    func position(of id: String) -> CGPoint? {
        // Drag overrides win, then exploded-member placements, then the layout.
        dragPositions[id] ?? explodedPositions[id] ?? layoutPositions[id]
    }

    // MARK: Derived view state

    /// Nodes visible under the current type filters (draw order = server order).
    var visibleNodes: [GraphNode] {
        guard let payload else { return [] }
        return payload.nodes.filter { filters.isVisible($0.type) }
    }

    /// Links with BOTH endpoints visible. Links whose endpoints are missing from
    /// the node set at all (spec §3.2 dangling tolerance) drop out here too.
    var visibleLinks: [GraphLink] {
        guard let payload else { return [] }
        let visibleIDs = Set(visibleNodes.map(\.id))
        return payload.links.filter { visibleIDs.contains($0.source) && visibleIDs.contains($0.target) }
    }

    /// The search-matched id set over the currently visible graph (`nil` = no query).
    var matchedNodeIDs: Set<String>? {
        GraphSearch.matchedIDs(in: visibleNodes, query: searchText)
    }

    // MARK: - Group-by display items (M2.5a)

    /// The search-matched DISPLAY id set (`nil` = no query): individual wire
    /// matches plus the super-nodes holding a matched member (a collapsed
    /// group lights up when any member matches; an exploded group's members
    /// dim individually). Group labels/ids match too.
    var matchedDisplayIDs: Set<String>? {
        guard payload != nil else { return nil }
        guard isGrouped else { return matchedNodeIDs }
        guard let wireMatches = GraphSearch.matchedIDs(in: visibleNodes, query: searchText) else { return nil }
        let agg = currentAggregation()
        var result = Set<String>()
        for id in wireMatches {
            if let group = agg.groupOf[id] {
                result.insert(aggregation.isExploded(group) ? id : group)
            } else {
                result.insert(id)
            }
        }
        for group in agg.groups where GraphSearch.matches(searchText, label: group.label, id: group.id) {
            result.insert(group.id)
        }
        return result
    }

    /// What the canvas renders under the current filters + grouping.
    var displayNodes: [DisplayNode] {
        let visible = visibleNodes
        guard isGrouped else {
            return visible.map { DisplayNode(id: $0.id, label: $0.label, type: $0.type, isSuper: false, memberCount: 0) }
        }
        let agg = currentAggregation()
        var nodes: [DisplayNode] = []
        nodes.reserveCapacity(visible.count + agg.groups.count)
        for node in visible {
            // Group members render individually only while their group is
            // exploded (on the local ring); collapsed members are inside the
            // super-node.
            if agg.groupOf[node.id] == nil || aggregation.isExploded(agg.groupOf[node.id]!) {
                nodes.append(DisplayNode(id: node.id, label: node.label, type: node.type, isSuper: false, memberCount: 0))
            }
        }
        for group in agg.groups {
            nodes.append(DisplayNode(
                id: group.id,
                label: group.label,
                type: group.dominantType,
                isSuper: true,
                memberCount: group.memberIDs.count
            ))
        }
        return nodes
    }

    /// Links with both endpoints rendered (rewired to super-nodes when
    /// grouped; intra-group edges drop; exploded groups keep member edges).
    var displayLinks: [GraphLink] {
        guard isGrouped else { return visibleLinks }
        return currentAggregation().links
    }

    /// Switch grouping mode (None/Project/Session/Kind). The reserved
    /// `.semantic` slot is refused; the aggregated super-nodes feed the SAME
    /// ForceLayout; exploded members re-ring around their new anchors.
    func setGrouping(_ mode: GroupByMode) async {
        guard mode.isAvailable, mode != aggregation.mode else { return }
        aggregation.setMode(mode)
        explodedPositions = [:]
        await runLayout(generation: fetchGeneration)
        groupingEpoch += 1
    }

    /// Rebuild the aggregated layout after a filter change (group membership
    /// derives from the VISIBLE graph). No-op when not grouped.
    func refreshGroupedLayout() async {
        guard isGrouped else { return }
        await runLayout(generation: fetchGeneration)
    }

    /// Double-click a super-node: explode (members appear on a local ring
    /// around it) ⇄ collapse. No relayout — positions stay put.
    func toggleGroup(_ groupID: String) {
        guard isGrouped, payload != nil else { return }
        let agg = currentAggregation()
        guard let group = agg.groups.first(where: { $0.id == groupID }) else { return }
        if aggregation.isExploded(groupID) {
            aggregation.collapse(groupID)
            for member in group.memberIDs {
                explodedPositions[member] = nil
            }
        } else {
            aggregation.explode(groupID)
            rebuildExplodedPositions()
        }
    }

    /// Is this display id a super-node?
    func isGroupNode(_ id: String) -> Bool {
        isGrouped && id.hasPrefix(NodeGroup.idPrefix)
    }

    /// Clicking a super-node selects its representative member (deterministic:
    /// first by sorted id) so the FR-2 inspector keeps working on real
    /// documents. Plain ids pass through.
    func selectableID(for displayID: String) -> String {
        guard isGroupNode(displayID),
              let group = currentAggregation().groups.first(where: { $0.id == displayID })
        else { return displayID }
        return group.memberIDs.first ?? displayID
    }

    /// The super-node containing this member, if grouped.
    func groupID(containing memberID: String) -> String? {
        guard isGrouped else { return nil }
        return currentAggregation().groupOf[memberID]
    }

    /// Recenter target for the current selection: the selection's position, or
    /// — when the selection is folded into a collapsed super-node — the
    /// super-node's position. `nil` lets the view fall back to the centroid.
    func recenterTarget(forSelection selection: String?) -> CGPoint? {
        guard let selection else { return nil }
        if let position = position(of: selection) { return position }
        if let group = groupID(containing: selection), !aggregation.isExploded(group) {
            return position(of: group)
        }
        return nil
    }

    /// M2.8 evidence: every viewport mutation lands in the trace with the
    /// source that caused it (`viewport src=… before=… after=…`) — the
    /// sibling-path detector: an unexpected mutator between drag events
    /// shows up with its own src tag.
    private func traceViewport(_ source: String, _ before: GraphViewport) {
        AglogTrace.event(
            "viewport",
            "src=\(source)",
            "before=\(AglogTrace.vp(before))",
            "after=\(AglogTrace.vp(viewport))"
        )
    }

    // MARK: - Viewport commands (M2.7: the ONE path the canvas controls,
    // keyboard shortcuts, and the View menu all drive)

    /// True when there is data to operate on — the menu bar's honest-disabled
    /// rule (zoom/fit/recenter/filter/group items stay VISIBLE but disabled).
    var hasPayload: Bool { payload != nil }

    /// Zoom In (⌘+): one step around the canvas center.
    func zoomIn() {
        setZoomScale(viewport.scale * GraphViewport.zoomStepFactor)
    }

    /// Zoom Out (⌘−): one step around the canvas center.
    func zoomOut() {
        setZoomScale(viewport.scale / GraphViewport.zoomStepFactor)
    }

    /// Absolute zoom (slider/−+/keyboard/menu) around the canvas center + clamp.
    func setZoomScale(_ target: CGFloat) {
        guard let size = canvasSize else { return }
        let before = viewport
        viewport = viewport
            .zoomed(toScale: target, around: CGPoint(x: size.width / 2, y: size.height / 2))
            .clamped(contentBounds: contentBounds, in: size)
        traceViewport("control", before)
    }

    /// Pointer-anchored zoom (wheel, pinch) + clamp: the content always stays
    /// reachable after zoom. `source` tags the trace so the evidence log can
    /// tell a wheel zoom from a pinch (the sibling-path detector).
    func zoom(by factor: CGFloat, around anchor: CGPoint, source: String = "wheel-zoom") {
        guard let size = canvasSize else { return }
        let before = viewport
        viewport = viewport
            .zoomed(by: factor, around: anchor)
            .clamped(contentBounds: contentBounds, in: size)
        traceViewport(source, before)
    }

    /// ⌘+wheel pan: 1:1 with rubber-band clamping. (Drag-pan goes through the
    /// view's `PanSession` seam, which produces the updated viewport directly.)
    func pan(by delta: CGSize) {
        let before = viewport
        viewport = viewport.panned(by: delta, rubberBanding: contentBounds, in: canvasSize ?? .zero)
        traceViewport("wheel-pan", before)
    }

    /// Plain wheel = ZOOM (maps-app convention); ⌘+wheel = pan.
    func handleWheel(delta: CGPoint, location: CGPoint, commandPressed: Bool) {
        if commandPressed {
            pan(by: CGSize(width: delta.x, height: delta.y))
        } else {
            let factor = pow(
                GraphViewport.wheelZoomStep,
                -delta.y / GraphViewport.wheelNotchPoints
            )
            zoom(by: factor, around: location)
        }
    }

    /// Fit to View (⌘0): the scale-reset counterpart to Recenter. Returns
    /// whether a fit was applied — the view's once-per-picture auto-fit
    /// latches on it (retries until the canvas has a size).
    @discardableResult
    func fitToView() -> Bool {
        guard let size = canvasSize else { return false }
        let bounds = contentBounds
        guard bounds.width > 0, bounds.height > 0 else { return false }
        let before = viewport
        viewport = GraphViewport.fitting(contentBounds: bounds, in: size)
        traceViewport("fit", before)
        return true
    }

    /// Recenter (⇧⌘R): on `target` when given (the context menu's Recenter
    /// Here), else the current selection (falling back from a collapsed-group
    /// member to its super-node), else the graph centroid — at the CURRENT
    /// zoom. Returns whether the move was applied.
    @discardableResult
    func recenter(on target: CGPoint? = nil) -> Bool {
        guard let size = canvasSize else { return false }
        let bounds = contentBounds
        guard bounds.width > 0 || bounds.height > 0 else { return false }
        let point = target
            ?? recenterTarget(forSelection: selection)
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let before = viewport
        viewport = viewport
            .centered(on: point, in: size)
            .clamped(contentBounds: bounds, in: size)
        traceViewport("recenter", before)
        return true
    }

    /// Refresh Graph (⌘R): the same fetch path the banners' Retry drives.
    func refresh() async {
        await fetch()
    }

    /// The content bounds in graph space (what fit/recenter/clamp measure) —
    /// M2.7: moved from the view so the model's zoom/fit/recenter paths and
    /// the view's pan clamping measure the SAME bounds.
    var contentBounds: CGRect {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for node in displayNodes {
            guard let position = position(of: node.id) else { continue }
            minX = min(minX, position.x); maxX = max(maxX, position.x)
            minY = min(minY, position.y); maxY = max(maxY, position.y)
        }
        guard minX <= maxX, minY <= maxY else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: - Exploded-group visual binding (M2.7)

    /// What the canvas draws for each EXPLODED group — the hull + spokes that
    /// make the grouping visible beyond member proximity (USER-DIRECTED
    /// 2026-12-02). One region per exploded group with an anchor position;
    /// members without positions don't render and don't join the boundary.
    struct ExplodedGroupRegion: Equatable, Sendable {
        let groupID: String
        /// The super-node's current position (spokes start here).
        let superNodePosition: CGPoint
        /// Positioned members in the group's deterministic member order —
        /// spokes draw super-node → member in this order.
        let memberIDs: [String]
        let memberPositions: [CGPoint]
        /// The convex hull of the member positions (graph space).
        let hull: GroupBoundary
        /// The color the region renders in (the group's dominant member type).
        let colorType: NodeType
    }

    /// All exploded groups' regions, deterministic. Cheap with EVERY group
    /// exploded: hulls are O(m log m) per group — 22 groups is trivial.
    var explodedGroupRegions: [ExplodedGroupRegion] {
        guard isGrouped, payload != nil else { return [] }
        var regions: [ExplodedGroupRegion] = []
        let agg = currentAggregation()
        for group in agg.groups where aggregation.isExploded(group.id) {
            guard let anchor = dragPositions[group.id] ?? layoutPositions[group.id] else { continue }
            var ids: [String] = []
            var points: [CGPoint] = []
            for member in group.memberIDs {
                if let position = position(of: member) {
                    ids.append(member)
                    points.append(position)
                }
            }
            guard let hull = GroupBoundary(points: points) else { continue }
            regions.append(ExplodedGroupRegion(
                groupID: group.id,
                superNodePosition: anchor,
                memberIDs: ids,
                memberPositions: points,
                hull: hull,
                colorType: group.dominantType
            ))
        }
        return regions
    }

    private var isGrouped: Bool {
        aggregation.mode.isAvailable && aggregation.mode != .none
    }

    /// The current aggregation over the visible graph (cheap linear build;
    /// recomputed per access like the filter-derived view state).
    private func currentAggregation() -> GraphAggregation {
        guard isGrouped, let payload else {
            return GraphAggregation(groups: [], individualIDs: [], links: [], groupOf: [:])
        }
        return GraphAggregation.build(nodes: visibleNodes, links: payload.links, state: aggregation)
    }

    // MARK: - Internals

    private func fetch() async {
        fetchGeneration += 1
        let generation = fetchGeneration
        phase = .loading
        do {
            let graph = try await service().graph(days: filters.daysParameter, project: nil)
            guard generation == fetchGeneration else { return } // superseded by a newer filter change
            payload = graph
            if graph.isEmpty {
                layoutPositions = [:]
                layoutConverged = false
                layoutIterationsRun = 0
                explodedPositions = [:]
                phase = .empty
                return
            }
            phase = .populated
            // Layout off the main actor (NFR-1: the UI stays responsive while
            // stabilizing; ForceLayout is Sendable so this is data-race-free).
            await runLayout(generation: generation)
        } catch {
            guard generation == fetchGeneration else { return }
            phase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// Run (or re-run) the force layout over the CURRENT render set: all wire
    /// nodes ungrouped (positions exist even for type-hidden ones), or the
    /// aggregated super-node graph when grouped — fewer nodes, even cleaner.
    private func runLayout(generation: Int) async {
        guard let payload else { return }
        var ids: [String]
        var edges: [ForceLayout.LayoutLink]
        if isGrouped {
            let agg = currentAggregation()
            ids = agg.individualIDs + agg.groups.map(\.id)
            edges = agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) }
        } else {
            ids = payload.nodes.map(\.id)
            edges = payload.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) }
        }
        guard !ids.isEmpty else {
            layoutPositions = [:]
            layoutConverged = false
            layoutIterationsRun = 0
            rebuildExplodedPositions()
            layoutEpoch += 1
            return
        }
        let layout = ForceLayout(
            nodes: ids.map { ForceLayout.LayoutNode(id: $0) },
            links: edges,
            seed: 0
        )
        let result = await Task.detached(priority: .userInitiated) {
            layout.compute()
        }.value
        guard generation == fetchGeneration else { return }
        layoutPositions = result.positions
        layoutConverged = result.converged
        layoutIterationsRun = result.iterationsRun
        rebuildExplodedPositions()
        layoutEpoch += 1
    }

    /// Recompute every exploded group's member ring around the super-node's
    /// CURRENT position (drag overrides and the latest layout both count).
    private func rebuildExplodedPositions() {
        guard isGrouped else {
            explodedPositions = [:]
            return
        }
        var rebuilt: [String: CGPoint] = [:]
        for group in currentAggregation().groups where aggregation.isExploded(group.id) {
            guard let anchor = dragPositions[group.id] ?? layoutPositions[group.id] else { continue }
            for (member, position) in GraphAggregation.explodedMemberPositions(group: group, around: anchor) {
                rebuilt[member] = position
            }
        }
        explodedPositions = rebuilt
    }
}
