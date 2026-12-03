import SwiftUI

/// Sidebar destinations (FR-1), M2.11 IA: the sidebar is PURE VIEW
/// NAVIGATION — Library (Graph, Timeline, Knowledge) / Curation (Review).
/// Dataset (project) selection is the toolbar's leading Dataset dropdown +
/// the File-menu Dataset submenu, NOT a sidebar section. Graph, Timeline,
/// and Knowledge are live; Review renders its honest "in development"
/// state until M4 (spec §6.3).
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
/// M2.9→M2.10 INSPECTOR ATTACHMENT + THE TOOLBAR SECTION RULE: the M2.8
/// build attached `.inspector` inside the split view's DETAIL builder and
/// the live trace proved that on this macOS it presents as an OVERLAY (the
/// panel slides at constant width, zero content reflow). M2.9 moved to the
/// OTHER WWDC23-10161 sanctioned construction — the inspector "entirely
/// outside the navigation structure", attached at the split view's ROOT —
/// and the user's trace verified the CONTENT narrows around the column…
/// but the WINDOW TOOLBAR BAND did not: with no toolbar content declared
/// inside the inspector's builder, the inspector claims no toolbar
/// SECTION, so the split view's toolbar spans to the window edge and the
/// full-height panel covers the trailing items (the 5th report).
/// M2.10 completes the construction the way WWDC23-10161 documents:
/// toolbar content declared WITHIN the inspector's view builder is placed
/// "in the section of the toolbar above the inspector" — one real item
/// (the Tier-3 pop-out escalation, declared WHILE PRESENTED — see the
/// user-catch note at the `.toolbar` below) claims that section, the main
/// content's toolbar now ends at the panel's leading edge, and the detail's
/// items slide left by the panel width on toggle. The column width stays pinned
/// to 270 so the acceptance grep reads a deterministic ~270 delta.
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
        //
        // M2.10 WINDOW MINIMUM WIDTH (user-directed 2026-12-02): the root's
        // min frame + `.windowResizability(.contentMinSize)` (AglogApp) is
        // the documented pair that makes the window's minimum size match
        // the content's minimum — `GraphToolbarMetrics.minimumWindowWidth`
        // is DERIVED (sidebar budget + the toolbar's intrinsic content at
        // the smallest useful layout + margin; unit-tested), never a magic
        // number. Below what this window can offer, the search field
        // degrades to a button instead of being dropped (GraphView).
        VStack(spacing: 0) {
            exportBanner
            splitView
        }
        .frame(minWidth: GraphToolbarMetrics.minimumWindowWidth)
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
        .onChange(of: destination) { old, new in
            // M3.1 LOCALIZATION INSTRUMENT (the dead-sidebar-rows report):
            // one line per ACTUAL binding change, naming the source the
            // mutation came through implicitly (sidebar row buttons and the
            // Knowledge view's cross-links both land here — the trace's
            // sibling-path role). A row click that produces NO line means
            // the click never reached the binding; a line with no content
            // switch would mean the detail `switch` failed to render.
            AglogTrace.event(
                "destination_change",
                "old=\(old?.rawValue ?? "nil")",
                "new=\(new?.rawValue ?? "nil")"
            )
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
                // M2.11 SIDEBAR IA RESTRUCTURE (user-directed 2026-12-03:
                // "we are currently conflating dataset with views of the
                // dataset, which is confusing" — user chose the
                // toolbar-dropdown shape): the DATASET selector is a leading
                // toolbar dropdown, declared HERE on the detail content (the
                // standing toolbar discipline — items live inside the region
                // that narrows with the inspector) so it renders on EVERY
                // destination: the timeline and knowledge views NEED a
                // project (their FR-20 needs-project states point at it), so
                // the affordance cannot be graph-scoped. One source of
                // truth: LibraryModel.selectedProjectID (selectProject
                // re-queries graph + timeline); "All Projects" is the reset
                // (one-action-way-back rule). The menu-bar twin
                // (File ▸ Dataset) lives in AglogApp's `.commands` — the
                // snippet is parent-sequenced (that file is concurrently
                // owned).
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        DatasetMenu()
                    }
                }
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
        // M2.9→M2.10 (see the header): the inspector attaches at the ROOT of
        // the split view — WWDC23-10161's "entirely outside the navigation
        // structure" construction (Apple's own Landmarks macOS sample,
        // WWDC25-323, attaches it here too): a full-height trailing COLUMN
        // the split view lays out around — the user's trace already proved
        // the CONTENT narrows by it (canvas frames track the panel).
        //
        // M2.10 — THE TOOLBAR SECTION RULE, the piece the M2.9 build was
        // missing (the 5th-report conviction: "The inspector is on top of
        // the toolbar container instead of compressing the width of the
        // toolbar container"). WWDC23-10161, verbatim mechanics: "The
        // toolbar item will appear in the section of the toolbar above the
        // inspector because it's declared within the inspector's view
        // builder"; "If the inspector has toolbar content, that content
        // will be placed in a toolbar section specifically for the
        // inspector." An inspector that declares NO toolbar content claims
        // NO section — so the split view's toolbar spans to the window's
        // trailing edge and the full-height panel covers its trailing
        // items (the exact conviction; the same rule holds for split-view
        // columns, where a column without toolbar content gets no section
        // of its own). Declaring one real item BELOW claims the section:
        // the main content's toolbar now ENDS at the panel's leading edge,
        // so presenting the inspector narrows the toolbar band by the
        // panel width and the items declared inside the detail (search,
        // recenter, toggle-inspector) slide left by ~270 — the user's
        // binding spec, natively ("the toolbar's width should reduce by
        // the same amount as the panel slides in").
        .inspector(isPresented: $model.inspectorPresented) {
            InspectorView(model: inspectorModel, rootID: model.selection)
                .inspectorColumnWidth(270)
                // The section claim (see above): one real ToolbarItem —
                // the Tier-3 escalation, which the mouse-first rule wants
                // visible while the study surface is on screen ("if it
                // isn't obvious, it isn't there").
                //
                // FALSIFICATION EXPERIMENT (2026-12-02, post-d91cd95):
                // the item is declared UNCONDITIONALLY — reverting the
                // d91cd95 conditional (`if inspectorPresented`), which
                // made the item STRUCTURAL in the toggle: structural
                // insertion/removal is un-animated, and the user's ms
                // trace (taken on the conditional construction) shows
                // the close direction snapping the ENTIRE toolbar to
                // final positions in 4-6ms while the panel animates
                // ~220ms separately — while the open direction, which
                // animates the toolbar, differs only in what structurally
                // materializes vs dematerializes. ONE variable under
                // test: with the item permanently declared, the section
                // is permanently claimed and NOTHING structurally flips
                // on toggle. If both directions then animate, the
                // conditional's structural dematerialization caused the
                // snap (hypothesis holds; the follow-up pass then solves
                // the closed-state visibility WITHOUT structural flips —
                // e.g. a content-swapped affordance or opacity treatment
                // that keeps the section claimed). If the close-direction
                // snap persists, the `.inspector` machinery itself is
                // convicted and Construction B (NSSplitViewController)
                // proceeds.
                //
                // KNOWN, ACCEPTED cosmetic consequence (the d91cd95
                // catch, re-disclosed): macOS 26 keeps dismissed
                // inspector-builder toolbar content mounted in the main
                // toolbar, so the pop-out button again renders in the
                // CLOSED state's toolbar — this experiment intentionally
                // accepts that; one variable at a time. The frame probe
                // below now emits in BOTH states, so
                // `inspector.toolbar.popout` trace events exist closed
                // too; the user's toggle grep reads them either way.
                .toolbar {
                    ToolbarItem {
                        inspectorPopoutButton
                    }
                }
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
        // ONE ANIMATED TRANSACTION FOR THE WHOLE TOGGLE (2026-12-02 user
        // report: "the inspector slide in/out animation is not smooth
        // anymore… the pop out button appears first… then the inspector
        // slides out, pushing the main toolbar left… on hide the button
        // disappears immediately and the toolbar expands to fill before
        // the panel finishes sliding closed").
        //
        // CONSTRUCTION VERIFIED FIRST (the deepened user critique: "not
        // just transactions, but native layout mechanics… the split view's
        // layout engine derives the section, the geometry, the reflow, and
        // the ANIMATION from that relationship"). The shape IS the
        // platform's intended one: the inspector sits at the split view's
        // ROOT (WWDC23-10161's outside-navigation construction; current
        // 2026 guidance: "apply the modifier to the root of the split
        // view"), and the pop-out action — REAL content of the inspector
        // surface — is declared in the inspector's own builder, which is
        // what materializes the inspector's toolbar SECTION. The one
        // developer seam — the CONDITIONAL d91cd95 added to the item —
        // stands convicted by the ANIMATION evidence, not by the
        // visibility catch it fixed: the user's ms trace (taken on the
        // conditional construction) shows the close direction snapping
        // the toolbar in 4-6ms while the panel animates ~220ms
        // separately, while the open direction — which structurally
        // MATERIALIZES the item — animates the toolbar reflow
        // (interleaved frames). Structural insertion/removal is
        // un-animated; dematerializing the item on close is the one
        // asymmetry between the directions. The FALSIFICATION
        // EXPERIMENT (this change) removes it: the item is unconditional
        // again, the section permanently claimed, nothing structurally
        // flips on toggle. The d91cd95 visibility conviction still stands
        // as a fact (macOS 26 keeps dismissed builder content mounted in
        // the main toolbar; no `.inspector` ToolbarPlacement case;
        // toolbarVisibility(_:for:) has no inspector section placement)
        // — the pop-out item WILL render in the closed-state toolbar
        // again, accepted for this pass; if the hypothesis holds, the
        // follow-up hides that affordance WITHOUT structural flips, and
        // if the snap persists instead, the machinery is convicted and
        // Construction B (NSSplitViewController) proceeds.
        //
        // Docs findings (the native transaction model): the inspector is
        // a structural presentation whose slide, the toolbar SECTION the
        // builder content materializes (WWDC23-10161), and the main items'
        // reflow are all downstream of ONE state value —
        // `inspectorPresented` — but the platform does NOT animate the
        // dependent toolbar changes on its own: measured by the user's
        // own report on the pre-fix build (button pops first, toolbar
        // expands before the panel finishes closing), the conditional
        // structural flip lands with no transaction while the panel slides
        // internally — the staged jank. The native coordination mechanism
        // IS the transaction (WWDC23-10156 "Explore SwiftUI animation":
        // wrap the state change and every visually-changing branch rides
        // the same animation; WWDC25-256: macOS 26 toolbar items morph
        // within transitions and SwiftUI synchronizes content-window
        // animations). So ONE value-scoped implicit animation at the
        // presentation host: `.animation(_:value:)` creates the same
        // transaction for EVERY mutation path — toolbar button, ⌘I menu
        // command, escalation, panel handoff, and the binding's own set
        // (divider collapse / state restoration), which withAnimation at
        // call sites would miss. `.smooth` is the documented system spring
        // preset. No manual animation code, no custom transitions, no
        // split fades that remove structure early: the native toolbar
        // owns the item's insertion/removal transition within the
        // transaction, the panel owns its slide, and the reflow tracks
        // both because they interpolate the same transaction. The END
        // states are what the XCUI gates assert; this only changes how
        // the system gets there.
        .animation(.smooth, value: graphModel.inspectorPresented)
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

    // MARK: - M2.10 the inspector's own toolbar section

    /// The item that CLAIMS the inspector's toolbar section (WWDC23-10161:
    /// content declared in the inspector's view builder lands in "the
    /// section of the toolbar above the inspector" — without it the split
    /// view's toolbar spans the window and the panel covers its trailing
    /// items, the 5th-report conviction). Declared UNCONDITIONALLY for
    /// the 2026-12-02 falsification experiment (the d91cd95 conditional
    /// made the item structural in the toggle; permanently declared, the
    /// section stays claimed and nothing structurally flips on toggle —
    /// accepted cost: the pop-out renders in the closed-state main
    /// toolbar until the follow-up pass). The payload is the Tier-3
    /// escalation, surfacing the pop-out panel with a visible control for
    /// the first time (previously View-menu/context-menu only — the
    /// mouse-first rule: "if it isn't obvious, it isn't there"), driving
    /// the SAME model path as the menu and context items.
    private var inspectorPopoutButton: some View {
        Button {
            graphModel.showInspectorPanel()
        } label: {
            Label("Show Inspector as Panel", systemImage: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Show inspector as panel")
        .help("Open the inspector in a new window")
        .disabled(!graphModel.hasPayload)
        .accessibilityIdentifier("inspector.toolbar.popout")
        .background(
            // Same evidence loop as the GraphView toolbar tags: the section
            // item's frame is the before/after the inspector-toggle grep
            // reads for the inspector's own band.
            GeometryReader { geo in
                Color.clear
                    .onAppear { AglogTrace.frame("inspector.toolbar.popout", geo.frame(in: .global)) }
                    .onChange(of: geo.frame(in: .global)) { _, rect in
                        AglogTrace.frame("inspector.toolbar.popout", rect)
                    }
            }
        )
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
