import SwiftUI

/// FR-4/FR-5/FR-6/FR-7 (+ M2.5a navigation & aggregation): the graph view —
/// SwiftUI `Canvas` rendering of force-laid-out nodes (labeled circles
/// colored by node type, or counted super-nodes when grouped) and edges
/// (lines, color varying by rel), with pan / pointer-centered zoom / node
/// drag / hover highlight / click-select, toolbar time-window + type filters,
/// `.searchable` label search with non-matching nodes dimmed, and the M2.5a
/// affordances: a visible zoom slider + −/+ buttons, scroll-wheel zoom (plain
/// wheel; ⌘+wheel pans), ⌘+/⌘− keyboard zoom, ⌘0 fit-to-view, a Recenter
/// button (⇧⌘R), and a "Group by" control (None/Project/Session/Kind + the
/// reserved, disabled Semantic slot).
///
/// ONE source of truth: every input modality drives the single
/// `GraphViewport` value (`@State viewport`) — slider, buttons, keyboard,
/// wheel, pinch and drag-pan are the same tested transform.
///
/// Rendering notes (spec §6.1/NFR-1): the canvas is the CONTENT layer — no
/// custom backgrounds behind the toolbar/inspector; the floating zoom control
/// and banners use the system `.regularMaterial` (the same standard material
/// treatment as M2's banners). Labels are decluttered via `LabelPolicy`
/// (priority + landmark nodes always labeled, progressive collision-aware
/// reveal with zoom — NFR-1 LOD); super-node labels always render (there are
/// few). All interactive elements carry labels (NFR-4d).
struct GraphView: View {
    @Environment(AppModel.self) private var appModel

    let model: GraphModel
    @Binding var selection: String?

    // Interaction state (view-local; FR-5 pan/zoom persist for the session).
    /// THE pan/zoom state — one GraphViewport for every input modality.
    @State private var viewport = GraphViewport()
    /// The drag-pan wiring seam (M2.5a retest fix): converts DragGesture's
    /// cumulative translations into exact per-event deltas — the seam tests
    /// pin fast/slow event sequences landing identically.
    @State private var panSession = PanSession()
    @State private var draggedNodeID: String?
    @State private var hoveredNodeID: String?
    @State private var lastMagnification: CGFloat = 1
    @State private var canvasSize: CGSize?
    @State private var didAutoFit = false
    @State private var doubleClick = DoubleClickDetector()

    /// Wheel-up (one notch ≈ 10pt of scroll delta) zooms in by this factor —
    /// the maps-app feel; trackpad deltas arrive continuously and zoom smoothly.
    private static let wheelZoomStep: CGFloat = 1.2
    private static let wheelNotchPoints: CGFloat = 10
    /// The −/+ buttons' and ⌘+/⌘−'s zoom step.
    private static let keyboardZoomStep: CGFloat = 1.25

    var body: some View {
        ZStack(alignment: .top) {
            content
            // In-content control bar (M2.5a retest fix): the graph view OWNS
            // all of its controls — time window, type filters, group-by,
            // search, recenter — inside the detail column the inspector
            // narrows, so nothing can ever overlap the inspector panel.
            // (Window-level toolbar items and `.searchable`'s window field
            // laid out at full window width regardless of `.inspector`.)
            //
            // Disconnected-state fix (live-user retest): the bar renders only
            // when a payload exists (decision: graph controls do nothing
            // without data — the connection surface shows alone), and every
            // state view fills the space so the bar can never end up in a
            // mid-canvas cluster (the collapsed-ZStack centering bug).
            VStack(spacing: 8) {
                if showsGraphSurface {
                    controlBar
                }
                banners
            }
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 0, trailing: 8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if showsGraphSurface {
                zoomOverlay
            }
        }
        #if os(macOS)
        .background(GraphWheelCatcher { delta, location, commandPressed in
            handleWheel(delta: delta, location: location, commandPressed: commandPressed)
        })
        #endif
        .task {
            // (Re)fetch on appearance only when there is nothing to show yet —
            // switching destinations preserves view state (FR-17).
            if model.payload == nil { await model.load() }
        }
        .onGeometryChange(for: CGSize.self) { proxy in proxy.size } action: { size in
            canvasSize = size
        }
        .onChange(of: model.layoutEpoch) {
            fitToContentIfNeeded()
        }
        .onChange(of: model.groupingEpoch) {
            // A new grouping is a new picture: re-fit once, then latch again.
            didAutoFit = false
            fitToContentIfNeeded()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityChildren {
            // NFR-4b: every visible node exposed as a button, label = "label, type"
            // (super-nodes: "label, group").
            ForEach(model.displayNodes, id: \.id) { node in
                Button("\(node.label), \(node.isSuper ? "group" : node.type.rawValue)") {
                    select(node.id)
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
                GraphErrorState(message: message) {
                    Task {
                        await appModel.probeOnce()
                        await model.retry()
                    }
                }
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
    /// connection message alone (live-user retest decision).
    private var showsGraphSurface: Bool {
        model.payload != nil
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
                    actionTitle: "Reconnect"
                ) {
                    Task { await appModel.probeOnce() }
                }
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
        }
        .padding()
    }

    private func banner(icon: String, text: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(text)
                .lineLimit(2)
                .accessibilityLabel(text)
            Spacer(minLength: 8)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        .frame(maxWidth: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Canvas (FR-4 rendering + M2.5a super-nodes)

    private var canvasBody: some View {
        Canvas { context, _ in
            let displayNodes = model.displayNodes
            let matchedIDs = model.matchedDisplayIDs
            let positions = displayPositions(displayNodes)
            let selectedGroupID = selection.flatMap { model.groupID(containing: $0) }

            // Edges first (lines under circles), colored by rel (FR-4).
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
                let isSelected = selection == node.id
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
            // always labeled (there are few); the rest appear progressively as
            // the user zooms, with collision-aware hiding in between.
            var priorityIDs = Set<String>()
            if let selected = selection { priorityIDs.insert(selected) }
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

    /// The content bounds in graph space (what fit/recenter/clamp measure).
    private var contentBounds: CGRect {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for node in model.displayNodes {
            guard let position = model.position(of: node.id) else { continue }
            minX = min(minX, position.x); maxX = max(maxX, position.x)
            minY = min(minY, position.y); maxY = max(maxY, position.y)
        }
        guard minX <= maxX, minY <= maxY else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: - Gestures (FR-5; pan = the M2.5a 1:1 fix)

    /// One drag does both jobs: start on a node's DRAWN body (no pointer slop
    /// on the drag-start classification — the slop was what kept turning pan
    /// attempts into hub drags on the dense real graph) → drag that node,
    /// clamped to the visible canvas so a hub can never be flung off screen;
    /// otherwise pan 1:1 through the PanSession seam, rubber-band clamped so
    /// the graph can never be flung fully out of view. No residual momentum.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if draggedNodeID == nil {
                    if let hit = hitTest(value.startLocation, slop: 0) {
                        draggedNodeID = hit
                    } else {
                        panSession.begin(from: viewport)
                    }
                }
                if let id = draggedNodeID {
                    // Node drags clamp to the visible canvas (+ slop): a
                    // mis-grabbed hub can never carry part of the graph away.
                    let target = viewport.clampedNode(viewport.toGraph(value.location), in: canvasSize ?? .zero)
                    model.moveNode(id, to: target)
                } else if let updated = panSession.update(
                    cumulative: CGSize(width: value.translation.width, height: value.translation.height),
                    rubberBanding: contentBounds,
                    in: canvasSize ?? .zero
                ) {
                    viewport = updated
                }
            }
            .onEnded { _ in
                draggedNodeID = nil
                panSession.end()
            }
    }

    /// Zoom centered on the pointer (FR-5) — anchored at the gesture's start
    /// location (this SDK's MagnifyGesture reports `startLocation`, not the
    /// moving pointer). Trackpad pinch; mouse users have the wheel/slider.
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let factor = value.magnification / lastMagnification
                lastMagnification = value.magnification
                zoom(by: factor, around: value.startLocation)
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
                        model.toggleGroup(id)
                    } else {
                        select(id)
                    }
                } else {
                    selection = nil
                }
            }
    }

    // MARK: - Wheel, keyboard, buttons, slider (all → GraphViewport)

    /// Plain wheel = zoom (maps-app convention); ⌘+wheel = pan (rubber-banded).
    private func handleWheel(delta: CGPoint, location: CGPoint, commandPressed: Bool) {
        guard let size = canvasSize else { return }
        if commandPressed {
            viewport = viewport.panned(
                by: CGSize(width: delta.x, height: delta.y),
                rubberBanding: contentBounds,
                in: size
            )
        } else {
            let factor = pow(Self.wheelZoomStep, -delta.y / Self.wheelNotchPoints)
            zoom(by: factor, around: location)
        }
    }

    /// Anchored zoom + clamp: the content always stays reachable after zoom.
    private func zoom(by factor: CGFloat, around anchor: CGPoint) {
        guard let size = canvasSize else { return }
        viewport = viewport
            .zoomed(by: factor, around: anchor)
            .clamped(contentBounds: contentBounds, in: size)
    }

    /// Absolute zoom (slider/keyboard) around the canvas center + clamp.
    private func zoom(toScale target: CGFloat) {
        guard let size = canvasSize else { return }
        viewport = viewport
            .zoomed(toScale: target, around: CGPoint(x: size.width / 2, y: size.height / 2))
            .clamped(contentBounds: contentBounds, in: size)
    }

    private func zoomStep(_ direction: Int) {
        zoom(toScale: viewport.scale * pow(Self.keyboardZoomStep, CGFloat(direction)))
    }

    /// Recenter (⇧⌘R): recentre on the current selection if any (falling back
    /// from a collapsed-group member to its super-node), else the graph
    /// centroid — at the CURRENT zoom. The one obvious way back.
    private func recenter() {
        guard let size = canvasSize else { return }
        let bounds = contentBounds
        guard bounds.width > 0 || bounds.height > 0 else { return }
        let target = model.recenterTarget(forSelection: selection)
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        viewport = viewport
            .centered(on: target, in: size)
            .clamped(contentBounds: bounds, in: size)
    }

    /// Fit-to-view (⌘0): the scale-reset counterpart to Recenter.
    private func fit() {
        guard let size = canvasSize else { return }
        let bounds = contentBounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        viewport = GraphViewport.fitting(contentBounds: bounds, in: size)
    }

    /// Fit the laid-out graph into the canvas once per picture (initial view,
    /// and again after each grouping-mode change via `groupingEpoch`).
    private func fitToContentIfNeeded() {
        guard !didAutoFit,
              let size = canvasSize,
              !model.displayNodes.isEmpty
        else { return }
        let bounds = contentBounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        didAutoFit = true
        viewport = GraphViewport.fitting(contentBounds: bounds, in: size)
    }

    // MARK: - In-content control bar (owns every graph control — see body)

    /// The graph's controls, rendered INSIDE the detail column (above the
    /// canvas): time window, type filters, group-by, search (FR-7 — the spec
    /// requires the search behavior, not a window-toolbar placement), and
    /// Recenter (⇧⌘R). Fit (⌘0) lives colocated with the zoom controls in the
    /// bottom-trailing overlay (live-user addition). Standard components only.
    private var controlBar: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Picker("Time window", selection: timeWindowBinding) {
                ForEach(GraphFilters.DaysWindow.allCases, id: \.self) { window in
                    Text(window.title).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 232)
            .accessibilityLabel("Time window filter")

            typeFilterMenu

            groupByMenu

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search labels or ids", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }
            .accessibilityLabel("Search labels or ids")

            Spacer(minLength: 8)

            Button {
                recenter()
            } label: {
                Label("Recenter", systemImage: "scope")
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .accessibilityLabel("Recenter on selection, or the graph center")
            .help("Recenter (⇧⌘R) — centers the current selection, else the graph, at the current zoom")
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Graph controls")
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
    }

    /// Group by: None / Project / Session / Kind, plus the reserved Semantic
    /// slot rendered disabled with a tooltip (server clustering lands in M2.5b).
    private var groupByMenu: some View {
        Menu {
            Picker("Group by", selection: groupByBinding) {
                ForEach([GroupByMode.none, .project, .session, .kind], id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button {} label: {
                Text("Semantic")
            }
            .disabled(true)
            .help("Semantic grouping requires server clustering support (coming soon)")
        } label: {
            Label("Group by", systemImage: "square.stack.3d.up")
        }
        .accessibilityLabel("Group nodes by project, session, or kind")
        .help("Aggregates nodes into labeled super-nodes; double-click a super-node to explode it")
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

    // MARK: - Zoom overlay (visible zoom controls — mouse users' affordance)

    private var zoomPercent: Int {
        Int((viewport.scale * 100).rounded())
    }

    /// The visible zoom control (USER-DIRECTED: "if it is there it isn't
    /// obvious"): −/+/slider showing the current zoom level, floating over the
    /// canvas's bottom-trailing corner. ⌘−/⌘+ ride the buttons; the slider
    /// maps log-linearly over the zoom range through the same GraphViewport.
    private var zoomOverlay: some View {
        HStack(spacing: 10) {
            Button {
                zoomStep(-1)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .keyboardShortcut("-", modifiers: .command)
            .accessibilityLabel("Zoom out")
            .help("Zoom out (⌘−)")

            Slider(value: zoomSliderBinding, in: 0...1)
                .frame(width: 130)
                .accessibilityLabel("Zoom level")
                .accessibilityValue("\(zoomPercent) percent")

            Button {
                zoomStep(1)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .keyboardShortcut("+", modifiers: .command)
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
                fit()
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
            }
            .keyboardShortcut("0", modifiers: .command)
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
            get: { GraphViewport.sliderPosition(forScale: viewport.scale) },
            set: { position in
                zoom(toScale: GraphViewport.scale(forSliderPosition: position))
            }
        )
    }

    // MARK: - Coordinate transforms & hit-testing

    /// Drawn radius: plain nodes scale with zoom (clamped for legibility);
    /// super-nodes scale with their member count.
    private func drawnRadius(for node: GraphModel.DisplayNode) -> CGFloat {
        node.isSuper
            ? GraphViewport.superNodeRadius(memberCount: node.memberCount, at: viewport.scale)
            : GraphViewport.nodeRadius(at: viewport.scale)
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
            let center = viewport.toView(position)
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

    /// Super-nodes select their representative member (deterministic), so the
    /// inspector keeps working on real documents.
    private func select(_ displayID: String) {
        selection = model.selectableID(for: displayID)
    }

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
    }
}

struct GraphErrorState: View {
    /// The verbatim error message (spec §3.1 envelope text) — the single
    /// surface that carries the connection failure when nothing was fetched.
    let message: String
    /// Retry = one action that re-probes the connection AND refetches.
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load the graph", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 6) {
                Text(message)
                Text("Check that `aglog serve` is running, then retry.")
                    .foregroundStyle(.tertiary)
            }
        } actions: {
            Button("Retry", action: retry)
                .buttonStyle(.borderedProminent)
        }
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
