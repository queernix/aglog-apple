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

    /// The layout input a fetch or grouping change may reuse.
    /// `.automatic` skips an unchanged topology and preserves positions
    /// for additive updates; `.recompute` is reserved for an explicit
    /// layout-parameter change (the distribution method, the engine
    /// selection) that must re-run the same topology.
    ///
    /// P2 adds the two fetch-context strategies: `.anchored` (the
    /// live-refresh path) prefers an ANCHORED refinement over the full
    /// engine for any ungrouped atlas topology change, and `.full` (the
    /// non-fill fetch paths: initial load, ⌘R, project/time-window
    /// changes) always re-runs the engine — safe for the mental map
    /// because both engines are deterministic (an unchanged topology
    /// yields byte-identical positions).
    private enum LayoutStrategy {
        case automatic
        case recompute
        case anchored
        case full
    }

    private enum LayoutUpdate: Equatable {
        case unchanged
        case incremental
        case full
        case empty
    }

    /// Canonical identity of the exact input ForceLayout consumed: effective
    /// grouping mode + sorted unique ids + sorted unique undirected edge
    /// pairs. ForceLayout itself sorts/dedupes ids, drops dangling/self-loop
    /// edges, and treats edges as undirected, so the signature canonicalizes
    /// the same way — two payloads with the same layout topology compare
    /// equal regardless of server ordering.
    private struct LayoutTopology: Equatable {
        struct Edge: Hashable, Comparable {
            let source: String
            let target: String

            static func < (lhs: Edge, rhs: Edge) -> Bool {
                lhs.source != rhs.source
                    ? lhs.source < rhs.source
                    : lhs.target < rhs.target
            }
        }

        let mode: GroupByMode
        let ids: [String]
        let edges: [Edge]

        init(mode: GroupByMode, ids: [String], links: [ForceLayout.LayoutLink]) {
            self.mode = mode
            let sortedIDs = Array(Set(ids)).sorted()
            self.ids = sortedIDs
            let validIDs = Set(sortedIDs)
            var uniqueEdges = Set<Edge>()
            for link in links {
                guard validIDs.contains(link.source),
                      validIDs.contains(link.target),
                      link.source != link.target
                else { continue }
                let edge = link.source < link.target
                    ? Edge(source: link.source, target: link.target)
                    : Edge(source: link.target, target: link.source)
                uniqueEdges.insert(edge)
            }
            self.edges = uniqueEdges.sorted()
        }
    }

    /// Views build models with a provider (not a captured client) so config-driven
    /// client rebuilds stay visible; tests inject a stub service.
    typealias ServiceProvider = @MainActor () -> any AglogServicing

    private let service: ServiceProvider

    /// M2.12: the revision pin every document-backed fetch carries (`nil` =
    /// live/head). Wired by the app to `HistoryModel.pinnedRef`; tests
    /// inject a controllable closure. ALSO the live-only gate for Semantic
    /// grouping (spec §3.2: `/cluster` rejects `ref` — the vector index has
    /// no historical state).
    private let revisionRef: () -> String?

    private(set) var phase: Phase = .loading {
        didSet { onDidSetPhase?(phase) }
    }
    /// Synchronous post-mutation phase observer for tests that must prove a
    /// phase/content invariant at the exact publish point (no timing polls).
    @ObservationIgnored var onDidSetPhase: ((Phase) -> Void)?
    /// The last full `/graph` payload (FR-5: view state survives filter errors).
    private(set) var payload: GraphPayload?
    /// The active project filter (FR-1: selecting a sidebar project re-queries
    /// the graph with the API `project` parameter; `nil` = All Projects).
    private(set) var projectID: String?

    private(set) var layoutPositions: [String: CGPoint] = [:]
    private(set) var layoutConverged = false
    private(set) var layoutIterationsRun = 0
    /// Bumped once per completed layout — a stable change signal for view effects.
    private(set) var layoutEpoch = 0
    /// Canonical input of the layout currently in `layoutPositions`.
    private var layoutTopology: LayoutTopology?

    // MARK: - Engine selection + anchored-increment state (P2)
    //
    // The UNGROUPED layout engine (grouped layouts stay on the
    // ForceLayout + distribution-arrangement pipeline — P3 does hull
    // overlays): "atlas" (default) or "frGrid", persisted through
    // AppConfig's coercion discipline (unknown → default; the P4 menu
    // writes this seam). The atlas working state below is what makes the
    // ANCHORED incremental updates possible: the engine's pre-normalization
    // positions and its working→canvas fit survive between refreshes, so
    // a live update can refine in place instead of re-running the engine.

    /// The active ungrouped engine id (coerced; `LayoutEngineSelection`).
    private(set) var layoutEngineID: String
    /// Persists the engine choice (wired to AppConfig by the app; tests inject).
    private let persistLayoutEngine: ((String) -> Void)?
    /// The last atlas run's WORKING-scale positions (the anchored-increment
    /// contract: refinement seeds from these, never from canvas positions,
    /// which fills/aspect maps have transformed).
    private var layoutWorkingPositions: [String: CGPoint] = [:]
    /// The last atlas run's working→canvas fit. An anchored refinement maps
    /// its result through THIS map, so the canvas frame persists across
    /// live updates (no re-fit, no fill).
    private var layoutNormalization: AtlasNormalization?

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

    // MARK: - Inspector tiers (M2.6 — plan Task 21 Step 2c)
    //
    // Tier 1 (transient anchored popover): click a node → compact summary
    // bubble anchored at the node; auto-dismisses on outside interaction;
    // its ONLY navigation affordance escalates (the ANCHOR-DIVERGENCE RULE:
    // the popover never hosts drill-down — the arrow must never point at a
    // node the content no longer describes).
    // Tier 2 (docked inspector): receives escalations; `inspectorPresented`.
    // Tier 3 (pop-out panel): `inspectorPanelVisible` — the same selection
    // studied in a utility window (opening it hides the docked column: the
    // two surfaces are two presentations of ONE selection; keeping both
    // would duplicate the same study surface).

    /// The wire node the Tier-1 popover describes (`nil` = no popover).
    /// Super-nodes quick-look their representative member (the same
    /// deterministic rule as selection).
    private(set) var quickLookID: String?
    /// The DISPLAY id the popover anchors to — the clicked item itself (a
    /// collapsed super-node's representative has no position; the arrow
    /// points at what the user clicked).
    private(set) var quickLookAnchorID: String?
    /// The popover's fetched `/doc` (nil while loading or on failure —
    /// the identity/degree rows render from the payload alone).
    private(set) var quickLookDocument: AglogDocument?
    /// True when the popover's document fetch failed (retryable by
    /// re-clicking the node).
    private(set) var quickLookLoadFailed = false
    private var quickLookGeneration = 0

    /// True while the pop-out inspector panel (Tier 3) is on screen. Opening
    /// the panel hides the docked column — the two surfaces are ALTERNATIVES
    /// (two presentations of one truth); closing the panel does NOT auto
    /// re-dock — Toggle Inspector (⌘I) is the one-action way back.
    private(set) var inspectorPanelVisible = false

    /// Presents the Tier-1 popover for a display id (node or super-node).
    /// The click STILL drives the shared selection (the docked/panel
    /// surfaces follow it when presented); presenting them is the deliberate
    /// escalate act.
    func presentQuickLook(for displayID: String) {
        let id = selectableID(for: displayID)
        selection = id
        quickLookID = id
        quickLookAnchorID = displayID
        quickLookDocument = nil
        quickLookLoadFailed = false
        Task { await loadQuickLookDocument() }
    }

    /// Dismiss the Tier-1 popover (outside interaction, node folded away,
    /// surface change, explode intent).
    func dismissQuickLook() {
        quickLookID = nil
        quickLookAnchorID = nil
        quickLookDocument = nil
        quickLookLoadFailed = false
        quickLookGeneration += 1
    }

    /// Tier 2 escalation — the ONE navigation path beyond the quick-look
    /// summary (the popover's "Open in Inspector" and the context menu's
    /// "Inspect" both land here): select the node and present the study
    /// surface — the docked column, or the panel when it is the active
    /// surface (it already studies the same selection).
    func inspect(_ displayID: String) {
        selection = selectableID(for: displayID)
        dismissQuickLook()
        // FR-11 anchored reveal: selecting alone leaves the node wherever the
        // current pan/zoom put it — center it at the CURRENT zoom (no fit,
        // no zoom change). No canvas (tests/previews) is an honest no-op.
        recenter()
        if inspectorPanelVisible { return }
        inspectorPresented = true
    }

    /// FR-11 "Show in Graph": an ANCHORED cross-project reveal. Sets the
    /// graph's project scope (the caller passes the derived project for
    /// project-scoped nodes, `nil`/empty for All Projects/global nodes),
    /// awaits the load, selects the node, recenters on it, and opens the
    /// inspector. If the node is absent from that project's payload (a
    /// concept not linked there, say), falls back to All Projects and
    /// repeats — never a silent wrong-project landing.
    func reveal(id: String, projectID: String?) async {
        let requestedProject = (projectID?.isEmpty == false) ? projectID : nil
        var resolvedProject = requestedProject
        self.projectID = requestedProject
        await load()
        var found = payload?.nodes.contains { $0.id == id } ?? false
        if !found, requestedProject != nil {
            resolvedProject = nil
            self.projectID = nil
            await load()
            found = payload?.nodes.contains { $0.id == id } ?? false
        }
        AglogTrace.event(
            "knowledge_reveal",
            "id=\(id)",
            "requested_project=\(requestedProject ?? "all")",
            "resolved_project=\(resolvedProject ?? "all")",
            "found=\(found ? 1 : 0)"
        )
        guard found else { return }
        selection = id
        dismissQuickLook()
        inspectorPresented = true
        recenter()
    }

    /// The Tier-1 popover's escalate affordance (anchor-divergence rule:
    /// navigation beyond the summary escalates — never drills in place).
    func escalateFromQuickLook() {
        guard let id = quickLookID else { return }
        inspect(id)
    }

    /// Opens (or focuses) the Tier-3 panel and hides the docked column —
    /// the surfaces are alternatives studying the SAME selection.
    func showInspectorPanel() {
        openInspectorPanel?()
        inspectorPresented = false
    }

    /// Wired by ContentView (a View can capture `openWindow`; `.commands`
    /// cannot reach the environment) and by the panel's own view lifecycle.
    var openInspectorPanel: (() -> Void)?

    /// The panel view marks its window's presence (onAppear/onDisappear).
    func setInspectorPanelVisible(_ visible: Bool) {
        inspectorPanelVisible = visible
    }

    /// Wire degree of a node (how many links touch it) — the Tier-1
    /// popover's connectivity row.
    func degree(of id: String) -> Int {
        guard let payload else { return 0 }
        return payload.links.filter { $0.source == id || $0.target == id }.count
    }

    /// The popover's `/doc` fetch (one HTTP call, both representations —
    /// the same pattern the inspector uses). Generation-guarded so a
    /// dismissed or re-targeted popover's late result never lands.
    /// M2.12: the read carries the current revision pin (pinned mode
    /// quick-looks the document AT that commit).
    private func loadQuickLookDocument() async {
        guard let id = quickLookID else { return }
        quickLookGeneration += 1
        let generation = quickLookGeneration
        do {
            let raw = try await service().rawDocument(id: id, ref: revisionRef())
            let document = try JSONDecoder().decode(AglogDocument.self, from: raw)
            guard generation == quickLookGeneration, quickLookID == id else { return }
            quickLookDocument = document
            quickLookLoadFailed = false
        } catch {
            guard generation == quickLookGeneration, quickLookID == id else { return }
            quickLookLoadFailed = true
        }
    }

    /// The context menu's Copy JSON (M2.12: moved here from the view so the
    /// read carries the current revision pin — the FR-21 verbatim `/doc`
    /// payload at the commit the user is viewing, exactly what the
    /// inspector's Copy JSON would ship).
    func copyRawJSON(for id: String) async {
        if let raw = try? await service().rawDocument(id: id, ref: revisionRef()) {
            PasteboardWriter.copy(String(decoding: raw, as: UTF8.self))
        }
    }

    // MARK: - Group-by aggregation (M2.5a)

    /// Toolbar "Group by" state (mode + exploded super-nodes).
    private(set) var aggregation = AggregationState()
    /// Bumped once per grouping-mode change — the view re-fits on it.
    private(set) var groupingEpoch = 0
    /// Exploded-group member positions: a local ring around the super-node.
    private(set) var explodedPositions: [String: CGPoint] = [:]
    /// The super-node anchor each exploded group's member positions were
    /// last rebuilt around. A rebuild translates existing members by the
    /// anchor delta (a rigid move) and places only genuinely new members,
    /// so an unchanged anchor means byte-identical member positions.
    private var explodedAnchors: [String: CGPoint] = [:]

    // MARK: - Semantic grouping state (M2.6)

    /// The persisted neighbor count (0 = Default → omit `k`, the server's
    /// own default, spec §3.2). Wired to `AppConfig.semanticK` by the app.
    private(set) var semanticK: Int
    /// Persists `semanticK` (wired to AppConfig by the app; tests inject).
    private let persistSemanticK: ((Int) -> Void)?

    /// The current `/api/v1/cluster` assignments (node id → cluster id) —
    /// the LAST successful fetch; empty until semantic mode is entered.
    private var clusterAssignments: [String: String] = [:]
    /// The last clustering's server-side counts (surface/testing).
    private(set) var semanticClusterCounts: ClusterCounts?

    // MARK: - Distribution method (M2.11, plan Step 2e)

    /// The persisted distribution-method choice — Strict Bands / Force Only
    /// / Auto (USER-DIRECTED 2026-12-03: "perhaps a selectable distribution
    /// method and/or some sort of heuristic…"). Wired to `AppConfig` by the
    /// app (the same pattern as `semanticK`); tests inject. Grouped layouts
    /// only — ungrouped stay the plain force layout.
    private(set) var distributionMethod: DistributionMethod
    /// Persists `distributionMethod` (wired to AppConfig by the app; tests inject).
    private let persistDistributionMethod: ((DistributionMethod) -> Void)?
    /// The method the LAST GROUPED layout actually applied. Auto resolves to
    /// the per-payload winner, so THIS is what the trace's `pick=` field
    /// records (the auditable selection) and what tests assert. `nil` while
    /// ungrouped (no distribution in play).
    private(set) var appliedDistributionMethod: DistributionMethod?
    /// Non-nil when the last semantic fetch failed — surfaced INLINE near the
    /// Group-by control (friendly error, never a crash; the mode stays on
    /// its previous setting and the item stays retryable).
    private(set) var groupingError: String?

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

    init(
        service: @escaping ServiceProvider,
        semanticK: Int = 0,
        persistSemanticK: ((Int) -> Void)? = nil,
        distributionMethod: DistributionMethod = .defaultMethod,
        persistDistributionMethod: ((DistributionMethod) -> Void)? = nil,
        layoutEngineID: String = LayoutEngineSelection.defaultID,
        persistLayoutEngine: ((String) -> Void)? = nil,
        revisionRef: @escaping () -> String? = { nil }
    ) {
        self.service = service
        self.revisionRef = revisionRef
        self.semanticK = max(0, semanticK)
        self.persistSemanticK = persistSemanticK
        self.distributionMethod = distributionMethod
        self.persistDistributionMethod = persistDistributionMethod
        self.layoutEngineID = LayoutEngineSelection.coerce(layoutEngineID)
        self.persistLayoutEngine = persistLayoutEngine
    }

    // MARK: Fetching (FR-6 re-query)

    func load() async { await fetch() }
    func retry() async { await fetch() }

    /// M2.12 live-update refresh (plan Step 2f): re-fetch at the CURRENT
    /// revision pin WITHOUT the loading-state flip — the current picture
    /// stays on screen until the new payload lands (phase is preserved
    /// whenever a payload exists), then the fill transform re-covers the
    /// visible viewport rect at the CURRENT zoom and pan. The viewport
    /// VALUE is never touched (the fill-view invariants: NO auto-fit on
    /// refresh — ⌘0 Fit and explicit Recenter stay the only viewport-moving
    /// commands). `source` tags the `grouping_epoch` trace line so the
    /// sibling-path detector can tell a live-update fill
    /// (`src=live-refresh`) from a history pin/unpin fill (`src=history`).
    func refreshInPlace(source: String) async {
        await fetch(preservingPhase: true, fillSource: source)
    }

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

    /// Switch grouping mode (None/Project/Session/Kind/Semantic — M2.6
    /// enables the server-backed semantic mode). Semantic FETCHES the
    /// cluster assignments FIRST: on failure the mode stays where it was
    /// and `groupingError` carries the friendly message (spec §3.2: the
    /// no-vector-stack 500 `server_error` is surfaced, not crashed). The
    /// aggregated super-nodes feed the SAME ForceLayout; exploded members
    /// re-ring around their new anchors.
    ///
    /// M2.12 — SEMANTIC IS LIVE-ONLY (spec §3.2 *Revision pinning*:
    /// `/cluster` rejects `ref` loudly with 400 because the vector index
    /// has no historical state). While a revision is pinned the mode is
    /// REFUSED with an inline notice instead of attempted: the client has
    /// no embeddings to re-cluster with, and silently falling back to the
    /// cached HEAD assignments would mislabel the pinned graph — refusal
    /// is the only honest answer (see `HistoryModel`'s header for the
    /// full decision record). A successful switch to any mode clears a
    /// stale grouping error (the user moved on from the failure).
    ///
    /// GROUP-BY FILLS THE VIEW AT THE CURRENT ZOOM (USER-DIRECTED
    /// 2026-12-02, plan Step 2d): the fresh layout's raw coordinates have
    /// nothing to do with the user's current view, but instead of the old
    /// zoom-to-fit jump, `fillVisibleViewport` transforms the new positions
    /// to COVER the visible viewport rect at the CURRENT zoom and pan —
    /// the viewport value itself is never touched (no `viewport src=fit`
    /// trace line on grouping epochs; the `grouping_epoch` event carries
    /// the unchanged viewport as the honest record).
    func setGrouping(_ mode: GroupByMode) async {
        guard mode != aggregation.mode else { return }
        if mode == .semantic {
            if revisionRef() != nil {
                groupingError = "Semantic grouping is unavailable while viewing history — the vector index has no historical state. Return to Latest to group semantically."
                return
            }
            guard await loadSemanticAssignments() else { return }
        }
        groupingError = nil
        aggregation.setMode(mode, assignments: clusterAssignments)
        explodedPositions = [:]
        explodedAnchors = [:]
        await runLayout(generation: fetchGeneration)
        fillVisibleViewport(mode: mode, source: "grouping")
        groupingEpoch += 1
    }

    /// The k control (Group-by menu's k submenu): persists, and re-fetches +
    /// re-groups when semantic mode is ACTIVE. Values ≤ 0 mean Default.
    func setSemanticK(_ k: Int) async {
        let clamped = max(0, k)
        guard clamped != semanticK else { return }
        semanticK = clamped
        persistSemanticK?(clamped)
        groupingError = nil
        guard aggregation.mode == .semantic, payload != nil else { return }
        if await loadSemanticAssignments() {
            explodedPositions = [:]
            explodedAnchors = [:]
            await runLayout(generation: fetchGeneration)
            fillVisibleViewport(mode: .semantic, source: "grouping")
            groupingEpoch += 1
        }
    }

    /// The k value sent on the wire (`nil` = omit the parameter → the
    /// server's default 5, spec §3.2).
    var semanticKParameter: Int? { semanticK > 0 ? semanticK : nil }

    /// Fetch `/api/v1/cluster` for the current k. On success updates the
    /// cached assignments (and, when semantic mode is already active, the
    /// live aggregation state — explosions preserved) and clears the error;
    /// on failure sets the friendly inline error and returns false (the
    /// caller leaves the mode alone).
    @discardableResult
    private func loadSemanticAssignments() async -> Bool {
        do {
            let response = try await service().cluster(k: semanticKParameter)
            clusterAssignments = response.assignments
            semanticClusterCounts = response.counts
            aggregation.updateClusterAssignments(response.assignments)
            groupingError = nil
            return true
        } catch {
            groupingError = "Semantic grouping is unavailable — \(AglogErrorDescription.describe(error))"
            return false
        }
    }

    /// The inline error banner's Retry: re-attempt the semantic fetch and,
    /// when the mode was never entered (the failure pre-switch), complete
    /// the mode switch. Already-active mode just re-groups on success.
    /// M2.12: a no-op while a revision is pinned — the pinned refusal is a
    /// NOTICE, not a retryable failure (retrying would fetch HEAD
    /// assignments for a pinned graph; "Return to Latest" is the honest
    /// exit, and the notice says so).
    func retrySemanticGrouping() async {
        guard groupingError != nil, revisionRef() == nil else { return }
        guard await loadSemanticAssignments() else { return }
        guard aggregation.mode != .semantic else { return }
        groupingError = nil
        aggregation.setMode(.semantic, assignments: clusterAssignments)
        explodedPositions = [:]
        explodedAnchors = [:]
        await runLayout(generation: fetchGeneration)
        fillVisibleViewport(mode: .semantic, source: "grouping")
        groupingEpoch += 1
    }

    // MARK: - Distribution selector + refit (M2.11, plan Step 2e)

    /// The Distribution selector (USER-DIRECTED 2026-12-03: "perhaps a
    /// selectable distribution method and/or some sort of heuristic to
    /// automatically try to choose an optimal display?"): persists the
    /// choice (AppConfig, the same pattern as semanticK) and — while a
    /// GROUPED layout is showing — re-applies the arrangement through the
    /// SAME `runLayout` path (one source of truth; Auto re-resolves on the
    /// current payload). Ungrouped: persist only (the method is inert
    /// there — no epoch, no relayout).
    func setDistributionMethod(_ method: DistributionMethod) async {
        guard method != distributionMethod else { return }
        distributionMethod = method
        persistDistributionMethod?(method)
        guard isGrouped, payload != nil else { return }
        await runLayout(generation: fetchGeneration, strategy: .recompute)
        fillVisibleViewport(mode: aggregation.mode, source: "grouping")
        groupingEpoch += 1
    }

    /// The UNGROUPED layout engine seam (P2 of the layout redesign; the P4
    /// menu surface drives this — a simple setter now, no UI yet): coerces
    /// the id (`LayoutEngineSelection` — unknown → default), persists the
    /// COERCED value, drops the previous engine's working state (the
    /// atlas anchors belong to the atlas run that produced them), and
    /// re-runs the layout through the same `runLayout` path (one source
    /// of truth). Grouped layouts ignore the engine id (the super-node
    /// graph stays on the ForceLayout + distribution pipeline); the
    /// re-run still applies so the epoch signal fires.
    func setLayoutEngine(_ id: String) async {
        let coerced = LayoutEngineSelection.coerce(id)
        guard coerced != layoutEngineID else { return }
        layoutEngineID = coerced
        persistLayoutEngine?(coerced)
        // The working state is engine-owned; a switch restarts from a full run.
        layoutWorkingPositions = [:]
        layoutNormalization = nil
        guard payload != nil else { return }
        await runLayout(generation: fetchGeneration, strategy: .recompute)
    }

    /// Refit Distribution (⇧⌘F, USER-DIRECTED 2026-12-03: "an option (with
    /// shortcut) to refit the distribution to the current zoom level"):
    /// re-apply the fill transform at the CURRENT zoom and pan — the
    /// fill-view rule as an EXPLICIT user action. The viewport VALUE is
    /// never touched (⌘0 Fit stays the scale-reset; the automatic on-change
    /// path is untouched), and the `grouping_epoch` trace line this emits
    /// carries `src=control-refit` so the sibling-path detector can tell a
    /// user refit from an automatic epoch. Honest no-op without a payload
    /// (the menu item disables on the same rule).
    func refitDistribution() {
        guard payload != nil else { return }
        fillVisibleViewport(mode: aggregation.mode, source: "control-refit")
    }

    // MARK: - Fill-the-visible-viewport (M2.6, user-directed 2026-12-02)

    /// Transform the freshly laid-out positions so the aggregated content
    /// COVERS the visible viewport rect at the CURRENT zoom and pan:
    /// uniform cover-scale (fills both axes — the overflowing axis crops
    /// beyond the edges; the visible area stays fully used), centered on
    /// the visible rect's center. The viewport VALUE never mutates here —
    /// Fit (⌘0) and Recenter stay the only paths that move it on purpose,
    /// and the trace's `grouping_epoch` line records the unchanged viewport
    /// as the honest no-fit proof.
    ///
    /// M2.12+aspect (2026-12-03, the fill-view bug): the ARRANGEMENT now
    /// carries the visible rect's aspect (`runLayout` passes canvas w/h —
    /// see ASPECT-NATIVE OUTPUT), so the cover-scale here maps the cloud
    /// on with (nearly) no crop — the mass lands inside the view instead of
    /// spilling past the overflowing axis.
    ///
    /// M2.11: `source` tags the trace line (`src=`) — the automatic
    /// grouping paths emit `src=grouping`; the explicit ⇧⌘F Refit command
    /// emits `src=control-refit` (the sibling-path detector stays honest).
    /// The line also carries the distribution fields: `dist=` the SELECTED
    /// method (`na` when ungrouped — no distribution in play) and — under
    /// Auto — `pick=` the per-payload winner the heuristic chose, so the
    /// selection is auditable end to end.
    /// The fill×fit safety headroom: a fill may take the required fit scale
    /// DOWN TO the floor, never onto it — 1% keeps ⌘0 genuinely able to
    /// show the whole graph under CGFloat rounding at the guard's
    /// boundary (a fill of factor s makes the required fit scale
    /// `required/s`, so the boundary fill is exactly
    /// `required/minimumScale`).
    private static let fillFitSafetyMargin: CGFloat = 1.01

    private func fillVisibleViewport(mode: GroupByMode, source: String) {
        guard let size = canvasSize, size.width > 0, size.height > 0 else { return }
        let bounds = contentBounds
        guard bounds.width > 0 || bounds.height > 0 else { return }
        let origin = viewport.toGraph(.zero)
        let visibleWidth = size.width / viewport.scale
        let visibleHeight = size.height / viewport.scale
        let ratioX = bounds.width > 0 ? visibleWidth / bounds.width : 0
        let ratioY = bounds.height > 0 ? visibleHeight / bounds.height : 0
        let coverScale = max(ratioX, ratioY, 0)
        // FILL×FIT SAFETY (the P2 fix-forward — the WHOLESALE-path hole the
        // independent review reproduced): the user-facing invariant is that
        // a fill must never publish positions ⌘0 cannot show. A uniform
        // fill of factor s scales the content bounds by s, so the required
        // fit scale AFTER the fill is `requiredBeforeFill / s`; the largest
        // fill that keeps fitting achievable is therefore
        // `requiredBeforeFill / minimumScale`. The invariant is
        // ENGINE-AGNOSTIC — it closes both the atlas no-distortion
        // overshoot (bounds compound ~1.7×/cycle on mismatched-aspect
        // content; the wholesale pin-browse probe crossed the floor at
        // cycle 6) and frGrid's slower aspect-map-clamp variant (~1.3×/
        // cycle, crossing at cycle 12) — 6deba8d's "defused at its
        // trigger" claim only ever covered the INCREMENTAL trigger. The
        // engine's own normalization is never distorted (the no-distortion
        // fit is a deliberate FA2 property): the FILL backs off, not the
        // engine output.
        let requiredBeforeFill = GraphViewport.requiredFitScale(contentBounds: bounds, in: size)
        let largestSafeFill = requiredBeforeFill / (GraphViewport.minimumScale * Self.fillFitSafetyMargin)
        if largestSafeFill < 1 {
            // The content ALREADY overflows past the floor (a user drag can
            // build that state; the engines' own [40, 960]² normalization
            // never does) — any fill only enlarges it. Skip the fill
            // entirely and leave the engine's own normalization where it
            // is (the working state stays valid too: nothing transformed
            // the canvas positions). ⌘0's best-effort floor viewport is
            // one press away.
            AglogTrace.event("grouping_epoch", fields: fillTraceFields(
                mode: mode, source: source, size: size,
                fillScale: 0, applied: false, guardEvent: "skip-content-unfittable",
                bounds: bounds
            ))
            return
        }
        // Cover-fill when it is safe (normal shapes keep the current
        // picture); back off to the largest fit-achievable fill otherwise.
        let fillScale = min(coverScale, largestSafeFill)
        let backedOff = coverScale > largestSafeFill
        let visibleCenter = CGPoint(x: origin.x + visibleWidth / 2, y: origin.y + visibleHeight / 2)
        let boundsCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        func transform(_ point: CGPoint) -> CGPoint {
            fillScale == 0 ? visibleCenter : CGPoint(
                x: visibleCenter.x + (point.x - boundsCenter.x) * fillScale,
                y: visibleCenter.y + (point.y - boundsCenter.y) * fillScale
            )
        }
        layoutPositions = layoutPositions.mapValues(transform)
        dragPositions = dragPositions.mapValues(transform)
        rebuildExplodedPositions() // member rings follow their transformed anchors
        // P2: an UNGROUPED fill (⇧⌘F refit) transforms the canvas positions
        // WITHOUT the engine — the atlas working state no longer matches
        // them, so the anchored refinement's continuity guarantee is void.
        // Drop it; the next topology-changing refresh then takes the full
        // engine path (a fresh run re-publishes a coherent frame).
        if mode == .none {
            layoutWorkingPositions = [:]
            layoutNormalization = nil
        }
        AglogTrace.event("grouping_epoch", fields: fillTraceFields(
            mode: mode, source: source, size: size,
            fillScale: fillScale, applied: true,
            guardEvent: backedOff ? "backoff-fit-floor" : nil,
            bounds: bounds
        ))
    }

    /// The `grouping_epoch` trace fields (one source of truth for the
    /// filled and the guard-skipped variants — the guard event is part of
    /// the honest record: a skipped or backed-off fill is auditable from
    /// the evidence log).
    private func fillTraceFields(
        mode: GroupByMode,
        source: String,
        size: CGSize,
        fillScale: CGFloat,
        applied: Bool,
        guardEvent: String?,
        bounds: CGRect
    ) -> [String] {
        var fields: [String] = [
            "mode=\(mode.rawValue)",
            "k=\(mode == .semantic ? (semanticKParameter.map(String.init) ?? "default") : "na")",
            "dist=\(mode == .none ? "na" : distributionMethod.traceToken)",
        ]
        if distributionMethod == .auto, let appliedMethod = appliedDistributionMethod {
            fields.append("pick=\(appliedMethod.traceToken)")
        }
        if let guardEvent {
            fields.append("fill_guard=\(guardEvent)")
        }
        fields.append(contentsOf: [
            "src=\(source)",
            "aspect=\(AglogTrace.num(size.width / size.height))",
            "fill_scale=\(AglogTrace.num(fillScale))",
            "fill_applied=\(applied ? 1 : 0)",
            "bounds=\(AglogTrace.rect(bounds))",
            "viewport=\(AglogTrace.vp(viewport))",
        ])
        return fields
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
            explodedAnchors[groupID] = nil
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
    ///
    /// NON-SILENT FLOOR: when the required fit scale falls below
    /// `GraphViewport.minimumScale`, the fit cannot show the whole graph —
    /// `GraphViewport.fitting` still delivers the best-effort viewport
    /// (floor scale, content bounds' center at the canvas center), and the
    /// `fit_floor` trace line records the clamp (`req=` vs `floor=`) so the
    /// "⌘0 does nothing" report is diagnosable from the evidence log.
    @discardableResult
    func fitToView() -> Bool {
        guard let size = canvasSize else { return false }
        let bounds = contentBounds
        guard bounds.width > 0, bounds.height > 0 else { return false }
        let before = viewport
        let required = GraphViewport.requiredFitScale(contentBounds: bounds, in: size)
        viewport = GraphViewport.fitting(contentBounds: bounds, in: size)
        traceViewport("fit", before)
        if required < GraphViewport.minimumScale {
            AglogTrace.event("fit_floor", fields: [
                "req=\(AglogTrace.num4(required))",
                "floor=\(AglogTrace.num4(GraphViewport.minimumScale))",
                "bounds=\(AglogTrace.rect(bounds))",
                "canvas=\(AglogTrace.sz(size))",
                "viewport=\(AglogTrace.vp(viewport))",
            ])
        }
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

    /// FR-1: selecting a sidebar project re-queries the graph restricted to
    /// that project (`nil` = All Projects). Same-project re-sets are no-ops.
    func setProject(_ id: String?) async {
        guard projectID != id else { return }
        projectID = id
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

    private func fetch(preservingPhase: Bool = false, fillSource: String? = nil) async {
        fetchGeneration += 1
        let generation = fetchGeneration
        // In-place refresh (M2.12): keep the current picture on screen while
        // the new payload is in flight — no loading-skeleton flash on a
        // revision change or history pin. (The failure path still surfaces:
        // stale content under the banner, the FR-17 discipline.)
        if !(preservingPhase && payload != nil) {
            phase = .loading
        }
        do {
            let graph = try await service().graph(
                days: filters.daysParameter,
                project: projectID,
                ref: revisionRef()
            )
            guard generation == fetchGeneration else { return } // superseded by a newer filter change
            payload = graph
            if graph.isEmpty {
                layoutPositions = [:]
                layoutConverged = false
                layoutIterationsRun = 0
                layoutTopology = nil
                layoutWorkingPositions = [:]
                layoutNormalization = nil
                explodedPositions = [:]
                explodedAnchors = [:]
                phase = .empty
                return
            }
            // Semantic mode studies the SAME fetched universe: refresh the
            // cluster assignments with the graph (best-effort — on failure
            // the previous assignments stay and the inline error surfaces;
            // the index may also catch up between refreshes, spec §3.2).
            // M2.12 — SEMANTIC IS LIVE-ONLY (spec §3.2: /cluster rejects
            // ref — the vector index has no historical state): a pin that
            // lands while semantic mode is active EXITS the mode with the
            // inline notice instead of fetching HEAD assignments for a
            // pinned graph (the only honest answer — see setGrouping).
            if aggregation.mode == .semantic, !graph.isEmpty {
                if revisionRef() != nil {
                    aggregation.setMode(.none, assignments: [:])
                    explodedPositions = [:]
                    explodedAnchors = [:]
                    semanticClusterCounts = nil
                    groupingError = "Semantic grouping is unavailable while viewing history — the vector index has no historical state. Return to Latest to group semantically."
                } else {
                    await loadSemanticAssignments()
                }
            }
            guard generation == fetchGeneration else { return } // superseded during semantic refresh
            // Layout off the main actor (NFR-1: the UI stays responsive while
            // stabilizing; the engines are pure Sendable value types).
            //
            // P2 LIVE-UPDATE STRATEGY: refreshInPlace (the fillSource
            // paths — live poll, history pin/unpin, reconnect resync) is
            // the ANCHORED path: topology changes refine in place instead
            // of re-running the engine, and removals no longer trigger
            // the full relayout whose fill caused the fill×fit divergence
            // loop (the fit-fix's complementary trigger fix). Every other
            // fetch (initial load, ⌘R Refresh, banner Retry, project and
            // time-window changes) re-runs the FULL engine — deterministic,
            // so an unchanged topology lands byte-identical positions.
            let strategy: LayoutStrategy = fillSource != nil ? .anchored : .full
            let layoutUpdate = await runLayout(generation: generation, strategy: strategy)
            guard generation == fetchGeneration else { return } // superseded while layout ran
            // The in-place refresh's fill applies only to a genuinely new
            // full layout. Unchanged and additive refreshes must leave the
            // existing positions exactly where the user is looking at them.
            if let fillSource, layoutUpdate == .full {
                fillVisibleViewport(mode: aggregation.mode, source: fillSource)
            }
            // Publish `.populated` only after positions exist: the view must
            // never render an empty canvas for a non-empty graph.
            phase = .populated
        } catch {
            guard generation == fetchGeneration else { return }
            phase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// Run (or re-run) the layout over the CURRENT render set: all wire
    /// nodes ungrouped (positions exist even for type-hidden ones), or the
    /// aggregated super-node graph when grouped — fewer nodes, even cleaner.
    /// P2: the UNGROUPED default engine is **atlas** (full runs on the
    /// non-fill fetch paths; ANCHORED refinement on the live-refresh path —
    /// see the strategy dispatch inside); frGrid and every grouped layout
    /// keep the ForceLayout pipeline below. GROUPED layouts then apply the
    /// DISTRIBUTION METHOD (M2.11, plan Step 2e): Strict Bands runs the
    /// topology-aware arrangement pass (the grouping category contracts
    /// inward, direct satellites in a middle band, the rest outward — plan
    /// Step 2d), Force Only keeps the raw force output (the
    /// pre-particle-cloud behavior), and Auto computes the crossing-
    /// pressure metric for both candidates on the ACTUAL payload and takes
    /// the lower (a pure function of the payload — the resolved method
    /// lands in `appliedDistributionMethod` for the trace and tests).
    /// The grouped readability gates stand unchanged; the ungrouped
    /// engine's own gates live in AtlasLayoutTests/AtlasIncrementalTests.
    @discardableResult
    private func runLayout(
        generation: Int,
        strategy: LayoutStrategy = .automatic
    ) async -> LayoutUpdate {
        guard let payload else { return .unchanged }
        let aggregated = isGrouped ? currentAggregation() : nil
        // `let` with definite initialization: both branches assign exactly
        // once and nothing mutates them afterwards (the review's var→let).
        let ids: [String]
        let edges: [ForceLayout.LayoutLink]
        let arrangementClasses: [String: Int]?
        let aggregatedLinks: [(source: String, target: String)]
        if let agg = aggregated {
            ids = agg.individualIDs + agg.groups.map(\.id)
            edges = agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) }
            arrangementClasses = GroupedArrangement.classes(
                groups: agg.groups,
                individualIDs: agg.individualIDs,
                links: agg.links,
                mode: aggregation.mode
            )
            aggregatedLinks = GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups)
        } else {
            ids = payload.nodes.map(\.id)
            edges = payload.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) }
            arrangementClasses = nil
            aggregatedLinks = []
        }
        // UNGROUPED engine edges (Atlas): the link kinds ride the raw rel —
        // the ForceFeature attraction filter and the engine's per-kind
        // edge canonicalization consume them; frGrid ignores them (its
        // adapter maps to untyped links). Built once, used by both the
        // anchored refinement above and the full atlas run below.
        let engineEdges: [LayoutEdge] = aggregated == nil
            ? payload.links.map { LayoutEdge(source: $0.source, target: $0.target, kind: $0.rel.rawValue) }
            : []
        guard !ids.isEmpty else {
            layoutPositions = [:]
            layoutConverged = false
            layoutIterationsRun = 0
            layoutTopology = nil
            layoutWorkingPositions = [:]
            layoutNormalization = nil
            appliedDistributionMethod = nil
            rebuildExplodedPositions()
            layoutEpoch += 1
            return .empty
        }
        // EXPLODE-INVARIANT SIGNATURE: the topology identity is the
        // canonical COLLAPSED aggregation, never the current explode-state
        // render set. Exploded members are laid out locally (they are not
        // layout ids), and their edges would otherwise rewire/dangle
        // differently on every toggle — so a refresh right after an
        // explode/collapse, or a member joining an existing group, must
        // compare `.unchanged`. The actual layout ids/edges above stay
        // explode-state for the layout engine and the distribution
        // arrangement.
        let topology: LayoutTopology
        if aggregated != nil {
            var collapsedState = AggregationState(mode: aggregation.mode)
            collapsedState.updateClusterAssignments(aggregation.clusterAssignments)
            let collapsed = GraphAggregation.build(
                nodes: visibleNodes,
                links: payload.links,
                state: collapsedState
            )
            topology = LayoutTopology(
                mode: aggregation.mode,
                ids: collapsed.individualIDs + collapsed.groups.map(\.id),
                links: collapsed.links.map {
                    ForceLayout.LayoutLink(source: $0.source, target: $0.target)
                }
            )
        } else {
            topology = LayoutTopology(mode: .none, ids: ids, links: edges)
        }
        if strategy != .recompute, !layoutPositions.isEmpty, let current = layoutTopology {
            if current == topology {
                rebuildExplodedPositions()
                return .unchanged
            }

            // P2 ANCHORED INCREMENTAL UPDATE (spec §Live updates; report
            // §4): on the live-refresh path (strategy .anchored) an
            // UNGROUPED atlas topology change — additions, removals AND
            // rewires — refines IN PLACE instead of re-running the engine.
            // The refinement seeds from the survivors' working positions
            // (`AtlasResult.workingPositions`, the P1 seam) and renders
            // through the previous run's fit, so the canvas frame the user
            // is looking at persists: no re-initialization, no fill (the
            // removal→full-relayout→fill chain was the fill×fit
            // divergence loop's trigger — defused here, complementary to
            // the landed aspect fix). New nodes seed at their neighbors'
            // barycenter inside the engine (AtlasLayout.refine).
            //
            // GUARD: a wholesale topology change (a history pin to a
            // distant revision can replace most of the graph) has no
            // meaningful mental map to preserve — when fewer than half the
            // ids are shared (either direction), fall through to the full
            // engine (the literature's "full relayout is justified when
            // the structure change is global", report §4).
            if strategy == .anchored,
               aggregated == nil,
               layoutEngineID == AtlasLayout.id,
               !layoutWorkingPositions.isEmpty,
               let normalization = layoutNormalization {
                let anchors = layoutWorkingPositions
                let sharedCount = topology.ids.filter { anchors[$0] != nil }.count
                if Double(sharedCount) >= 0.5 * Double(topology.ids.count),
                   Double(sharedCount) >= 0.5 * Double(current.ids.count) {
                    async let refined = AtlasLayout().refine(
                        ids: topology.ids,
                        edges: engineEdges,
                        anchors: anchors,
                        normalization: normalization)
                    let result = await refined
                    guard generation == fetchGeneration else { return .unchanged } // superseded while refinement ran
                    layoutPositions = result.positions
                    layoutWorkingPositions = result.workingPositions
                    layoutNormalization = result.normalization
                    layoutTopology = topology
                    layoutConverged = result.converged
                    layoutIterationsRun = result.iterationsRun
                    appliedDistributionMethod = nil
                    rebuildExplodedPositions()
                    layoutEpoch += 1
                    return .incremental
                }
            }

            // ADDITIONS ONLY (the pre-P2 live-update semantics, kept for
            // the GROUPED layouts and the frGrid engine): keep every old
            // CGPoint exactly and place only genuinely new ids. Any
            // removal or rewire falls through to the full deterministic
            // layout. (The atlas ungrouped path above replaced this with
            // anchored refinement — P2.)
            let currentIDs = Set(current.ids)
            let currentEdges = Set(current.edges)
            if strategy == .automatic || strategy == .anchored,
               current.mode == topology.mode,
               currentIDs.isSubset(of: Set(topology.ids)),
               currentEdges.isSubset(of: Set(topology.edges)),
               current.ids.allSatisfy({ layoutPositions[$0] != nil }) {
                let newIDs = topology.ids.filter { !currentIDs.contains($0) }
                layoutPositions = Self.positionsAdding(
                    newIDs,
                    to: layoutPositions,
                    links: edges
                )
                layoutTopology = topology
                rebuildExplodedPositions()
                layoutEpoch += 1
                return .incremental
            }
        }
        // ASPECT-NATIVE ARRANGEMENT (the fill-view bug, user report
        // 2026-12-03): the visible rect's aspect (canvas w/h — the same at
        // every zoom) rides into the arrangement so the mapped cloud's bbox
        // matches the view and the uniform cover-fill lands it INSIDE the
        // visible rect instead of cropping the overflowing axis (the
        // semantic giant-cluster + singletons universe read as "a few nodes
        // closely grouped in the middle and the rest outside the
        // viewport"). The same aspect now also maps the UNGROUPED force
        // output (the fill×fit divergence fix — see `arrangedLayout`).
        // No canvas (tests/previews): aspect 1 — the square
        // band math, byte-identical to the pure gates.
        let aspect: Double = {
            guard let size = canvasSize, size.width > 0, size.height > 0 else { return 1 }
            return Double(size.width / size.height)
        }()
        // P2 DEFAULT-ENGINE DISPATCH: the UNGROUPED atlas full run (the
        // redesign's default; frGrid and every grouped layout take the
        // legacy ForceLayout pipeline below). Structured child for the
        // same priority-escalation reason as arrangedLayout. The run
        // publishes the working positions + fit the anchored refinement
        // above consumes on the next live update.
        if aggregated == nil, layoutEngineID == AtlasLayout.id {
            async let computed = Self.atlasFullLayout(ids: ids, edges: engineEdges, aspect: aspect)
            let result = await computed
            guard generation == fetchGeneration else { return .unchanged } // superseded by a newer filter change
            layoutPositions = result.positions
            layoutWorkingPositions = result.workingPositions
            layoutNormalization = result.normalization
            layoutTopology = topology
            layoutConverged = result.converged
            layoutIterationsRun = result.iterationsRun
            appliedDistributionMethod = nil
            rebuildExplodedPositions()
            layoutEpoch += 1
            return .full
        }
        let layout = ForceLayout(
            nodes: ids.map { ForceLayout.LayoutNode(id: $0) },
            links: edges,
            seed: 0
        )
        let classes = arrangementClasses
        let linksForArrangement = aggregatedLinks
        let method = distributionMethod
        let crossingRadius = GraphViewport.baseNodeRadius
        // STRUCTURED child task (async let), deliberately NOT
        // `Task.detached(...).value`: an unstructured detached task gets NO
        // priority escalation, so the UI's await (user-interactive during
        // event handling) sat blocked on lower-QoS work — the exact shape
        // of the 8× "priority inversion: user-interactive thread waiting on
        // a lower-QoS thread" runtime warnings in the round-two xcresult.
        // A structured child inherits the awaiting task's priority AND the
        // runtime escalates it while awaited, so UI-awaited layout work is
        // never queued behind lower-QoS pool jobs. Deterministic pure math
        // either way: same inputs ⇒ same output (Sendable values only).
        async let computed = Self.arrangedLayout(
            layout: layout,
            classes: classes,
            links: linksForArrangement,
            method: method,
            crossingRadius: crossingRadius,
            aspect: aspect
        )
        let result = await computed
        guard generation == fetchGeneration else { return .unchanged } // superseded by a newer filter change
        layoutPositions = result.positions
        layoutTopology = topology
        layoutConverged = result.converged
        layoutIterationsRun = result.iterationsRun
        appliedDistributionMethod = result.appliedMethod
        rebuildExplodedPositions()
        layoutEpoch += 1
        return .full
    }

    /// Deterministic placement for additive live updates on the
    /// GROUPED/frGrid paths (the pre-P2 semantics; the default ungrouped
    /// atlas path uses anchored refinement instead — P2, spec §Live
    /// updates): existing positions are copied verbatim; each new id
    /// (sorted) anchors on the centroid of
    /// its already-positioned neighbors, falling back to the centroid of all
    /// positioned nodes. Preferred radii are searched in a fixed 16-point
    /// compass order and the first candidate with at least 24pt clearance wins.
    /// If the local neighborhood is too dense, an escape radius beyond the
    /// farthest existing point guarantees the floor by construction. Already
    /// placed new nodes join the clearance set, and strict improvement keeps
    /// ties deterministic. No existing point is ever mutated.
    private static func positionsAdding(
        _ newIDs: [String],
        to existing: [String: CGPoint],
        links: [ForceLayout.LayoutLink]
    ) -> [String: CGPoint] {
        var positions = existing
        var adjacency: [String: [String]] = [:]
        for link in links {
            adjacency[link.source, default: []].append(link.target)
            adjacency[link.target, default: []].append(link.source)
        }
        let minimumClearance: CGFloat = 24
        let compassPointCount = 16
        let preferredRadii = [4, 6, 8, 12, 16].map {
            CGFloat($0) * GraphViewport.baseNodeRadius
        }

        func centroid(_ points: [CGPoint]) -> CGPoint {
            let sum = points.reduce(CGPoint.zero) {
                CGPoint(x: $0.x + $1.x, y: $0.y + $1.y)
            }
            return CGPoint(
                x: sum.x / CGFloat(points.count),
                y: sum.y / CGFloat(points.count)
            )
        }

        func candidate(around anchor: CGPoint, radius: CGFloat, step: Int) -> CGPoint {
            let angle = 2 * Double.pi * Double(step) / Double(compassPointCount)
            return CGPoint(
                x: anchor.x + radius * CGFloat(cos(angle)),
                y: anchor.y + radius * CGFloat(sin(angle))
            )
        }

        func clearance(of point: CGPoint) -> CGFloat {
            var result = CGFloat.greatestFiniteMagnitude
            for existingPoint in positions.values {
                result = min(
                    result,
                    hypot(point.x - existingPoint.x, point.y - existingPoint.y)
                )
            }
            return result
        }

        for id in newIDs.sorted() {
            let neighborPoints = Array(Set(adjacency[id] ?? []))
                .sorted()
                .compactMap { positions[$0] }
            let anchor: CGPoint
            if !neighborPoints.isEmpty {
                anchor = centroid(neighborPoints)
            } else if !positions.isEmpty {
                anchor = centroid(positions.keys.sorted().compactMap { positions[$0] })
            } else {
                anchor = CGPoint(x: 500, y: 500)
            }

            var placedPoint: CGPoint?
            search: for radius in preferredRadii {
                for step in 0..<compassPointCount {
                    let point = candidate(around: anchor, radius: radius, step: step)
                    if clearance(of: point) >= minimumClearance {
                        placedPoint = point
                        break search
                    }
                }
            }

            if placedPoint == nil {
                // Every point is within `maxDistance` of the anchor. A radius
                // beyond that by the floor clears every point by the triangle
                // inequality; the epsilon keeps the guarantee above 24 even
                // after CGFloat/trigonometric rounding.
                let maxDistance = positions.values.reduce(CGFloat(0)) { result, point in
                    max(result, hypot(anchor.x - point.x, anchor.y - point.y))
                }
                let escapeRadius = maxDistance + minimumClearance + 0.001
                var bestPoint = candidate(around: anchor, radius: escapeRadius, step: 0)
                var bestClearance = -CGFloat.greatestFiniteMagnitude
                for step in 0..<compassPointCount {
                    let point = candidate(around: anchor, radius: escapeRadius, step: step)
                    let pointClearance = clearance(of: point)
                    // Strict improvement only: exact ties keep the earlier
                    // compass point, making the fallback deterministic too.
                    if pointClearance > bestClearance {
                        bestClearance = pointClearance
                        bestPoint = point
                    }
                }
                placedPoint = bestPoint
            }

            positions[id] = placedPoint
        }
        return positions
    }

    /// The ungrouped atlas full run, off the main actor (nonisolated +
    /// Sendable-only — the same discipline as `arrangedLayout`): the
    /// deterministic engine computes canvas positions for the current
    /// topology, aspect-fitted, and returns the working positions + fit
    /// the anchored refinement consumes on the next live update (the P1
    /// `AtlasResult.workingPositions` contract).
    private nonisolated static func atlasFullLayout(
        ids: [String],
        edges: [LayoutEdge],
        aspect: Double
    ) -> AtlasResult {
        AtlasLayout().compute(ids: ids, edges: edges, canvasAspect: aspect)
    }

    /// The layout + distribution computation `runLayout` runs as a
    /// structured child: the plain force layout ungrouped, or the grouped
    /// graph arranged under the M2.11 distribution method (Auto measures
    /// both candidates with the gate's own metric, lower wins — a pure
    /// function of the inputs; the resolved method is auditable via
    /// `appliedDistributionMethod` → the trace's `pick=` field).
    /// Nonisolated + Sendable-only so it can run off the main actor.
    private nonisolated static func arrangedLayout(
        layout: ForceLayout,
        classes: [String: Int]?,
        links: [(source: String, target: String)],
        method: DistributionMethod,
        crossingRadius: CGFloat,
        aspect: Double = 1
    ) -> (positions: [String: CGPoint], converged: Bool, iterationsRun: Int, appliedMethod: DistributionMethod?) {
        // ASPECT-AWARE NORMALIZATION (the fill×fit divergence source fix):
        // the UNGROUPED output maps the square-normalized force result onto
        // the canvas aspect HERE (stretch cap 4, both factors ≥ 1 — see
        // `AspectMapping`), so the live-refresh cover-fill no longer
        // overfills the short axis and ⌘0's re-fit stops compounding. The
        // GROUPED paths keep the SQUARE force output: their arrangement
        // (`GroupedArrangement.arrange(aspect:)`, including the single-class
        // passthrough) applies the same mapping exactly once — computing it
        // here too would stretch twice.
        let computed = layout.compute(aspect: classes == nil ? aspect : 1)
        guard let classes else {
            // Ungrouped: the plain force layout — no distribution in play.
            return (computed.positions, computed.converged, computed.iterationsRun, nil)
        }
        switch method {
        case .forceOnly:
            // The raw force output, cover-scaled by the fill transform —
            // the documented pre-particle-cloud behavior.
            return (computed.positions, computed.converged, computed.iterationsRun, .forceOnly)
        case .strictBands:
            let arranged = GroupedArrangement.arrange(
                positions: computed.positions,
                classes: classes,
                links: links,
                seed: 0,
                aspect: aspect
            )
            return (arranged, computed.converged, computed.iterationsRun, .strictBands)
        case .auto:
            let (resolvedMethod, arranged) = GroupedArrangement.autoArrangement(
                positions: computed.positions,
                classes: classes,
                links: links,
                nodeRadius: crossingRadius,
                seed: 0,
                aspect: aspect
            )
            return (arranged, computed.converged, computed.iterationsRun, resolvedMethod)
        }
    }

    /// Recompute every exploded group's member ring around the super-node's
    /// CURRENT position (drag overrides and the latest layout both count).
    ///
    /// Stability rule: a group's existing members are never re-slotted. If
    /// the group has a previous anchor, its members move rigidly by the
    /// anchor delta (an unchanged anchor means byte-identical positions)
    /// and only members without a position are placed. A first explode uses
    /// the canonical full ring.
    private func rebuildExplodedPositions() {
        guard isGrouped else {
            explodedPositions = [:]
            explodedAnchors = [:]
            return
        }
        let previousPositions = explodedPositions
        let previousAnchors = explodedAnchors
        var rebuilt: [String: CGPoint] = [:]
        var anchors: [String: CGPoint] = [:]
        var pendingNewMembers: [(memberIDs: [String], memberCount: Int, anchor: CGPoint)] = []
        let groups = currentAggregation().groups.sorted { $0.id < $1.id }
        // Pass 1: anchors + rigid translation of every existing member.
        // First explodes place their canonical full ring here too.
        for group in groups where aggregation.isExploded(group.id) {
            guard let anchor = dragPositions[group.id] ?? layoutPositions[group.id] else { continue }
            anchors[group.id] = anchor
            guard let oldAnchor = previousAnchors[group.id] else {
                // First explode: the canonical full ring (current behavior).
                for (member, position) in GraphAggregation.explodedMemberPositions(
                    group: group,
                    around: anchor
                ) {
                    rebuilt[member] = position
                }
                continue
            }
            let delta = CGPoint(x: anchor.x - oldAnchor.x, y: anchor.y - oldAnchor.y)
            var newMemberIDs: [String] = []
            for member in group.memberIDs {
                if let previous = previousPositions[member] {
                    rebuilt[member] = CGPoint(x: previous.x + delta.x, y: previous.y + delta.y)
                } else {
                    newMemberIDs.append(member)
                }
            }
            if !newMemberIDs.isEmpty {
                pendingNewMembers.append((
                    memberIDs: newMemberIDs,
                    memberCount: group.memberIDs.count,
                    anchor: anchor
                ))
            }
        }
        // Pass 2: place ONLY the new members. Every existing member (all
        // groups) is already in `rebuilt`, so clearance covers them plus
        // previously placed new members; groups stay id-ordered.
        for pending in pendingNewMembers {
            Self.placeNewExplodedMembers(
                pending.memberIDs,
                memberCount: pending.memberCount,
                around: pending.anchor,
                into: &rebuilt
            )
        }
        explodedPositions = rebuilt
        explodedAnchors = anchors
    }

    /// Deterministic placement for members that appeared in an already-
    /// exploded group. Existing members are NEVER moved: candidates start
    /// at the group's ring radius, expand in 24pt steps, and the first of
    /// 16 compass points with at least 24pt clearance from every already-
    /// placed member wins. If the bounded search finds nothing, an escape
    /// radius beyond the farthest placed member guarantees the floor; the
    /// best of the 16 compass points (strict improvement, earliest wins)
    /// keeps the fallback deterministic too.
    private static func placeNewExplodedMembers(
        _ newMemberIDs: [String],
        memberCount: Int,
        around anchor: CGPoint,
        into positions: inout [String: CGPoint]
    ) {
        guard !newMemberIDs.isEmpty else { return }
        let minimumClearance: CGFloat = 24
        let compassPointCount = 16
        let ringRadius = max(60, 24 * Double(memberCount).squareRoot())

        func candidate(radius: CGFloat, step: Int) -> CGPoint {
            let angle = 2 * Double.pi * Double(step) / Double(compassPointCount)
            return CGPoint(
                x: anchor.x + radius * CGFloat(cos(angle)),
                y: anchor.y + radius * CGFloat(sin(angle))
            )
        }

        func clearance(of point: CGPoint) -> CGFloat {
            positions.values.reduce(CGFloat.greatestFiniteMagnitude) { result, placed in
                min(result, hypot(point.x - placed.x, point.y - placed.y))
            }
        }

        for id in newMemberIDs.sorted() {
            let maxDistance = positions.values.reduce(CGFloat(0)) { result, placed in
                max(result, hypot(anchor.x - placed.x, anchor.y - placed.y))
            }
            // Any radius past maxDistance + clearance clears every placed
            // point by the triangle inequality, so this search is bounded;
            // the escape below handles rounding at the boundary.
            let searchLimit = max(ringRadius, maxDistance + minimumClearance)
            var placedPoint: CGPoint?
            var radius = ringRadius
            while radius <= searchLimit, placedPoint == nil {
                for step in 0..<compassPointCount {
                    let point = candidate(radius: radius, step: step)
                    if clearance(of: point) >= minimumClearance {
                        placedPoint = point
                        break
                    }
                }
                radius += 24
            }

            if placedPoint == nil {
                let escapeRadius = maxDistance + minimumClearance + 0.001
                var bestPoint = candidate(radius: escapeRadius, step: 0)
                var bestClearance = -CGFloat.greatestFiniteMagnitude
                for step in 0..<compassPointCount {
                    let point = candidate(radius: escapeRadius, step: step)
                    let pointClearance = clearance(of: point)
                    // Strict improvement only: exact ties keep the earlier
                    // compass point, making the fallback deterministic too.
                    if pointClearance > bestClearance {
                        bestClearance = pointClearance
                        bestPoint = point
                    }
                }
                placedPoint = bestPoint
            }
            positions[id] = placedPoint
        }
    }
}
