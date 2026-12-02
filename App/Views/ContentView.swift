import SwiftUI

/// Sidebar destinations (FR-1): Projects / Library (Graph, Timeline, Knowledge) /
/// Curation (Review). M3: Graph, Timeline, and Knowledge are live; Review
/// renders its honest "in development" state until M4 (spec §6.3).
enum Destination: String, Hashable, CaseIterable, Identifiable {
    case graph
    case timeline
    case knowledge
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graph: "Graph"
        case .timeline: "Timeline"
        case .knowledge: "Knowledge"
        case .review: "Review"
        }
    }

    var systemImage: String {
        switch self {
        case .graph: "circle.hexagongrid"
        case .timeline: "calendar.day.timeline.left"
        case .knowledge: "book"
        case .review: "checklist"
        }
    }
}

/// NavigationSplitView shell (spec §6.2): sidebar → destination content →
/// trailing `.inspector` (FR-2). Selection state is shared: picking a graph node
/// presents the inspector; the inspector's drill-down keeps its own stack.
///
/// M2.5a→M2.7 toolbar history (USER-DIRECTED 2026-12-02 course correction):
/// the M2.5a retest removed the window toolbar because its items overlapped
/// the inspector — the wrong call. The standard window toolbar is BACK: the
/// graph controls (and the inspector toggle, which used to be an in-content
/// trailing overlay that stacked over Recenter) are toolbar items declared
/// INSIDE `GraphView` — the inspected detail content. There are no
/// window-level toolbar items outside the narrowed region, and no
/// `.searchable` field (its window-width managed field was the original
/// overlap bug; FR-7's search is a plain toolbar TextField driving the same
/// model text). No custom backgrounds behind the toolbar/inspector (§6.1).
///
/// M2.9 INSPECTOR ATTACHMENT (CONVICTED BY THE USER'S TRACE, 2026-12-02):
/// the M2.8 build attached `.inspector` inside the split view's DETAIL
/// builder — the WWDC23-10161 "detail column" construction — and the live
/// trace proved that on this macOS it presents as an OVERLAY: the panel
/// slides left 261pt at constant width (x 1803→1542→1812, w=270 throughout)
/// while NO content.detail / toolbar.* / canvas frame event fires — the
/// canvas and toolbar never reflow, the panel just slides over them
/// ("Inspector still overlaps rather than pushing"). The fix is the OTHER
/// WWDC23-10161 sanctioned construction for split views: the inspector
/// "placed entirely outside the navigation structure" — attached at the
/// ROOT of the NavigationSplitView — where it is a full-height trailing
/// COLUMN the split view lays out around: sidebar + detail narrow by the
/// column's width, and the toolbar sections declared inside the narrowed
/// columns reflow with them. The column width is pinned to 270 (the exact
/// width the user's trace already shows) so the acceptance grep is
/// deterministic. If THIS construction still overlays on the user's
/// machine, the remaining fallback is a manual two-column detail layout
/// (an animated-width trailing region that participates in layout) —
/// next round, not this one.
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    /// The graph scene's model, created by `AglogApp` (M2.7) so the menu bar
    /// (`.commands`) drives the SAME model paths as the toolbar/canvas —
    /// pan/zoom, selection, and inspector presentation live in it.
    @Environment(GraphModel.self) private var graphModel
    /// The inspector model is created by `AglogApp` (M2.6) so the docked
    /// column AND the Tier-3 panel window share ONE instance — two
    /// presentations of the same selection and drill-down stack.
    @Environment(InspectorModel.self) private var inspectorModel
    /// The M3 library model (projects + timeline + knowledge + export), also
    /// created by `AglogApp` — the sidebar, both Library views, the timeline
    /// toolbar button, and the File-menu ⌘E command all drive the same paths.
    @Environment(LibraryModel.self) private var libraryModel
    /// Tier 3 (M2.6): opens/focuses the pop-out inspector panel; wired into
    /// `graphModel.openInspectorPanel` so the View menu and context menus
    /// (which cannot reach this environment) drive the same path.
    @Environment(\.openWindow) private var openWindow

    @State private var destination: Destination? = .graph
    /// Guard for the transient export-confirmation timer (a newer success
    /// must never be dismissed by an older timer).
    @State private var exportConfirmationEpoch = 0

    var body: some View {
        // M3 (FR-10): the export result is an APP-LEVEL action result (the
        // File menu's ⌘E works from any destination), so its surface lives
        // here — in a VSTACK, not an overlay: the banner PUSHES the split
        // view down instead of z-fighting any view-local banner (the
        // one-surface-per-purpose rule holds by construction, not by luck).
        VStack(spacing: 0) {
            exportBanner
            splitView
        }
        .task {
            await appModel.run()
        }
        .task {
            // FR-1: the dynamic projects list loads on (re)connect.
            if appModel.state == .connected {
                await libraryModel.loadProjects()
            }
        }
        .onChange(of: appModel.state) { _, state in
            if state == .connected {
                Task { await libraryModel.loadProjects() }
            }
        }
        .onChange(of: libraryModel.selectedProjectID) { _, projectID in
            // FR-1: selecting a project re-queries the GRAPH (the timeline
            // refetch lives in LibraryModel.selectProject itself).
            Task { await graphModel.setProject(projectID) }
        }
        .onChange(of: libraryModel.exportPhase) { _, phase in
            guard case .succeeded = phase else { return }
            exportConfirmationEpoch += 1
            let epoch = exportConfirmationEpoch
            Task {
                try? await Task.sleep(for: .seconds(4))
                guard epoch == exportConfirmationEpoch else { return }
                libraryModel.dismissExportConfirmation()
            }
        }
    }

    private var splitView: some View {
        @Bindable var model = graphModel
        return NavigationSplitView {
            SidebarView(selection: $destination)
        } detail: {
            detail
                .background(
                    // M2.9 evidence: the detail region's frame — the narrowed
                    // area the toolbar items declared inside it lay out within.
                    // A real column insertion SHRINKS this rect by ~270; the
                    // convicted overlay build left it silent through toggles.
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { AglogTrace.frame("content.detail", geo.frame(in: .global)) }
                            .onChange(of: geo.frame(in: .global)) { _, rect in
                                AglogTrace.frame("content.detail", rect)
                            }
                    }
                )
        }
        // M2.9 (see the header): the inspector attaches at the ROOT of the
        // split view — WWDC23-10161's "entirely outside the navigation
        // structure" construction. Here it is a full-height trailing COLUMN:
        // the split view (sidebar + detail, including the detail's toolbar
        // sections) narrows around it instead of the panel sliding over an
        // unreflowed detail. The width is pinned to 270 — the exact width of
        // the convicted build — so the user's verification grep reads a
        // deterministic ~270 delta on the canvas/toolbar frames.
        .inspector(isPresented: $model.inspectorPresented) {
            InspectorView(model: inspectorModel, rootID: model.selection)
                .inspectorColumnWidth(270)
                // M2.8 evidence: the inspector panel's global frame (the
                // geometry the toolbar no-overlap gates and the trace
                // compare the toolbar items against), + the XCUI identifier
                // the UI tests query.
                .accessibilityIdentifier("inspector.panel")
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { AglogTrace.frame("inspector.panel", geo.frame(in: .global)) }
                            .onChange(of: geo.frame(in: .global)) { _, rect in
                                AglogTrace.frame("inspector.panel", rect)
                            }
                    }
                )
        }
        .task {
            // Tier 3 (M2.6): every surface (menu bar, context menu, popover)
            // escalates through `graphModel.showInspectorPanel()`, which
            // calls this closure — `.commands` cannot capture the
            // environment, so the wiring lives here, once.
            graphModel.openInspectorPanel = { openWindow(id: "inspector-panel") }
        }
        // M2.6 tier interplay: selection NO LONGER auto-presents the docked
        // inspector — a click is the Tier-1 quick-look (popover at the node);
        // presenting a study surface is the deliberate ESCALATE act
        // (`GraphModel.inspect`), which sets `inspectorPresented` itself.
        // A presented dock/panel follows the shared selection via its own
        // `.task(id:)`.
        // M2.8 evidence: the toggle moment, marked in the trace so the
        // surrounding `frame` lines (toolbar items + inspector panel) can be
        // read as the before/after of exactly this transition.
        .onChange(of: graphModel.inspectorPresented) { _, presented in
            AglogTrace.event("inspector_toggle", "presented=\(presented ? 1 : 0)")
        }
    }

    // MARK: - FR-10 export surface (app-level; see the VStack note in `body`)

    @ViewBuilder
    private var exportBanner: some View {
        switch libraryModel.exportPhase {
        case .idle, .fetching:
            EmptyView()
        case .succeeded(let url):
            StateBanner(
                icon: "checkmark.circle",
                text: "Exported workstream to \(url.lastPathComponent)",
                actionTitle: "Dismiss"
            ) {
                libraryModel.dismissExportConfirmation()
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.exportSuccess")
        case .failed(let message):
            StateBanner(
                icon: "exclamationmark.triangle",
                text: "Workstream export failed — \(message)",
                actionTitle: "Retry"
            ) {
                Task { await libraryModel.exportWorkstream() }
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.exportFailure")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch destination {
        case .graph:
            GraphView(model: graphModel)
        case .timeline:
            TimelineView()
        case .knowledge:
            KnowledgeView(
                onRevealInTimeline: { activityID in
                    // The discovered-in link: reveal the session in the
                    // timeline (the model's request drives the table
                    // selection), then switch the destination.
                    libraryModel.reveal(activityID: activityID)
                    destination = .timeline
                },
                onShowInGraph: { id in
                    // Chip escalation: select the node, present the study
                    // surface (the established inspect path), switch over.
                    graphModel.inspect(id)
                    destination = .graph
                }
            )
        case .review:
            // The plan's M3 note: Review stays a placeholder but renders the
            // honest "in development" state — never a blank canvas.
            ContentUnavailableView(
                "Review",
                systemImage: Destination.review.systemImage,
                description: Text("In development — the curation report (findings grouped by kind, suggested links, and the apply dialog) arrives in milestone M4. Run `aglog review` in your terminal for the report today.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("review.placeholder")
        case nil:
            Text("Select a destination in the sidebar")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#Preview {
    let service = PreviewFixtureService()
    let model = AppModel(config: AppConfig(), clientFactory: { _ in service })
    let library = LibraryModel(service: { model.service })
    return ContentView()
        .environment(model)
        .environment(GraphModel(service: { model.service }))
        .environment(library)
}

#Preview("Disconnected") {
    let model = AppModel(config: AppConfig(), clientFactory: { _ in UnreachablePreviewService() })
    let library = LibraryModel(service: { model.service })
    return ContentView()
        .environment(model)
        .environment(GraphModel(service: { model.service }))
        .environment(library)
}

/// Always-failing service for the disconnected-state preview.
private struct UnreachablePreviewService: AglogServicing {
    func meta() async throws -> Meta { throw URLError(.cannotConnectToHost) }
    func graph(days: Int?, project: String?) async throws -> GraphPayload { throw URLError(.cannotConnectToHost) }
    func document(id: String) async throws -> AglogDocument { throw URLError(.cannotConnectToHost) }
    func rawDocument(id: String) async throws -> Data { throw URLError(.cannotConnectToHost) }
    func projects() async throws -> [ProjectSummary] { throw URLError(.cannotConnectToHost) }
    func timeline(project: String, days: Int?) async throws -> Timeline { throw URLError(.cannotConnectToHost) }
    func workstream(project: String, days: Int?) async throws -> Data { throw URLError(.cannotConnectToHost) }
    func review(days: Int?) async throws -> ReviewReport { throw URLError(.cannotConnectToHost) }
    func cluster(k: Int?) async throws -> ClusterResponse { throw URLError(.cannotConnectToHost) }
    func link(_ request: LinkRequest) async throws -> LinkResponse { throw URLError(.cannotConnectToHost) }
}
