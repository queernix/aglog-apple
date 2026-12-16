import SwiftUI

/// FR-4/FR-5/FR-6/FR-7 (+ M2.5a navigation & aggregation, M2.7 affordances):
/// the graph view — SwiftUI `Canvas` rendering of force-laid-out nodes
/// (labeled circles colored by node type, or counted super-nodes when
/// grouped) and edges (lines, color varying by rel), with pan /
/// pointer-centered zoom / node drag / hover highlight / click-select,
/// toolbar time-window + type filters + search (label search with
/// non-matching nodes dimmed — FR-7), the M2.5a affordances (a visible zoom
/// slider + −/+ buttons, scroll-wheel zoom, ⌘+/⌘− keyboard zoom, ⌘0
/// fit-to-view, a Recenter button ⇧⌘R, and a "Group by" control), and the
/// M2.7 affordances: the exploded-group visual binding (a translucent convex-hull region per
/// exploded group plus dashed super-node→member spokes, all under the
/// content), secondary-click context menus per target (node / super-node /
/// canvas), and menu-bar integration (the View menu drives the same model
/// paths as the on-canvas controls).
///
/// ONE source of truth: every input modality drives the single `GraphViewport`
/// value held by `GraphModel` (`model.viewport`) — slider, buttons, wheel,
/// pinch, drag-pan, keyboard shortcuts, the menu bar, and the context menu
/// are the same tested transform. The keyboard shortcuts (⌘+/⌘−/⌘0/⇧⌘R) are
/// owned by the menu bar (M2.7); the on-canvas buttons keep their visible
/// labels/help but no longer register the shortcuts themselves.
///
/// Rendering notes (spec §6.1/NFR-1): the canvas is the CONTENT layer — no
/// custom backgrounds behind the toolbar/inspector; the floating zoom control
/// and banners use the system `.regularMaterial` (the same standard material
/// treatment as M2's banners). Labels are decluttered via `LabelPolicy`
/// (priority + landmark nodes always labeled, progressive collision-aware
/// reveal with zoom — NFR-1 LOD); super-node labels always render (there are
/// few); exploded members follow the NORMAL LOD policy. All interactive
/// elements carry labels (NFR-4d).
///
/// M2.10 (user-directed 2026-12-02): the search field degrades instead of
/// vanishing — below the feasible toolbar width it collapses into a
/// magnifier button that expands it back (focus + held text restored), via
/// the unit-tested `ToolbarSearchPresentation`; the field also drops the
/// deprecated `.roundedBorder` form-field style for the context-sensitive
/// default (the native toolbar-field look). See the toolbar MARK below.
struct GraphView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(ServerLauncher.self) private var launcher: ServerLauncher?

    let model: GraphModel

    // Interaction WIRING (view-local): the state it drives lives in the
    // model (M2.7 hoist) — pan/zoom in `model.viewport`, selection in
    // `model.selection` (FR-5 pan/zoom persist for the session).
    /// The drag-pan wiring seam (M2.5a retest fix): converts DragGesture's
    /// cumulative translations into exact per-event deltas — the seam tests
    /// pin fast/slow event sequences landing identically.
    @State private var panSession = PanSession()
    @State private var draggedNodeID: String?
    @State private var hoveredNodeID: String?
    @State private var lastMagnification: CGFloat = 1
    @State private var didAutoFit = false
    @State private var doubleClick = DoubleClickDetector()
    /// The secondary-click target, recorded by the event wiring just before
    /// the context menu presents (M2.7) — node / group super-node / canvas.
    @State private var contextTarget: GraphContextTarget = .canvas
    /// M2.10: the search field's presentation (collapse-to-button below the
    /// feasible toolbar width — the value type's rules are unit-tested; this
    /// view only feeds it geometry/activity and renders its decision).
    @State private var searchPresentation = ToolbarSearchPresentation()
    /// M2.10: focuses the expanded search field when the collapsed magnifier
    /// button expands it (the `focusRequested` one-shot).
    @FocusState private var searchFieldFocused: Bool
    /// M2.10: the measured content widths of the toolbar's flexible items
    /// (type filter, group-by, recenter, toggle-inspector) — the collapse
    /// threshold adapts to whatever they ACTUALLY render at instead of a
    /// guess (see `updateSearchPresentation`).
    @State private var measuredToolbarItemWidths: [String: CGFloat] = [:]

    var body: some View {
        ZStack(alignment: .top) {
            content
            banners
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // M2.9 evidence: the canvas region's global frame — the region that
        // must SHRINK by ~270 when the inspector column inserts (the
        // acceptance signature). The convicted overlay build showed the
        // panel sliding while this frame never changed.
        .modifier(TraceFrame(id: "graph.canvas"))
        .overlay(alignment: .bottomTrailing) {
            if showsGraphSurface {
                zoomOverlay
            }
        }
        .toolbar {
            graphToolbar
        }
        #if os(macOS)
        .background(GraphEventCatcher(
            onWheel: { delta, location, commandPressed in
                AglogTrace.event(
                    "wheel",
                    "delta=\(AglogTrace.pt(delta))",
                    "ptr=\(AglogTrace.pt(location))",
                    "cmd=\(commandPressed ? 1 : 0)"
                )
                model.handleWheel(delta: delta, location: location, commandPressed: commandPressed)
            },
            onRightClick: { location in
                handleRightClick(location)
            }
        ))
        #endif
        .task {
            // (Re)fetch on appearance only when there is nothing to show yet —
            // switching destinations preserves view state (FR-17).
            if model.payload == nil { await model.load() }
        }
        .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { size in
            model.canvasSize = size
            // M2.10: the toolbar section above this content shares its width,
            // so the content's geometry drives the search presentation.
            updateSearchPresentation()
        }
        .onChange(of: model.searchText) { _, _ in
            // Held text keeps a manually expanded field up at narrow widths.
            updateSearchPresentation()
        }
        .onChange(of: searchFieldFocused) { _, _ in
            // Blurring a cleared field at a narrow width folds it back.
            updateSearchPresentation()
        }
        .onChange(of: model.layoutEpoch) {
            fitToContentIfNeeded()
        }
        // NOTE (M2.6, user-directed 2026-12-02): grouping changes NO LONGER
        // re-fit here — the model's `fillVisibleViewport` transforms the new
        // layout to cover the visible viewport at the CURRENT zoom and pan,
        // so `groupingEpoch` is intentionally NOT observed by the view. Fit
        // to View (⌘0) and the once-per-picture initial fit remain the only
        // automatic fit paths (the trace's `grouping_epoch` lines carry the
        // unchanged viewport — no silent `src=fit` between them).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("graph.canvas")
        .accessibilityChildren {
            // NFR-4b: every visible node exposed as a button, label = "label, type"
            // (super-nodes: "label, group") — driving the SAME Tier-1 click
            // path as a canvas tap (quick-look + selection).
            ForEach(model.displayNodes, id: \.id) { node in
                Button("\(node.label), \(node.isSuper ? "group" : node.type.rawValue)") {
                    model.presentQuickLook(for: node.id)
                }
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    // MARK: - State matrix (loading / empty / populated / failed / all-hidden)

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            GraphLoadingSkeleton()
        case .empty:
            GraphEmptyState {
                Task { await model.retry() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .populated:
            populatedContent
        case .failed(let message):
            if model.payload != nil {
                populatedContent // previous graph stays visible under the banner (FR-17)
            } else {
                // The ONE connection-failure surface: the verbatim error plus
                // a single action that both re-probes the connection and
                // refetches the graph (previously the same failure rendered
                // here AND in two banners — three stacked messages).
                GraphErrorState(
                    message: message,
                    retry: {
                        Task {
                            await appModel.probeOnce()
                            await model.retry()
                        }
                    },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// M2.5a designed state (live-user addition): every node type filtered out
    /// renders a real empty state — never a blank canvas — with a one-click
    /// way back (Show All Types).
    @ViewBuilder
    private var populatedContent: some View {
        if model.displayNodes.isEmpty {
            GraphAllFilteredOutState {
                Task { await model.setAllTypesVisible(true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            canvasBody
        }
    }

    // One message per purpose: when the full-screen error state shows the
    // connection failure (nothing fetched), the banners stay hidden — they
    // would duplicate it. Over live content the FR-17 disconnect banner and
    // the graph-failure banner (previous data still visible) ride at the top,
    // 8pt-spaced in one defined stack. Nothing ever z-fights the state views:
    // every state view fills the space.
    private var showsFullScreenError: Bool {
        if case .failed = model.phase, model.payload == nil { return true }
        return false
    }

    /// The graph controls render only when a payload exists: without data
    /// they do nothing, and the disconnected/unconfigured surface shows the
    // connection message alone (live-user retest decision).
    private var showsGraphSurface: Bool {
        model.payload != nil
    }

    /// FR-18: the Start-server affordance derived from the launcher phase.
    /// `.idle`/`.failed` offers the action; `.starting` shows a spinner in
    /// the secondary slot; `.running` hides it (the child already runs).
    private var startServerTitle: String? {
        guard let launcher, launcher.isAvailable else { return nil }
        switch launcher.phase {
        case .idle, .failed: return "Start server"
        case .starting, .running: return nil
        }
    }

    private var startServerInProgress: Bool {
        guard let launcher, launcher.isAvailable else { return false }
        return launcher.phase == .starting
    }

    private func startServer() {
        guard let launcher else { return }
        Task { await launcher.start() }
    }

    private var banners: some View {
        VStack(spacing: 8) {
            // FR-17: non-blocking disconnect banner with Reconnect — over
            // live content or while loading; hidden when the full-screen
            // error state already carries the failure.
            if appModel.state == .disconnected, !showsFullScreenError {
                banner(
                    icon: "wifi.slash",
                    text: appModel.lastError ?? "Disconnected from server",
                    actionTitle: "Reconnect",
                    action: { Task { await appModel.probeOnce() } },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
            }
            // The graph-fetch failure banner appears only over previously
            // fetched data; with nothing fetched, the error state shows it.
            if case .failed(let message) = model.phase, model.payload != nil {
                banner(
                    icon: "exclamationmark.triangle",
                    text: message,
                    actionTitle: "Retry"
                ) {
                    Task { await model.retry() }
                }
            }
            // The semantic-mode fetch failure (spec §3.2: the no-vector-stack
            // 500 `server_error`) surfaces HERE — friendly, inline,
            // retryable; the graph keeps its previous grouping (never a
            // crash). Hidden when the full-screen error state already
            // carries a failure (the one-surface-per-purpose rule).
            if let groupingError = model.groupingError, !showsFullScreenError {
                banner(
                    icon: "square.stack.3d.up",
                    text: groupingError,
                    actionTitle: "Retry"
                ) {
                    Task { await model.retrySemanticGrouping() }
                }
            }
        }
        .padding()
    }

    private func banner(
        icon: String,
        text: String,
        actionTitle: String,
        action: @escaping () -> Void,
        secondaryActionTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil,
        secondaryActionInProgress: Bool = false,
        launchStatus: ServerLauncher.Phase? = nil
    ) -> some View {
        // 2026-12-02 user report ("that error banner was copyable"): the
        // graph banners are the SAME construction as `StateBanner` — one
        // shared component now, so the copy affordance (selectable text +
        // Copy context-menu action; payload = the full verbatim message,
        // upstream serve-daemon text included) lives in ONE place.
        StateBanner(
            icon: icon,
            text: text,
            actionTitle: actionTitle,
            action: action,
            secondaryActionTitle: secondaryActionTitle,
            secondaryAction: secondaryAction,
            secondaryActionInProgress: secondaryActionInProgress,
            launchStatus: launchStatus
        )
    }

    // MARK: - Canvas (FR-4 rendering + M2.5a super-nodes + M2.7 group binding)

    private var canvasBody: some View {
        Canvas { context, _ in
            let viewport = model.viewport
            let displayNodes = model.displayNodes
            let matchedIDs = model.matchedDisplayIDs
            let positions = displayPositions(displayNodes)
            let selectedGroupID = model.selection.flatMap { model.groupID(containing: $0) }

            // M2.7 exploded-group visual binding (USER-DIRECTED 2026-12-02:
            // "when groups explode, there should be some visual indication of
            // the grouping beyond just having them surrounding the group node"):
            // a translucent convex-hull region in the group's dominant-type
            // color plus dashed super-node→member membership spokes — drawn
            // UNDER every node and edge, scaling with zoom (the hull padding
            // follows the drawn node radius, so the boundary always clears
            // the member circles at any zoom level).
            for region in model.explodedGroupRegions {
                let color = NodeTypeColor.color(for: region.colorType)
                // Search dimming: dim the binding only when neither the group
                // nor any member matches (the same rule edges follow).
                let regionDimmed = matchedIDs.map { matches in
                    !(matches.contains(region.groupID) || region.memberIDs.contains(where: matches.contains))
                } ?? false
                let padding = GraphViewport.nodeRadius(at: viewport.scale) + 6
                let hullPath = region.hull
                    .transformed { viewport.toView($0) }
                    .path(padding: padding, cornerRadius: padding * 0.5)
                context.fill(hullPath, with: .color(color.opacity(regionDimmed ? 0.03 : 0.10)))
                context.stroke(
                    hullPath,
                    with: .color(color.opacity(regionDimmed ? 0.10 : 0.30)),
                    lineWidth: 1.5
                )
                // Membership spokes: the intra-group edges aggregation drops,
                // re-rendered as STRUCTURE (dashed, subtle) — not data edges.
                let superCenter = viewport.toView(region.superNodePosition)
                for member in region.memberPositions {
                    var spoke = Path()
                    spoke.move(to: superCenter)
                    spoke.addLine(to: viewport.toView(member))
                    context.stroke(
                        spoke,
                        with: .color(color.opacity(regionDimmed ? 0.08 : 0.35)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }
            }

            // Edges (lines under circles), colored by rel (FR-4).
            for link in model.displayLinks {
                guard let source = positions[link.source],
                      let target = positions[link.target]
                else { continue }
                let start = viewport.toView(source)
                let end = viewport.toView(target)

                let touchesHighlight = hoveredNodeID == link.source || hoveredNodeID == link.target
                let touchesMatch = matchedIDs.map { $0.contains(link.source) || $0.contains(link.target) } ?? true
                let opacity: Double = {
                    if touchesHighlight { return 1 }
                    if touchesMatch { return 0.6 }
                    return 0.1 // both endpoints dimmed by search
                }()
                let width: CGFloat = touchesHighlight ? 2.5 : 1.2

                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(
                    path,
                    with: .color(EdgeColor.color(for: link.rel).opacity(opacity)),
                    style: StrokeStyle(lineWidth: width, dash: EdgeColor.isDashed(link.rel) ? [5, 4] : [])
                )
            }

            // Nodes: labeled circles colored by node.type (FR-4); super-nodes
            // render scaled by their member count with a dashed container ring.
            for node in displayNodes {
                guard let position = positions[node.id] else { continue }
                let center = viewport.toView(position)
                let radius = drawnRadius(for: node)
                let dimmed = matchedIDs.map { !$0.contains(node.id) } ?? false
                let isHovered = hoveredNodeID == node.id
                let isSelected = model.selection == node.id
                    || (node.isSuper && selectedGroupID == node.id)
                let fillOpacity: Double = dimmed ? 0.15 : 1

                let circle = Path(ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius,
                    width: radius * 2, height: radius * 2
                ))
                context.fill(circle, with: .color(NodeTypeColor.color(for: node.type).opacity(fillOpacity)))
                context.stroke(
                    circle,
                    with: .color(isSelected ? Color.primary : Color.primary.opacity(fillOpacity * 0.35)),
                    lineWidth: isSelected ? 2.5 : (isHovered ? 1.8 : 1)
                )
                if node.isSuper {
                    // The super-node's member ring: a dashed halo marking it
                    // as a container (double-click to explode ⇄ collapse).
                    let halo = Path(ellipseIn: CGRect(
                        x: center.x - radius - 5, y: center.y - radius - 5,
                        width: (radius + 5) * 2, height: (radius + 5) * 2
                    ))
                    context.stroke(
                        halo,
                        with: .color(Color.primary.opacity(dimmed ? 0.08 : 0.4)),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }

                // Hover ring (FR-5): slightly larger halo around the hovered node.
                if isHovered {
                    let halo = Path(ellipseIn: CGRect(
                        x: center.x - radius - 4, y: center.y - radius - 4,
                        width: (radius + 4) * 2, height: (radius + 4) * 2
                    ))
                    context.stroke(halo, with: .color(Color.primary.opacity(0.5)), lineWidth: 1)
                }
            }

            // Labels last, decluttered (FR-4 + NFR-1 LOD): priority nodes
            // (selected/hovered/search-matched — plus the group holding the
            // selection) and landmark hubs are always labeled; super-nodes are
            // always labeled (there are few); exploded members follow the
            // NORMAL policy — the rest appear progressively as the user zooms,
            // with collision-aware hiding in between.
            var priorityIDs = Set<String>()
            if let selected = model.selection { priorityIDs.insert(selected) }
            if let group = selectedGroupID { priorityIDs.insert(group) }
            if let hovered = hoveredNodeID { priorityIDs.insert(hovered) }
            if let matched = matchedIDs { priorityIDs.formUnion(matched) }
            priorityIDs.formUnion(displayNodes.filter(\.isSuper).map(\.id))
            let labelIDs = LabelPolicy.visibleIDs(.init(
                scale: viewport.scale,
                nodeIDs: displayNodes.map(\.id),
                labels: Dictionary(uniqueKeysWithValues: displayNodes.map { ($0.id, $0.label) }),
                positions: positions,
                priorityIDs: priorityIDs,
                landmarkIDs: Self.landmarkIDs(links: model.displayLinks)
            ))
            for node in displayNodes where labelIDs.contains(node.id) {
                guard let position = positions[node.id] else { continue }
                let center = viewport.toView(position)
                let dimmed = matchedIDs.map { !$0.contains(node.id) } ?? false
                let text = Text(node.label)
                    .font(.caption)
                    .foregroundStyle(dimmed ? Color.secondary.opacity(0.3) : Color.secondary)
                context.draw(text, at: CGPoint(x: center.x, y: center.y + drawnRadius(for: node) + 9))
            }
        }
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(tapGesture)
        // Tier 1 anchor (M2.6): a transparent 2×2 view positioned at the
        // quick-looked node's screen location; the native popover attached
        // to it supplies edge-aware flipping and dismiss-on-outside.
        .overlay {
            quickLookAnchor
        }
        // M2.7: one context menu for the whole canvas — the event wiring
        // records the secondary-click target just before this presents, so
        // the menu content maps node / super-node / canvas affordances.
        .contextMenu { contextMenuContent }
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hoveredNodeID = hitTest(location)
            case .ended: hoveredNodeID = nil
            }
        }
        #endif
    }

    /// Position lookup for the current display set (layout ∪ ring ∪ session
    /// drag overrides).
    private func displayPositions(_ nodes: [GraphModel.DisplayNode]) -> [String: CGPoint] {
        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(nodes.count)
        for node in nodes {
            if let position = model.position(of: node.id) { positions[node.id] = position }
        }
        return positions
    }

    // MARK: - Tier 1 anchor (M2.6 — the popover's host view)

    /// The popover presents ONLY while its anchor exists at the node's screen
    /// location — the wiring-side form of the ANCHOR-DIVERGENCE RULE: when
    /// the described node folds into a collapsed group (no position), the
    /// popover's presentation condition collapses with it. Pan/zoom move the
    /// anchor and the popover follows.
    ///
    /// THE FIX (the "spawns from the top of the window" report): `.popover`
    /// attaches to the 2×2 anchor view, `.position` LAST. `.position` fills
    /// the proposed space (the whole canvas overlay) with its child centered
    /// at the point — so applying it BEFORE `.popover` handed the popover a
    /// full-canvas anchor rect, and macOS parked the popover at the top of
    /// that rect (the top of the window). With `.popover` on the 2×2 view
    /// itself and `.position` moving it, the arrow points at the node with
    /// edge-aware flipping, and pan/zoom drag the popover along.
    @ViewBuilder
    private var quickLookAnchor: some View {
        if let nodeID = model.quickLookID,
           let anchorID = model.quickLookAnchorID,
           let position = model.position(of: anchorID) {
            let anchorPoint = QuickLookAnchor.point(layoutPosition: position, viewport: model.viewport)
            Color.clear
                .frame(width: QuickLookAnchor.size.width, height: QuickLookAnchor.size.height)
                // The anchor's on-screen rect = the node's screen position
                // (the evidence half of the adjacency grep).
                .modifier(TraceFrame(id: "quicklook.anchor"))
                .popover(isPresented: quickLookPresented) {
                    QuickLookPopover(model: model, nodeID: nodeID)
                }
                .position(anchorPoint)
                .accessibilityHidden(true)
                .onAppear {
                    traceQuickLookAnchor(nodeID: anchorID, layout: position, anchor: anchorPoint)
                }
                // Re-targeting a live popover (clicking another node) does
                // not re-materialize the anchor view — log the re-anchor too.
                .onChange(of: anchorID) { _, _ in
                    traceQuickLookAnchor(nodeID: anchorID, layout: position, anchor: anchorPoint)
                }
        }
    }

    /// One trace event per quick-look presentation/re-target: the node id,
    /// its layout position, the canvas-local anchor point, and the viewport
    /// connecting them. With the `quicklook.anchor`/`quicklook.popover`
    /// frame lines this makes the node's screen position and the popover's
    /// distance from it derivable from ONE grep.
    private func traceQuickLookAnchor(nodeID: String, layout: CGPoint, anchor: CGPoint) {
        AglogTrace.event(
            "quicklook_anchor",
            "node=\(nodeID)",
            "layout=\(AglogTrace.pt(layout))",
            "anchor=\(AglogTrace.pt(anchor))",
            "vp=\(AglogTrace.vp(model.viewport))"
        )
    }

    private var quickLookPresented: Binding<Bool> {
        let anchored = model.quickLookID != nil
            && model.quickLookAnchorID.flatMap { model.position(of: $0) } != nil
        return Binding(
            get: { anchored },
            set: { presented in
                // Native dismiss-on-outside-interaction routes back to the
                // model so no stale quick-look state survives.
                if !presented { model.dismissQuickLook() }
            }
        )
    }

    // MARK: - Gestures (FR-5; pan = the M2.5a 1:1 fix)

    /// One drag does both jobs: start on a node's DRAWN body (no pointer slop
    /// on the drag-start classification — the slop was what kept turning pan
    /// attempts into hub drags on the dense real graph) → drag that node,
    /// clamped to the visible canvas so a hub can never be flung off screen;
    /// otherwise pan 1:1 through the PanSession seam, rubber-band clamped so
    /// the graph can never be flung fully out of view. No residual momentum.
    ///
    /// M2.8: classification LATCHES — `draggedNodeID` set or the pan session
    /// begun — so this decision runs ONCE per drag. The per-event re-begin was
    /// the pan-fling root cause (see `PanSession.begin`), and latching also
    /// stops the O(n) hit-test re-running on every event. Every event lands in
    /// the evidence trace (`~/Library/Logs/aglog-trace.log`).
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if draggedNodeID == nil, !panSession.isActive {
                    let hit = hitTest(value.startLocation, slop: 0)
                    if let hit {
                        draggedNodeID = hit
                    } else {
                        panSession.begin(from: model.viewport)
                    }
                    traceClassification(start: value.startLocation, hit: hit)
                }
                if let id = draggedNodeID {
                    // Node drags clamp to the visible canvas (+ slop): a
                    // mis-grabbed hub can never carry part of the graph away.
                    let target = model.viewport.clampedNode(
                        model.viewport.toGraph(value.location),
                        in: model.canvasSize ?? .zero
                    )
                    AglogTrace.event(
                        "drag_node",
                        "id=\(id)",
                        "ptr=\(AglogTrace.pt(value.location))",
                        "target=\(AglogTrace.pt(target))"
                    )
                    model.moveNode(id, to: target)
                } else if let updated = panSession.update(
                    cumulative: CGSize(width: value.translation.width, height: value.translation.height),
                    rubberBanding: model.contentBounds,
                    in: model.canvasSize ?? .zero
                ) {
                    AglogTrace.event(
                        "drag_pan",
                        "ptr=\(AglogTrace.pt(value.location))",
                        "cum=\(AglogTrace.sz(value.translation))",
                        "before=\(AglogTrace.vp(model.viewport))",
                        "after=\(AglogTrace.vp(updated))"
                    )
                    model.viewport = updated
                }
            }
            .onEnded { _ in
                AglogTrace.event(
                    "drag_end",
                    "classified=\(draggedNodeID != nil ? "node-drag" : "pan")"
                )
                draggedNodeID = nil
                panSession.end()
            }
    }

    /// M2.8 evidence: the pan-vs-node CLASSIFICATION with its full hit-test
    /// inputs, one line per drag start — `edgeDist` (pointer to the nearest
    /// node's drawn edge) vs that node's drawn radius convicts or acquits
    /// node-capture at the user's zoom, no ambiguity.
    private func traceClassification(start: CGPoint, hit: String?) {
        var nearestID = "none"
        var nearestEdgeDistance = CGFloat.greatestFiniteMagnitude
        var nearestDrawnRadius: CGFloat = 0
        let positions = displayPositions(model.displayNodes)
        for node in model.displayNodes {
            guard let position = positions[node.id] else { continue }
            let center = model.viewport.toView(position)
            let edge = hypot(start.x - center.x, start.y - center.y) - drawnRadius(for: node)
            if edge < nearestEdgeDistance {
                nearestEdgeDistance = edge
                nearestID = node.id
                nearestDrawnRadius = drawnRadius(for: node)
            }
        }
        AglogTrace.event(
            "drag_classify",
            "start=\(AglogTrace.pt(start))",
            "scale=\(AglogTrace.num(model.viewport.scale))",
            "nodes=\(model.displayNodes.count)",
            "hit=\(hit ?? "none")",
            "nearest=\(nearestID)",
            "edgeDist=\(nearestEdgeDistance == .greatestFiniteMagnitude ? "na" : AglogTrace.num(nearestEdgeDistance))",
            "drawnR=\(AglogTrace.num(nearestDrawnRadius))",
            "decision=\(hit != nil ? "node-drag" : "pan")"
        )
    }

    /// Zoom centered on the pointer (FR-5) — anchored at the gesture's start
    /// location (this SDK's MagnifyGesture reports `startLocation`, not the
    /// moving pointer). Trackpad pinch; mouse users have the wheel/slider.
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let factor = value.magnification / lastMagnification
                lastMagnification = value.magnification
                AglogTrace.event(
                    "pinch",
                    "factor=\(AglogTrace.num(factor))",
                    "anchor=\(AglogTrace.pt(value.startLocation))"
                )
                model.zoom(by: factor, around: value.startLocation, source: "pinch")
            }
            .onEnded { _ in
                lastMagnification = 1
            }
    }

    private var tapGesture: some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                if let id = hitTest(value.location) {
                    // Double-click a super-node: explode ⇄ collapse (M2.5a).
                    let isDouble = doubleClick.registerTap(
                        on: id,
                        at: value.location,
                        timestamp: Date().timeIntervalSinceReferenceDate
                    )
                    if isDouble, model.isGroupNode(id) {
                        // The explode is the intent — no quick-look lingers.
                        model.dismissQuickLook()
                        model.toggleGroup(id)
                    } else {
                        // Tier 1 (M2.6): click = the deliberate quick-look
                        // (hover owns highlight; the summary's "Open in
                        // Inspector" is the escalation path). The click
                        // still drives the shared selection.
                        model.presentQuickLook(for: id)
                    }
                } else {
                    model.selection = nil
                    model.dismissQuickLook()
                }
            }
    }

    // MARK: - Wheel / right-click wiring (state lives in the model)

    private func handleRightClick(_ location: CGPoint) {
        guard model.hasPayload else { return }
        if let id = hitTest(location) {
            contextTarget = model.isGroupNode(id) ? .group(id: id) : .node(id: id)
        } else {
            contextTarget = .canvas
        }
    }

    // MARK: - Auto-fit (once per picture)

    /// Fit the laid-out graph into the canvas once per picture — the INITIAL
    /// view only. Grouping changes (M2.6, user-directed) never come through
    /// here anymore: the model fills the visible viewport at the current
    /// zoom instead (see `GraphModel.fillVisibleViewport`), so this latch
    /// stays set for the whole session unless a fresh payload arrives with
    /// no laid-out picture. Latches only when a fit actually applied
    /// (retries until the canvas has a size).
    private func fitToContentIfNeeded() {
        guard !didAutoFit, !model.displayNodes.isEmpty else { return }
        if model.fitToView() {
            didAutoFit = true
        }
    }

    // MARK: - Window toolbar (USER-DIRECTED 2026-12-02 course correction:
    // the in-content control bar was the wrong call — "the toolbar should
    // remain part of the main window's toolbar instead of a floating thing
    // on top of the graph view. That is more idiomatic." The standard window
    // toolbar is back; the original overlap bug is fixed WITHIN that model,
    // not by abandoning it.)
    //
    // Mechanism: every item is declared HERE — inside the inspected detail
    // content — so the detail's narrowed region owns their layout and they
    // can never overlap the inspector panel. There are NO window-level
    // items outside the narrowing region, and NO `.searchable` (its managed
    // window-width field was the original overlap bug) — the search field is
    // a plain TextField in a ToolbarItem driving the same FR-7 model text
    // (matching/dimming is model-side and tested). Items disable honestly
    // without a payload (the disconnected surface shows alone); the toolbar
    // chrome itself stays.
    //
    // M2.8 LAYOUT (USER-DIRECTED, third report: "the toggle inspector and
    // recenter buttons are inside the search box when the inspector is
    // closed… Search box should be on the far right"): the search field sits
    // to the RIGHT of the filter/recenter items with a hard-bounded width
    // (170pt — a TextField is width-greedy; the bound is what keeps it from
    // swallowing its neighbors). Every item carries an accessibility
    // identifier (the XCUI geometry gates query them) and reports its global
    // frame to the evidence trace.
    //
    // M2.9 CAPSULE ISOLATION (CONVICTED BY THE USER'S FOURTH REPORT: "the
    // buttons are still inside the search box, but on the left side of it
    // now"): on macOS 26 the Liquid Glass toolbar merges ADJACENT items on
    // the same edge into ONE glass capsule — separate `ToolbarItem`s (even
    // separate `ToolbarItemGroup`s) do NOT get separate capsules, so
    // Recenter + Toggle Inspector were rendering inside the search field's
    // shared capsule background. The split is `ToolbarSpacer(.fixed)`: it
    // ends the capsule before the search item, so the field stands alone
    // (its own 170pt capsule) with the buttons fully outside it. The search
    // field stays its own `ToolbarItem` (never a group-mate of the buttons)
    // and its width stays FIXED (`.frame(width:)` — ideal+min+max, not
    // merely a maxWidth) so it can never grow into anyone.
    //
    // 2026-12-08 TRAILING LAYOUT (USER-DIRECTED: "it would make sense for
    // the show inspector button to be over on the right where the pop out is
    // currently. it does not make much sense for it to share a capsule with
    // the recenter graph button"): Recenter is now ALONE in its
    // `ToolbarItemGroup`; the inspector toggle is a separate plain
    // `ToolbarItem` declared after the search and the SECOND
    // `ToolbarSpacer(.fixed)`. Automatic placement keeps it INSIDE the
    // detail section — the region that narrows with the inspector — so it
    // rides the detail layout rather than the window-trailing slot, and
    // sits flush right (standard inset only) when closed. (The 2026-12-08
    // first cut used `.primaryAction`; the window-trailing slot sits
    // OUTSIDE the detail section's narrowing — the VM trace convicted it:
    // open, the toggle sat over the panel's band; close, it traveled only
    // ~18pt and its resting position depended on the section's animated
    // width, the intermittent-gap mechanism.) The toggle stays in the MAIN toolbar
    // because it is also the OPEN affordance; the pop-out it used to sit
    // beside now lives INSIDE the panel (ContentView), riding the panel's
    // own slide. The SECOND `ToolbarSpacer(.fixed)` keeps it out of the
    // search field's glass capsule (the M2.8/M2.9 lesson: separate
    // items/groups are not enough). Final order:
    // filters | recenter | spacer | search (170pt) | spacer | toggle

    @ToolbarContentBuilder
    private var graphToolbar: some ToolbarContent {
        ToolbarItemGroup {
            timeWindowPicker
            typeFilterMenu
            groupByMenu
        }
        // View action, ALONE in its own item group (2026-12-08 user
        // directive): one semantic action, one capsule — the inspector
        // toggle no longer shares it.
        ToolbarItemGroup {
            recenterButton
        }
        // The Liquid Glass capsule split (macOS 26): ends the shared glass
        // background here so the search field's capsule contains ONLY the
        // field — the convicted "buttons inside the search box" geometry.
        ToolbarSpacer(.fixed)
        // The search field, alone in its capsule, fixed 170pt wide — or,
        // below the feasible toolbar width, the magnifier button that
        // expands it back (M2.10: the field never silently vanishes; it
        // degrades and returns). It is no longer trailing-most: the user's
        // 2026-12-08 directive puts the inspector toggle to its right.
        ToolbarItem {
            searchItem
        }
        // The SECOND capsule split (2026-12-08): the toggle is the detail
        // section's trailing item, but must not join the search field's
        // glass capsule on the way there. PLAIN `ToolbarItem` — automatic
        // placement keeps it in the detail section (the region that
        // narrows with the panel); `.primaryAction` was window-trailing,
        // outside the narrowing, and is the convicted intermittent-gap
        // construction.
        ToolbarSpacer(.fixed)
        ToolbarItem {
            inspectorToggleButton
        }
    }

    // MARK: - M2.10 search presentation (window min + collapse-to-button)

    /// Re-evaluates the search presentation for the current layout: the
    /// toolbar section over this content shares its width, the collapse
    /// threshold comes from the MEASURED widths of the flexible items
    /// (fallback estimate until measured), and the field counts as active
    /// while focused or holding text. See `ToolbarSearchPresentation` for
    /// the (unit-tested) rules.
    private func updateSearchPresentation() {
        let measured = measuredToolbarItemWidths.values.map { $0 }
        searchPresentation.update(
            availableWidth: model.canvasSize?.width,
            feasibleWidth: GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: measured),
            fieldActive: searchFieldFocused || !model.searchText.isEmpty
        )
    }

    /// The search toolbar item in its two presentations — the field, or
    /// (below the feasible toolbar width) the magnifier button that expands
    /// it back. BOTH carry the `toolbar.search` identifier: the search
    /// affordance exists at EVERY width (the XCUI gates query it cold),
    /// which is the fix for the reported "field disappears entirely" — the
    /// fixed-width field used to be dropped by the toolbar layout once it
    /// stopped fitting.
    @ViewBuilder
    private var searchItem: some View {
        if searchPresentation.isCollapsed {
            collapsedSearchButton
        } else {
            searchField
        }
    }

    /// The collapsed search: a magnifier button that expands the field back
    /// (rearranging the toolbar) — the user's chosen degradation, per the
    /// HIG's trailing-edge rule ("items on the trailing edge remain visible
    /// at all window sizes"). The system's overflow menu stays the last
    /// resort for anything else.
    private var collapsedSearchButton: some View {
        Button {
            searchPresentation.expandRequested()
        } label: {
            Label("Search", systemImage: "magnifyingglass")
        }
        .accessibilityLabel("Search labels or ids")
        .help("Expand the search field")
        .disabled(!model.hasPayload)
        .modifier(ToolbarTag(id: "toolbar.search"))
    }

    /// Tag a toolbar item: the XCUI geometry gates query the identifier, and
    /// every geometry change reports the global frame to the trace (deduped
    /// in `AglogTrace.frame`) — the overlap/swallowing reports get real
    /// numbers, from the user's machine and from the test runner alike.
    private struct ToolbarTag: ViewModifier {
        let id: String
        func body(content: Content) -> some View {
            content
                .accessibilityIdentifier(id)
                .modifier(TraceFrame(id: id))
        }
    }

    /// Frame-only trace tags now live in `App/Support/TraceFrame.swift`
    /// (shared with the quick-look anchor/popover evidence pair).

    private var timeWindowPicker: some View {
        Picker("Time window", selection: timeWindowBinding) {
            ForEach(GraphFilters.DaysWindow.allCases, id: \.self) { window in
                Text(window.title).tag(window)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 232)
        .accessibilityLabel("Time window filter")
        .disabled(!model.hasPayload)
        .modifier(ToolbarTag(id: "toolbar.timeWindow"))
    }

    /// FR-7 search as a standard toolbar text field (the spec requires the
    /// matching/dimming BEHAVIOR — model-side and tested — not a
    /// `.searchable` window field). The 170pt frame is FIXED (M2.9:
    /// `.frame(width:)` pins ideal+min+max — not merely a maxWidth). Fixed
    /// `ToolbarSpacer`s on BOTH sides keep its glass capsule pure: upstream
    /// from the recenter/filter actions (M2.9's "buttons inside the search
    /// box" conviction), and downstream from the inspector toggle after the
    /// 2026-12-08 trailing-layout directive.
    ///
    /// M2.10 STYLING (the off-center, overly-opaque placeholder report): the
    /// field no longer forces `.roundedBorder` — that style is DEPRECATED on
    /// the current SDK and is the FORM-field look (an opaque, bordered
    /// NSTextField with its own placeholder metrics) that did not match the
    /// neighbors' Liquid Glass capsules. The field now uses the
    /// context-sensitive default (`.automatic` — "the recommended style
    /// based on the current platform and the text field's context within
    /// the view hierarchy"), which in a macOS 26 toolbar renders the native
    /// toolbar-field look.
    private var searchField: some View {
        @Bindable var model = model
        return TextField("Search labels or ids", text: $model.searchText)
            .textFieldStyle(.automatic)
            .frame(width: GraphToolbarMetrics.searchFieldWidth)
            .focused($searchFieldFocused)
            .onAppear {
                // M2.10: expanding from the collapsed button requests focus
                // — consume it when the field mounts so the expanded field is
                // keyboard-ready (text survives in the model untouched).
                if searchPresentation.focusRequested {
                    searchFieldFocused = true
                    searchPresentation.focusConsumed()
                }
            }
            .accessibilityLabel("Search labels or ids")
            .disabled(!model.hasPayload)
            .modifier(ToolbarTag(id: "toolbar.search"))
    }

    /// M2.10: records a flexible toolbar item's measured content width (the
    /// collapse threshold adapts to the real rendering instead of a guess).
    private func measuredWidth(id: String) -> some ViewModifier {
        MeasuredToolbarItemWidth { width in
            if measuredToolbarItemWidths[id] != width {
                measuredToolbarItemWidths[id] = width
                updateSearchPresentation()
            }
        }
    }

    /// The measurement half of `measuredWidth(id:)` (SwiftUI has no
    /// lightweight "inspect a child's width" modifier on the parent).
    private struct MeasuredToolbarItemWidth: ViewModifier {
        let onChange: (CGFloat) -> Void
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                onChange(width)
            }
        }
    }

    /// Recenter (⇧⌘R — the shortcut is owned by the View menu, M2.7; the
    /// toolbar button keeps its visible label + help).
    private var recenterButton: some View {
        Button {
            model.recenter()
        } label: {
            Label("Recenter", systemImage: "scope")
        }
        .accessibilityLabel("Recenter on selection, or the graph center")
        .help("Recenter (⇧⌘R) — centers the current selection, else the graph, at the current zoom")
        .disabled(!model.hasPayload)
        .modifier(ToolbarTag(id: "toolbar.recenter"))
        .modifier(measuredWidth(id: "recenter"))
    }

    /// Inspector toggle at the detail section's trailing edge (2026-12-08
    /// user directive — it used to share Recenter's capsule). A plain
    /// `ToolbarItem` after the search + second fixed spacer: automatic
    /// placement keeps it in the detail section, so it rides the detail
    /// layout as the section narrows (not the window-trailing slot), and
    /// sits flush right (standard inset only) when closed. It stays in the
    /// MAIN toolbar because it is also the OPEN affordance. The stable AX
    /// id and measured width are load-bearing (the toggle gate + M2.10
    /// collapse math).
    private var inspectorToggleButton: some View {
        Button {
            model.inspectorPresented.toggle()
        } label: {
            Label("Toggle Inspector", systemImage: "sidebar.trailing")
        }
        .accessibilityLabel("Toggle inspector")
        .help("Show or hide the inspector")
        .modifier(ToolbarTag(id: "toolbar.toggleInspector"))
        .modifier(measuredWidth(id: "toggleInspector"))
    }

    /// Type filters with Select All / Deselect All (live-user addition).
    private var typeFilterMenu: some View {
        Menu {
            Button("Select All") {
                Task { await model.setAllTypesVisible(true) }
            }
            .accessibilityLabel("Show every node type")
            Button("Deselect All") {
                Task { await model.setAllTypesVisible(false) }
            }
            .accessibilityLabel("Hide every node type")
            Divider()
            ForEach(NodeType.allCases, id: \.self) { type in
                Toggle(
                    "\(type.rawValue) nodes",
                    isOn: typeToggleBinding(type)
                )
            }
        } label: {
            Label("Type filters", systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Node type filters")
        .disabled(!model.hasPayload)
        .modifier(measuredWidth(id: "typeFilter"))
    }

    /// Group by: None / Project / Session / Kind / Semantic (M2.6 enables
    /// the server-backed semantic mode — spec §3.2 `GET /api/v1/cluster`),
    /// plus the k submenu (Default / 2 / 3 / 5 / 8 — a submenu with
    /// checkmarks, the macOS idiom for a small discrete setting) and the
    /// M2.11 Distribution submenu (Strict Bands / Force Only / Auto). All
    /// three affordances (toolbar, View menu, context menu) drive the SAME
    /// model path. Semantic fetch failures surface as the inline grouping
    /// banner, never a crash.
    private var groupByMenu: some View {
        Menu {
            Picker("Group by", selection: groupByBinding) {
                ForEach(GroupByMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Divider()
            semanticKSubmenu
            Divider()
            distributionSubmenu
        } label: {
            Label("Group by", systemImage: "square.stack.3d.up")
        }
        .accessibilityLabel("Group nodes by project, session, kind, or semantic cluster")
        .help("Aggregates nodes into labeled super-nodes; double-click a super-node to explode it")
        .disabled(!model.hasPayload)
        .modifier(measuredWidth(id: "groupBy"))
    }

    /// The Distribution submenu (M2.11, plan Step 2e — USER-DIRECTED
    /// 2026-12-03: "perhaps a selectable distribution method and/or some
    /// sort of heuristic to automatically try to choose an optimal
    /// display?"): Strict Bands (the topology-aware arrangement — default),
    /// Force Only (the raw force layout, cover-scaled), Auto (the
    /// crossing-pressure heuristic picks per payload). Checkmark idiom for
    /// a small discrete setting; persists across relaunches (AppConfig).
    private var distributionSubmenu: some View {
        Menu("Distribution") {
            Picker("Distribution", selection: distributionMethodBinding) {
                ForEach(DistributionMethod.allCases, id: \.self) { method in
                    Text(method.rawValue).tag(method)
                }
            }
        }
        .disabled(!model.hasPayload)
        .help("How grouped nodes are arranged — Auto measures each method and picks the least-crossing one")
    }

    /// The SAME distribution path the View menu and context menu drive.
    private var distributionMethodBinding: Binding<DistributionMethod> {
        Binding(
            get: { model.distributionMethod },
            set: { method in Task { await model.setDistributionMethod(method) } }
        )
    }

    /// The k control (M2.6): Default omits the `k` parameter (the server's
    /// own default, spec §3.2); the offered values cover fine→coarse
    /// clustering. Changing k re-fetches + re-groups when semantic mode is
    /// active, and persists across relaunches (AppConfig).
    private var semanticKSubmenu: some View {
        Menu("Semantic k") {
            Picker("Semantic k", selection: semanticKBinding) {
                Text("Default").tag(0)
                ForEach([2, 3, 5, 8], id: \.self) { k in
                    Text(String(k)).tag(k)
                }
            }
        }
        .disabled(!model.hasPayload)
        .help("Neighbors per node in semantic clustering — smaller k, finer clusters")
    }

    private var semanticKBinding: Binding<Int> {
        Binding(
            get: { model.semanticK },
            set: { k in Task { await model.setSemanticK(k) } }
        )
    }

    private var timeWindowBinding: Binding<GraphFilters.DaysWindow> {
        Binding(
            get: { model.filters.daysWindow },
            set: { window in Task { await model.setTimeWindow(window) } }
        )
    }

    private func typeToggleBinding(_ type: NodeType) -> Binding<Bool> {
        Binding(
            get: { model.filters.isVisible(type) },
            set: { visible in
                model.setTypeVisible(type, visible)
                // Group membership derives from the visible graph.
                if model.aggregation.mode != .none {
                    Task { await model.refreshGroupedLayout() }
                }
            }
        )
    }

    private var groupByBinding: Binding<GroupByMode> {
        Binding(
            get: { model.aggregation.mode },
            set: { mode in Task { await model.setGrouping(mode) } }
        )
    }

    // MARK: - Context menu (M2.7 — a thin mapping over the affordance model)

    /// Every item routes through an EXISTING model path: selection (the same
    /// as a click), the FR-21 verbatim-JSON copy mechanism, explode/collapse,
    /// and the viewport commands the menu bar and canvas controls share.
    @ViewBuilder
    private var contextMenuContent: some View {
        switch contextTarget {
        case .node(let id):
            ForEach(GraphContextMenu.actions(target: .node(id: id), payloadLoaded: model.hasPayload)) { action in
                contextMenuItem(action, id: id)
            }
        case .group(let id):
            ForEach(GraphContextMenu.actions(
                target: .group(id: id),
                payloadLoaded: model.hasPayload,
                isGroupExploded: model.aggregation.isExploded(id)
            )) { action in
                contextMenuItem(action, id: id)
            }
        case .canvas:
            let actions = GraphContextMenu.actions(target: .canvas, payloadLoaded: model.hasPayload)
            let shown = actions.filter {
                $0.kind == .fitToView || $0.kind == .recenter || $0.kind == .showInspectorPanel
            }
            ForEach(shown) { action in
                contextMenuItem(action, id: nil)
            }
            Menu("Group By") {
                Picker("Group By", selection: groupByBinding) {
                    ForEach(GroupByMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                semanticKSubmenu
                Divider()
                distributionSubmenu
            }
            .disabled(!canvasActionEnabled(.setGrouping(.none), in: actions))
            Menu("Filter") {
                Button("Select All Types") {
                    Task { await model.setAllTypesVisible(true) }
                }
                Button("Deselect All Types") {
                    Task { await model.setAllTypesVisible(false) }
                }
            }
            .disabled(!canvasActionEnabled(.selectAllTypes, in: actions))
        }
    }

    /// The enabled rule comes from the affordance model — the menu builds
    /// exactly what it says, nothing invented.
    private func canvasActionEnabled(
        _ kind: GraphContextAction.Kind,
        in actions: [GraphContextAction]
    ) -> Bool {
        actions.first { $0.kind == kind }?.isEnabled ?? false
    }

    @ViewBuilder
    private func contextMenuItem(_ action: GraphContextAction, id: String?) -> some View {
        Button(action.title) {
            switch action.kind {
            case .inspect, .inspectRepresentative:
                // Tier 2 escalation — the same path the popover's
                // "Open in Inspector" drives (M2.6).
                guard let id else { return }
                model.inspect(id)
            case .inspectInPanel:
                // Tier 3 escalation: the panel studies the clicked node
                // (or the current selection from the canvas menu).
                if let id { model.inspect(id) }
                model.showInspectorPanel()
            case .showInspectorPanel:
                model.showInspectorPanel()
            case .copyID, .copyGroupID:
                guard let id else { return }
                PasteboardWriter.copy(id)
            case .copyJSON:
                guard let id else { return }
                // M2.12: through the model's seam — the verbatim `/doc`
                // payload at the revision the user is viewing.
                Task { await model.copyRawJSON(for: id) }
            case .recenterHere:
                guard let id else { return }
                if let position = model.position(of: id) {
                    model.recenter(on: position)
                }
            case .toggleExplode:
                guard let id else { return }
                model.toggleGroup(id)
            case .fitToView, .recenter, .setGrouping, .selectAllTypes, .deselectAllTypes:
                break // canvas-only affordances, handled above
            }
        }
        .disabled(!action.isEnabled)
    }

    // MARK: - Zoom overlay (visible zoom controls — mouse users' affordance)

    private var zoomPercent: Int {
        Int((model.viewport.scale * 100).rounded())
    }

    /// The visible zoom control (USER-DIRECTED: "if it is there it isn't
    /// obvious"): −/+/slider showing the current zoom level, floating over
    /// the canvas's bottom-trailing corner. ⌘−/⌘+ ride the VIEW MENU (M2.7 —
    /// the shortcuts are owned by .commands; the buttons keep their labels);
    /// the slider maps log-linearly over the zoom range through the same
    /// GraphViewport.
    private var zoomOverlay: some View {
        HStack(spacing: 10) {
            Button {
                model.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel("Zoom out")
            .help("Zoom out (⌘−)")

            Slider(value: zoomSliderBinding, in: 0...1)
                .frame(width: 130)
                .accessibilityLabel("Zoom level")
                .accessibilityValue("\(zoomPercent) percent")

            Button {
                model.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("Zoom in")
            .help("Zoom in (⌘+)")

            Text("\(zoomPercent)%")
                .monospacedDigit()
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)
                .accessibilityHidden(true) // the slider carries the value

            // Fit-to-view, colocated with the zoom controls (live-user
            // addition): the one-action "show me everything" reset.
            Button {
                model.fitToView()
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
            }
            .accessibilityLabel("Fit graph to view")
            .help("Fit to view (⌘0) — zooms to show the whole graph")
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom controls")
        .help("Scroll to zoom; hold ⌘ and scroll to pan. ⌘0 fits the graph.")
    }

    private var zoomSliderBinding: Binding<Double> {
        Binding(
            get: { GraphViewport.sliderPosition(forScale: model.viewport.scale) },
            set: { position in
                model.setZoomScale(GraphViewport.scale(forSliderPosition: position))
            }
        )
    }

    // MARK: - Coordinate transforms & hit-testing

    /// Drawn radius: plain nodes scale with zoom (clamped for legibility);
    /// super-nodes scale with their member count.
    private func drawnRadius(for node: GraphModel.DisplayNode) -> CGFloat {
        node.isSuper
            ? GraphViewport.superNodeRadius(memberCount: node.memberCount, at: model.viewport.scale)
            : GraphViewport.nodeRadius(at: model.viewport.scale)
    }

    /// Topmost node under the location (reverse draw order). `slop` is the
    /// pointer tolerance beyond the DRAWN radius: taps/hover use the default
    /// (generous); the drag-start classification passes 0 — only a node's
    /// drawn body grabs the drag, so empty-space pans stay pans even on the
    /// dense real graph (the M2 flat 12pt floor + slop made ~half the canvas
    /// grabbable, turning pans into hub drags — the fling).
    private func hitTest(_ location: CGPoint, slop: CGFloat = GraphViewport.hitSlop) -> String? {
        let positions = displayPositions(model.displayNodes)
        for node in model.displayNodes.reversed() {
            guard let position = positions[node.id] else { continue }
            let center = model.viewport.toView(position)
            let hitRadius = GraphViewport.hitRadius(nodeRadius: drawnRadius(for: node), slop: slop)
            if hypot(location.x - center.x, location.y - center.y) <= hitRadius {
                return node.id
            }
        }
        return nil
    }

    /// Label landmarks: up to 16 highest-degree visible nodes (the mega-hubs on
    /// the real graph) stay labeled even zoomed out — they are what you orient
    /// by on a hub-heavy graph. Deterministic (degree desc, id asc).
    private static func landmarkIDs(links: [GraphLink]) -> Set<String> {
        var degree: [String: Int] = [:]
        for link in links {
            degree[link.source, default: 0] += 1
            degree[link.target, default: 0] += 1
        }
        return Set(
            degree.filter { $0.value >= 12 }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(16)
                .map(\.key)
        )
    }

    // MARK: - Selection (drives FR-2 inspector)

    private var accessibilitySummary: String {
        let nodes = model.displayNodes.count
        let links = model.displayLinks.count
        let grouping = model.aggregation.mode == .none ? "" : ", grouped by \(model.aggregation.mode.rawValue.lowercased())"
        return "Activity graph\(grouping), \(nodes) nodes and \(links) links visible"
    }
}

// MARK: - State-matrix views (this milestone's FR-20 empty states; the shared
// EmptyErrorStates module lands in M4 with the full state pass)

/// FR-20 first-run empty state: designed copy + a copyable example command.
struct GraphEmptyState: View {
    let reload: () -> Void

    private static let exampleCommand = "aglog session start --actor hermes --project \"My Project\""

    var body: some View {
        ContentUnavailableView {
            Label("No data yet", systemImage: "circle.hexagongrid")
        } description: {
            Text("Agents log with `aglog session start` — activities and knowledge appear here.")
        } actions: {
            HStack {
                Button {
                    PasteboardWriter.copy(Self.exampleCommand)
                } label: {
                    Label("Copy example command", systemImage: "doc.on.doc")
                }
                Button("Reload", action: reload)
            }
        }
        .textSelection(.enabled)
    }
}

/// M2.5a (live-user addition): all node types filtered out — the designed
/// all-hidden state, never a blank canvas.
struct GraphAllFilteredOutState: View {
    let showAll: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("All node types are hidden", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("Every node type is filtered out. Show some types to see the graph.")
        } actions: {
            Button("Show All Types", action: showAll)
                .buttonStyle(.borderedProminent)
        }
        .textSelection(.enabled)
    }
}

struct GraphErrorState: View {
    /// The verbatim error message (spec §3.1 envelope text) — the single
    /// surface that carries the connection failure when nothing was fetched.
    let message: String
    /// Retry = one action that re-probes the connection AND refetches.
    let retry: () -> Void
    /// FR-18: optional secondary action ("Start server") + spinner state.
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var secondaryActionInProgress: Bool = false
    var launchStatus: ServerLauncher.Phase? = nil

    /// What the error state's Copy affordance lands on the pasteboard: the
    /// FULL verbatim message — multi-line DecodingError text included
    /// (bug-report paste ready; the same contract as `LibraryErrorState`).
    var copyPayload: String { message }

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load the graph", systemImage: "exclamationmark.triangle")
        } description: {
            // 2026-12-03 report (the standing follow-up): the verbatim
            // DETAIL rides the shared selectable component — the whole
            // multi-line technical message copies (select the text, or
            // right-click and Copy); no more screenshot-and-retype to
            // file a bug.
            VStack(spacing: 6) {
                CopyableMessageText(text: message)
                Text("Check that `aglog serve` is running, then retry.")
                    .foregroundStyle(.tertiary)
            }
        } actions: {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Retry", action: retry)
                        .buttonStyle(.borderedProminent)
                    if secondaryActionInProgress {
                        if launchStatus == nil {
                            ProgressView()
                                .controlSize(.small)
                        }
                    } else if let secondaryActionTitle, let secondaryAction {
                        Button(secondaryActionTitle, action: secondaryAction)
                            .buttonStyle(.bordered)
                    }
                }
                if let launchStatus {
                    ServerLaunchStatusView(phase: launchStatus)
                }
            }
        }
        // State-level selection carries the TITLE copy too — the report
        // named the whole block ("Couldn't load the graph" included)
        // un-copyable.
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity) // never mid-canvas
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Couldn't load the graph. \(message)")
    }
}

/// Loading skeleton: placeholder nodes/edges while the graph fetches + lays out.
struct GraphLoadingSkeleton: View {
    private static let placeholders: [CGPoint] = (0..<14).map { index in
        CGPoint(
            x: 60 + CGFloat((index * 73) % 300) * 0.9,
            y: 50 + CGFloat((index * 131) % 220)
        )
    }

    var body: some View {
        ZStack {
            ForEach(0..<Self.placeholders.count, id: \.self) { index in
                Circle()
                    .fill(.quaternary)
                    .frame(width: 22, height: 22)
                    .position(Self.placeholders[index])
            }
            ForEach(0..<6, id: \.self) { index in
                Rectangle()
                    .fill(.quinary)
                    .frame(width: 160, height: 2)
                    .rotationEffect(.degrees(Double(index * 23 % 90 - 45)))
                    .position(Self.placeholders[index * 2])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading graph…").foregroundStyle(.secondary)
            }
            .padding()
        }
        .accessibilityLabel("Loading graph")
    }
}
