import SwiftUI

/// FR-4/FR-5/FR-6/FR-7: the graph view — SwiftUI `Canvas` rendering of
/// force-laid-out nodes (labeled circles colored by node type) and edges
/// (lines, color varying by rel), with pan / pointer-centered zoom / node drag /
/// hover highlight / click-select, toolbar time-window + type filters, and
/// `.searchable` label search with non-matching nodes dimmed.
///
/// Rendering notes (spec §6.1/NFR-1): the canvas is the CONTENT layer — no custom
/// backgrounds, no `glassEffect`, system materials and semantic colors only.
/// Labels are decluttered via `LabelPolicy` (priority + landmark nodes always
/// labeled, progressive collision-aware reveal with zoom — NFR-1 LOD). All
/// interactive elements carry labels (NFR-4d).
struct GraphView: View {
    @Environment(AppModel.self) private var appModel

    let model: GraphModel
    @Binding var selection: String?

    // Interaction state (view-local; FR-5 pan/zoom persist for the session).
    @State private var scale: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panAtDragStart: CGSize = .zero
    @State private var draggedNodeID: String?
    @State private var hoveredNodeID: String?
    @State private var lastMagnification: CGFloat = 1
    @State private var canvasSize: CGSize?
    @State private var didAutoFit = false

    private static let minimumScale: CGFloat = 0.05
    private static let maximumScale: CGFloat = 8
    private static let baseNodeRadius: CGFloat = 8

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .top) {
            content
            banners
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar { toolbarContent }
        .searchable(
            text: $model.searchText,
            placement: .toolbar,
            prompt: "Search labels or ids"
        )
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityChildren {
            // NFR-4b: every visible node exposed as a button, label = "label, type".
            ForEach(model.visibleNodes, id: \.id) { node in
                Button("\(node.label), \(node.type.rawValue)") {
                    select(node.id)
                }
                .accessibilityAddTraits(.isButton)
            }
        }
    }

    // MARK: - State matrix (loading / empty / populated / failed)

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            GraphLoadingSkeleton()
        case .empty:
            GraphEmptyState {
                Task { await model.retry() }
            }
        case .populated:
            canvasBody
        case .failed:
            if model.payload != nil {
                canvasBody // previous graph stays visible under the banner (FR-17)
            } else {
                GraphErrorState {
                    Task { await model.retry() }
                }
            }
        }
    }

    private var banners: some View {
        VStack(spacing: 8) {
            // FR-17: non-blocking disconnect banner with Reconnect.
            if appModel.state == .disconnected {
                banner(
                    icon: "wifi.slash",
                    text: appModel.lastError ?? "Disconnected from server",
                    actionTitle: "Reconnect"
                ) {
                    Task { await appModel.probeOnce() }
                }
            }
            if case .failed(let message) = model.phase {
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

    // MARK: - Canvas (FR-4 rendering)

    private var canvasBody: some View {
        Canvas { context, _ in
            let matchedIDs = model.matchedNodeIDs
            let positions = visiblePositions

            // Edges first (lines under circles), colored by rel (FR-4).
            for link in model.visibleLinks {
                guard let source = positions[link.source],
                      let target = positions[link.target]
                else { continue }
                let start = toViewSpace(source)
                let end = toViewSpace(target)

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

            // Nodes: labeled circles colored by node.type (FR-4).
            let nodeRadius = Self.nodeRadius(at: scale)
            for node in model.visibleNodes {
                guard let position = positions[node.id] else { continue }
                let center = toViewSpace(position)
                let dimmed = matchedIDs.map { !$0.contains(node.id) } ?? false
                let isHovered = hoveredNodeID == node.id
                let isSelected = selection == node.id
                let fillOpacity: Double = dimmed ? 0.15 : 1

                let circle = Path(ellipseIn: CGRect(
                    x: center.x - nodeRadius, y: center.y - nodeRadius,
                    width: nodeRadius * 2, height: nodeRadius * 2
                ))
                context.fill(circle, with: .color(NodeTypeColor.color(for: node.type).opacity(fillOpacity)))
                context.stroke(
                    circle,
                    with: .color(isSelected ? Color.primary : Color.primary.opacity(fillOpacity * 0.35)),
                    lineWidth: isSelected ? 2.5 : (isHovered ? 1.8 : 1)
                )

                // Hover ring (FR-5): slightly larger halo around the hovered node.
                if isHovered {
                    let halo = Path(ellipseIn: CGRect(
                        x: center.x - nodeRadius - 4, y: center.y - nodeRadius - 4,
                        width: (nodeRadius + 4) * 2, height: (nodeRadius + 4) * 2
                    ))
                    context.stroke(halo, with: .color(Color.primary.opacity(0.5)), lineWidth: 1)
                }
            }

            // Labels last, decluttered (FR-4 + NFR-1 LOD): priority nodes
            // (selected/hovered/search-matched) and landmark hubs are always
            // labeled; the rest appear progressively as the user zooms, with
            // collision-aware hiding in between (LabelPolicy, unit-tested).
            var priorityIDs = Set<String>()
            if let selected = selection { priorityIDs.insert(selected) }
            if let hovered = hoveredNodeID { priorityIDs.insert(hovered) }
            if let matched = matchedIDs { priorityIDs.formUnion(matched) }
            let visible = model.visibleNodes
            let labelIDs = LabelPolicy.visibleIDs(.init(
                scale: scale,
                nodeIDs: visible.map(\.id),
                labels: Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0.label) }),
                positions: positions,
                priorityIDs: priorityIDs,
                landmarkIDs: Self.landmarkIDs(links: model.visibleLinks)
            ))
            for node in visible where labelIDs.contains(node.id) {
                guard let position = positions[node.id] else { continue }
                let center = toViewSpace(position)
                let dimmed = matchedIDs.map { !$0.contains(node.id) } ?? false
                let text = Text(node.label)
                    .font(.caption)
                    .foregroundStyle(dimmed ? Color.secondary.opacity(0.3) : Color.secondary)
                context.draw(text, at: CGPoint(x: center.x, y: center.y + nodeRadius + 9))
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

    /// Position lookup for visible nodes (layout ∪ session drag overrides).
    private var visiblePositions: [String: CGPoint] {
        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(model.visibleNodes.count)
        for node in model.visibleNodes {
            if let position = model.position(of: node.id) { positions[node.id] = position }
        }
        return positions
    }

    // MARK: - Gestures (FR-5)

    /// One drag does both jobs: hit a node at gesture start → drag that node
    /// (session-persisted reposition); otherwise pan the canvas.
    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if draggedNodeID == nil {
                    if let hit = hitTest(value.startLocation) {
                        draggedNodeID = hit
                    } else {
                        panAtDragStart = pan
                    }
                }
                if let id = draggedNodeID {
                    model.moveNode(id, to: toGraphSpace(value.location))
                } else {
                    pan = CGSize(
                        width: panAtDragStart.width + value.translation.width,
                        height: panAtDragStart.height + value.translation.height
                    )
                }
            }
            .onEnded { _ in
                draggedNodeID = nil
            }
    }

    /// Zoom centered on the pointer (FR-5) — anchored at the gesture's start
    /// location (this SDK's MagnifyGesture reports `startLocation`, not the
    /// moving pointer).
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
                    select(id)
                } else {
                    selection = nil
                }
            }
    }

    // MARK: - Toolbar (FR-6)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Time window", selection: timeWindowBinding) {
                ForEach(GraphFilters.DaysWindow.allCases, id: \.self) { window in
                    Text(window.title).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Time window filter")

            Menu {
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
            set: { visible in model.setTypeVisible(type, visible) }
        )
    }

    // MARK: - Coordinate transforms & hit-testing

    private func toViewSpace(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * scale + pan.width, y: point.y * scale + pan.height)
    }

    private func toGraphSpace(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - pan.width) / scale, y: (point.y - pan.height) / scale)
    }

    /// Topmost node under the location (reverse draw order), generous hit radius.
    private func hitTest(_ location: CGPoint) -> String? {
        let positions = visiblePositions
        let nodeRadius = Self.nodeRadius(at: scale)
        let hitRadius = max(nodeRadius, 12)
        for node in model.visibleNodes.reversed() {
            guard let position = positions[node.id] else { continue }
            let center = toViewSpace(position)
            if hypot(location.x - center.x, location.y - center.y) <= hitRadius {
                return node.id
            }
        }
        return nil
    }

    /// Node radius in view points: scales with zoom, clamped for legibility.
    private static func nodeRadius(at scale: CGFloat) -> CGFloat {
        min(max(baseNodeRadius * scale, 3), 18)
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

    // MARK: - Zoom & fit

    private func zoom(by factor: CGFloat, around location: CGPoint) {
        let newScale = min(max(scale * factor, Self.minimumScale), Self.maximumScale)
        let applied = newScale / scale
        // Keep the point under the pointer anchored (FR-5: zoom centered on pointer).
        pan = CGSize(
            width: location.x - (location.x - pan.width) * applied,
            height: location.y - (location.y - pan.height) * applied
        )
        scale = newScale
    }

    /// Fit the laid-out graph into the canvas once per layout (initial view).
    private func fitToContentIfNeeded() {
        guard !didAutoFit,
              let size = canvasSize,
              !model.layoutPositions.isEmpty
        else { return }
        didAutoFit = true

        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for position in model.layoutPositions.values {
            minX = min(minX, position.x); maxX = max(maxX, position.x)
            minY = min(minY, position.y); maxY = max(maxY, position.y)
        }
        guard maxX > minX, maxY > minY else { return }
        let fittedScale = min(
            size.width / (maxX - minX),
            size.height / (maxY - minY)
        )
        scale = min(max(fittedScale, Self.minimumScale), 1)
        pan = CGSize(
            width: (size.width - (maxX - minX) * scale) / 2 - minX * scale,
            height: (size.height - (maxY - minY) * scale) / 2 - minY * scale
        )
    }

    // MARK: - Selection (drives FR-2 inspector)

    private func select(_ id: String) {
        selection = id
    }

    private var accessibilitySummary: String {
        let nodes = model.visibleNodes.count
        let links = model.visibleLinks.count
        return "Activity graph, \(nodes) nodes and \(links) links visible"
    }
}

// MARK: - State-matrix views (this milestone's FR-20 empty state; the shared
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

struct GraphErrorState: View {
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load the graph", systemImage: "exclamationmark.triangle")
        } description: {
            Text("The server didn't answer. Check that `aglog serve` is running, then retry.")
        } actions: {
            Button("Retry", action: retry)
        }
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
