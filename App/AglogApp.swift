import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

#if os(macOS)
/// FR-18 application-lifecycle integration (Apple-documented): the launching
/// app must terminate its child before exit, and sudden termination must be
/// suppressed while the child lives so the OS cannot kill the app without
/// notice and orphan `aglog serve`. The launcher registers through this
/// helper in its initializer and brackets the child's lifetime.
@MainActor
enum AppProcessLifetime {
    /// Registers the app's will-terminate hook; the launcher terminates its
    /// child synchronously from `handler`.
    static func observeWillTerminate(
        notificationCenter: NotificationCenter = .default,
        _ handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        notificationCenter.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    /// Sudden-termination suppression bracket for the child's lifetime.
    static func disableSuddenTermination() {
        ProcessInfo.processInfo.disableSuddenTermination()
    }

    static func enableSuddenTermination() {
        ProcessInfo.processInfo.enableSuddenTermination()
    }
}
#endif

@main
struct AglogApp: App {
    @State private var appModel: AppModel
    /// The graph scene's model (M2.7 hoist): created here so `.commands` can
    /// drive the SAME model paths as the window toolbar and the on-canvas
    /// controls — one source of truth, no parallel state. M2.6 adds the
    /// semantic-k persistence wiring (AppConfig).
    @State private var graphModel: GraphModel
    /// The inspector model (M2.6 hoist): created HERE so the docked column
    /// and the Tier-3 pop-out panel — two windows, ONE selection, ONE
    /// drill-down stack — share the same instance.
    @State private var inspectorModel: InspectorModel
    /// The M3 library model (projects + timeline + knowledge + export): ONE
    /// instance shared by the sidebar, both Library views, the timeline
    /// toolbar, and the File-menu ⌘E command — every surface drives the
    /// same paths.
    @State private var libraryModel: LibraryModel
    /// M2.12 history (plan Step 2f): the revision list + pinned-mode state.
    /// ONE instance: the History popover, the pinned banner, the View
    /// menu's History items, and the revision-pin wiring below all drive
    /// the same `pinnedRef`/`popoverPresented` paths.
    @State private var historyModel: HistoryModel
    /// FR-18: the private `aglog serve` child launcher. Created after the
    /// models (it needs AppConfig) and injected into the WindowGroup and
    /// Settings scenes.
    @State private var launcher: ServerLauncher

    init() {
        let config = AppConfig()
        let model = AppModel(config: config)
        _appModel = State(initialValue: model)
        // M2.12: created BEFORE the fetch models — its `pinnedRef` is the
        // revision pin every document-backed read carries (each fetch
        // model consults it at fetch time, so pin/unpin/re-pin re-reads
        // everywhere with zero per-call-site discipline), and AppModel's
        // revision comparison pauses while it reports pinned.
        let history = HistoryModel(service: { model.service })
        _historyModel = State(initialValue: history)
        model.isRevisionComparisonPaused = { history.isPinned }
        let graph = GraphModel(
            service: { model.service },
            semanticK: config.semanticK,
            persistSemanticK: { config.semanticK = $0 },
            distributionMethod: config.distributionMethod,
            persistDistributionMethod: { config.distributionMethod = $0 },
            layoutEngineID: config.layoutEngine,
            persistLayoutEngine: { config.layoutEngine = $0 },
            revisionRef: { history.pinnedRef }
        )
        _graphModel = State(initialValue: graph)
        // WIREFIX 2026-12-04 (the tcpdump of the failing VM suite): the
        // token save in Settings rebuilt the client but NOTHING refetched —
        // zero /graph requests followed the save, and the graph stayed on
        // its launch-401 full-screen error state until the user clicked
        // Retry. The scene wires AppModel's credential hook to the graph's
        // ONE refetch path (load() — the same generation-guarded fetch()
        // every Retry drives, so the newest fetch wins and the viewport is
        // never auto-fitted). 2026-12-07 semantics (the user's report:
        // per-keystroke refetch during password entry is "excessive and
        // visually jarring"): keystroke saves only persist + rebuild the
        // client; this hook now fires ONLY from AppModel.connect() — the
        // discrete Connect action (the settings.connect button or Return
        // in the token field) — never per keystroke. An EMPTY-token Connect
        // resets the connection surface instead (no fetch).
        model.refetchGraph = { Task { await graph.load() } }
        model.resyncGraphSurface = { [weak graph] in
            await graph?.refreshInPlace(source: "endpoint-change")
        }
        _inspectorModel = State(initialValue: InspectorModel(
            service: { model.service },
            revisionRef: { history.pinnedRef }
        ))
        let library = LibraryModel(
            service: { model.service },
            defaultDays: config.defaultDays,
            revisionRef: { history.pinnedRef }
        )
        #if canImport(AppKit)
        // FR-10: the production save panel (spec §6.2 MarkdownExport).
        library.savePanelPresenter = WorkstreamSavePanel.present
        #endif
        _libraryModel = State(initialValue: library)
        model.resyncLibrarySurfaces = { [weak library] in
            guard let library else { return }
            await library.loadProjects()
            if library.hasSelectedProject {
                await library.loadTimeline(preservingPhase: true)
            }
            if library.knowledgeScope == .allProjects {
                await library.loadAllKnowledge(preservingPhase: true)
            }
        }
        // FR-18: the launcher needs the SAME AppConfig as the models. It
        // writes `runtimeEndpoint` on readiness; the explicit endpoint-change
        // resync below re-probes and heals every surface even when the state
        // never leaves `.connected` (reachable -> reachable shadowing).
        // Token-at-launch is captured by the launcher — changing the token
        // while the private server runs requires Stop/Start (v1 limitation).
        let serverLauncher = ServerLauncher(config: config)
        serverLauncher.onReady = { [weak model] in
            await model?.resyncAfterEndpointChange()
        }
        serverLauncher.onStopped = { [weak model] in
            await model?.resyncAfterEndpointChange()
        }
        _launcher = State(initialValue: serverLauncher)
        // M2.8 evidence pass: the FIRST line of every log session identifies
        // the binary that produced it — no stale-bundle ambiguity ever again.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        AglogTrace.event("launch", "version=\(version)", "pass=M2.12-revision-history")
    }

    var body: some Scene {
        WindowGroup("Aglog") {
            ContentView()
                .environment(appModel)
                .environment(graphModel)
                .environment(inspectorModel)
                .environment(libraryModel)
                .environment(historyModel)
                .environment(launcher)
        }
        // M2.10 (user-directed 2026-12-02): the window's MINIMUM WIDTH is
        // enforced by the documented pair — the content root's
        // `.frame(minWidth:)` (ContentView) + `.contentMinSize`
        // (WindowResizability: "a minimum size that matches the minimum
        // size of the window's content"). The number itself is DERIVED from
        // the toolbar's intrinsic content (`GraphToolbarMetrics`, tested).
        // The default size comfortably fits the full toolbar with the
        // inspector presented — first launch shows the complete layout.
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1280, height: 800)
        .commands {
            AglogCommands(model: graphModel, library: libraryModel, history: historyModel, config: appModel.config)
        }
        // M2.6 Tier 3 — the pop-out inspector panel (plan Task 21 Step 2c):
        // a UTILITY PANEL studying the SAME selection as the docked column
        // (openWindow(id:) focuses an existing panel instead of stacking
        // duplicates). The content is the SAME reusable `InspectorView`
        // component over the SAME shared `InspectorModel` — two
        // presentations of one truth. Opening the panel hides the docked
        // column (HIG panel: "typically appears only when people need it" —
        // keeping both would duplicate the same study surface); closing the
        // panel does not auto re-dock — Toggle Inspector (⌘I) is the
        // one-action way back.
        //
        // A PROPER PANEL, NOT A DOCUMENT WINDOW (USER-DIRECTED 2026-12-03:
        // "ensure that the inspector is either a proper `Panel` or `HUD
        // Panel`. It currently appears to be a regular window with all 3
        // stoplight controls."): the scene is SwiftUI's native
        // `UtilityWindow` (macOS 15+, WWDC24 "Tailor macOS windows with
        // SwiftUI") — Apple's scene type for exactly this surface
        // ("tool palettes or inspector windows"). Its documented defaults
        // ARE the HIG Panels contract, zero AppKit restyling needed:
        //   • NOT MINIMIZABLE (the HIG: "avoid making a panel's minimize
        //     button available") — RETEST FINDING 2026-12-03: the scene's
        //     "not minimizable by default" means the minimize button is
        //     PRESENT BUT DISABLED (greyed), not absent, and the zoom
        //     button is fully enabled (the panel is resizable). The
        //     panel is CLOSE-ONLY, USER-DIRECTED ("It should not have
        //     the maximize or minimize buttons AT ALL"):
        //     `InspectorPanelStoplights` hides BOTH via the documented
        //     NSWindow.standardWindowButton(_:)-returns-the-button-view
        //     mechanism (style-mask bits do not remove already-
        //     materialized buttons); the state is traced in
        //     `panel_config` (buttons=close-only).
        //   • NONACTIVATING ("They only become focused when explicitly
        //     needed" — NSPanel becomesKeyOnlyIfNeeded semantics: clicking
        //     the panel's content does not steal key focus from the main
        //     window; typing continues to go where it was going).
        //   • FLOATS ABOVE THE DOCUMENT (default window level `.floating`).
        //   • NOT A HUD — the HIG reserves HUD panels for media/immersive
        //     apps ("use a HUD only in a media-oriented app that presents
        //     movies, photos, or slides..."); the inspector is a standard
        //     utility surface with controls, so a STANDARD panel it is.
        //   • HIDES WHEN THE APP IS INACTIVE — the scene's documented
        //     default ("They hide when the window is no longer active",
        //     matching the HIG: "When your app is inactive, hide all of
        //     its panels") — OVERRIDDEN, USER-DIRECTED (2026-12-03 API
        //     lead: the user studies the inspector while switching apps):
        //     the panel must stay on screen while other apps are
        //     frontmost. This is the ONE behavior not covered by the
        //     scene's native semantics — applied surgically by
        //     `InspectorPanelWindowConfigurator` (flips the backing
        //     NSPanel's hidesOnDeactivate once per window open, with a
        //     `panel_config` evidence trace line).
        //   • NOT IN THE WINDOW MENU'S DOCUMENT LIST (panels "aren't
        //     documents or standard app windows, and they don't belong in
        //     the Window menu's list" — the HIG); instead the scene auto-
        //     adds a View-menu toggle, which commandsRemoved() removes so
        //     the app's own "Show Inspector as Panel" entry point (View
        //     menu + context menu + quick-look escalation, unchanged)
        //     stays the ONE path.
        UtilityWindow(InspectorPanel.title, id: InspectorPanel.sceneID) {
            InspectorPanelView()
                .environment(appModel)
                .environment(graphModel)
                .environment(inspectorModel)
        }
        .commandsRemoved()
        // TIER-3 CONTENT-DRIVEN INITIAL HEIGHT (user report 2026-12-03: the
        // old fixed default truncated longer documents — "forces scrolling
        // on first open"; the panel should open tall enough to show ALL
        // the inspector's contents). The idiomatic macOS 15+ mechanism is
        // `defaultWindowPlacement`, Apple's documented pairing of
        // `WindowLayoutRoot.sizeThatFits(_:)` with
        // `WindowPlacement`: the closure measures the window's OWN content
        // (the shared `InspectorModel` is already populated at escalation
        // time — the panel opens over the same document the dock showed)
        // and returns the initial geometry; "the placement that your
        // function returns acts as a default for when the window first
        // appears. People can later resize and move the window," and state
        // restoration still restores the user's last size — the
        // "still user-resizable after" requirement is native behavior.
        //
        // RETEST FINDING 2026-12-03 ("still opens too short"): this
        // measurement is FIRST-LINE ONLY — it can measure a TRANSIENT
        // state. On a fresh panel open (no prior docked inspection) the
        // panel's own `.task` fetch is still in flight when the placement
        // evaluates, so it measures the `ContentUnavailableView`/
        // `ProgressView`, not the populated Form (probe-verified:
        // populated, the same `sizeThatFits(width: 340, height: nil)`
        // call measures the FULL ~1035pt form; transient, it measures
        // ~100pt → the floor). `InspectorPanelWindowConfigurator`
        // corrects from REAL LAYOUT — once the populated Form has laid
        // out it grows the window to the form's true document height
        // through the same clamp below (GROW-ONLY; the `panel_fit`
        // trace line) — so the default opening height fits ALL
        // sections on every open path, whatever the placement measured
        // or restored.
        //
        // The measure: `sizeThatFits(ProposedViewSize(width: 340,
        // height: nil))` — the content wraps at the panel's designed width
        // and reports its NATURAL height (the grouped Form's full content:
        // identity + breadcrumb + fields + references + FR-21 telemetry +
        // raw-JSON export sections — every height-driving path is inside
        // that one Form, so one measurement covers them all). The clamps:
        //   • CAP at `context.defaultDisplay.visibleRect.height` — the
        //     screen's visible-frame height, so a pathological document
        //     can't oversize the window; beyond the cap the Form scrolls
        //     internally (its own scroll container).
        //   • FLOOR at 320 (`InspectorPanelView`'s own minHeight) and a
        //     520 fallback (the previous fixed default) for a degenerate
        //     zero measurement (e.g. the nothing-selected empty state
        //     before the first layout).
        // WIDTH stays 340 by design: the inspector is a narrow-column
        // surface (the docked column is 270 wide); its rows
        // (LabeledContent, monospaced IDs with lineLimit) wrap and
        // truncate at the column width — no content demands a wider
        // default, so the designed width keeps (user directive: keep
        // width unless the content demands otherwise — it does not).
        .defaultWindowPlacement { content, context in
            let visible = context.defaultDisplay.visibleRect
            let natural = content.sizeThatFits(ProposedViewSize(width: InspectorPanel.width, height: nil)).height
            // The clamp (InspectorPanel.appliedHeight — the extracted,
            // unit-tested math): floor at the content's minHeight, cap at
            // the screen's visible-frame height, zero measurement falls
            // back to the previous fixed default.
            let height = InspectorPanel.appliedHeight(natural: natural, visibleHeight: visible.height)
            // Evidence (the always-on trace): the measurement + clamps +
            // applied height, one line per new panel window — the XCUI
            // content-fit gate reads this line and asserts the math, the
            // user's grep reads it when eyeballing the panel's first open.
            AglogTrace.event(
                "panel_placement",
                "natural=\(AglogTrace.num(natural))",
                "cap=\(AglogTrace.num(visible.height))",
                "applied=\(AglogTrace.num(height))",
                "w=\(AglogTrace.num(InspectorPanel.width))"
            )
            // Position stays nil (both axes) — the system's default
            // cascade placement; only the SIZE is content-driven.
            return WindowPlacement(x: nil, y: nil, width: InspectorPanel.width, height: height)
        }
        Settings {
            SettingsView()
                .environment(appModel)
                .environment(launcher)
        }
    }
}

/// The Tier-3 panel's root: the shared inspector component, marking its
/// window's presence on the graph model so escalations route correctly
/// (dock vs panel) and the "Show Inspector as Panel" state stays honest.
private struct InspectorPanelView: View {
    @Environment(GraphModel.self) private var graphModel
    @Environment(InspectorModel.self) private var inspectorModel

    var body: some View {
        @Bindable var model = graphModel
        InspectorView(model: inspectorModel, rootID: model.selection, graph: graphModel.payload)
            .frame(minWidth: 280, idealWidth: 340, minHeight: 320)
            .accessibilityIdentifier("inspector.popout")
            .background(InspectorPanelWindowConfigurator())
            .onAppear { graphModel.setInspectorPanelVisible(true) }
            .onDisappear { graphModel.setInspectorPanelVisible(false) }
    }
}

/// M2.7 menu-bar integration (USER-DIRECTED 2026-12-02: "controls in the
/// standard macOS menu bar, including indications of their keyboard shortcuts
/// when appropriate"): the View menu owns the graph keyboard shortcuts
/// (⌘+/⌘−/⌘0/⇧⌘R moved here from the canvas buttons) and every item drives
/// the same model function as its on-canvas control. Shortcut glyphs render
/// natively via `.keyboardShortcut`. Items DISABLE honestly when there is no
/// payload (visible-but-disabled, never vanishing); Refresh Graph and Toggle
/// Inspector are always available. The App menu keeps the standard items —
/// SwiftUI provides Settings ⌘, (the Settings scene) and Quit ⌘Q; About
/// presents the standard panel.
///
/// M2.6 additions: "Show Inspector as Panel" (Tier 3) and the Semantic
/// slot + k control in the Group By submenu — the same paths the toolbar
/// and context menus drive.
private struct AglogCommands: Commands {
    let model: GraphModel
    /// M3: the library model — the File menu's ⌘E export drives the SAME
    /// path as the timeline toolbar button (one source of truth).
    let library: LibraryModel
    /// M2.12: the History model — the View menu's History… opens the SAME
    /// popover as the toolbar button, and Return to Latest drives the SAME
    /// unpin path as the pinned banner (one source of truth).
    let history: HistoryModel
    /// M2.12: the persisted live-update interval — the View menu's
    /// Live Updates picker drives the SAME `AppConfig.updateInterval`
    /// stored property as the Settings picker (ONE model path).
    let config: AppConfig

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Aglog") {
                #if canImport(AppKit)
                NSApp.orderFrontStandardAboutPanel(nil)
                #endif
            }
        }
        // FR-10 (M3): the workstream export lives in the FILE menu per macOS
        // convention; the menu OWNS the ⌘E shortcut (the toolbar button keeps
        // its visible label/help only — never register a shortcut twice,
        // spec §6.2). It disables honestly with no project selected (the
        // export covers one project; All Projects has no single workstream).
        CommandGroup(after: .saveItem) {
            // M2.11 sidebar IA: the menu-bar twin of the toolbar Dataset
            // dropdown — ONE source of truth (LibraryModel.selectProject);
            // checkmark state via the inline Picker. Disabled honestly
            // with no projects.
            Menu("Dataset") {
                Picker("Dataset", selection: datasetBinding) {
                    Text("All Projects").tag(String?.none)
                    ForEach(library.projects, id: \.id) { project in
                        Text(project.name).tag(String?.some(project.id))
                    }
                }
                .pickerStyle(.inline)
            }
            .disabled(library.projects.isEmpty)
            Button("Export Workstream…") {
                Task { await library.exportWorkstream() }
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!library.hasSelectedProject)
            .accessibilityIdentifier("menu.exportWorkstream")
        }
        // The View menu's graph section, after the standard toolbar items.
        CommandGroup(after: .toolbar) {
            let hasPayload = model.hasPayload

            Button("Zoom In") { model.zoomIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!hasPayload)
            Button("Zoom Out") { model.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!hasPayload)
            Button("Fit to View") { model.fitToView() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!hasPayload)
            Button("Recenter") { model.recenter() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!hasPayload)

            Divider()

            // Always available: refetching and window chrome are meaningful
            // even without a payload (the disconnected surface has its own
            // actions; these are the menu-bar parallels of the same paths).
            Button("Refresh Graph") {
                Task { await model.refresh() }
            }
            .keyboardShortcut("r", modifiers: .command)
            Button("Toggle Inspector") {
                model.inspectorPresented.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command])
            // Tier 3 (M2.6): the pop-out panel — the View-menu path the
            // node context menu's "Inspect in Panel" shares.
            Button("Show Inspector as Panel") {
                model.showInspectorPanel()
            }
            .disabled(!hasPayload)

            Divider()

            Menu("Filter") {
                Button("Select All Types") {
                    Task { await model.setAllTypesVisible(true) }
                }
                .disabled(!hasPayload)
                Button("Deselect All Types") {
                    Task { await model.setAllTypesVisible(false) }
                }
                .disabled(!hasPayload)
            }
            .disabled(!hasPayload)

            // Checkmark state mirrors the current mode via the Picker; M2.6
            // enables the server-backed Semantic slot + the k control (the
            // same submenu the toolbar's Group-by menu shows). M2.11 adds
            // the Distribution picker (the same three affordances — View
            // menu, toolbar, context menu — drive the same model path).
            Menu("Group By") {
                Picker("Group By", selection: groupingBinding) {
                    Text("None").tag(GroupByMode.none)
                    Text("Project").tag(GroupByMode.project)
                    Text("Session").tag(GroupByMode.session)
                    Text("Kind").tag(GroupByMode.kind)
                    Text("Semantic").tag(GroupByMode.semantic)
                }
                Divider()
                Picker("Semantic k", selection: semanticKBinding) {
                    Text("Default").tag(0)
                    Text("2").tag(2)
                    Text("3").tag(3)
                    Text("5").tag(5)
                    Text("8").tag(8)
                }
                Divider()
                Picker("Distribution", selection: distributionBinding) {
                    ForEach(DistributionMethod.allCases, id: \.self) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
            }
            .disabled(!hasPayload)

            // Refit Distribution (⇧⌘F, M2.11): re-apply the fill transform at
            // the CURRENT zoom and pan — the fill-view rule as an explicit
            // user action. ⌘0 Fit stays the scale-reset; the shortcut was
            // chosen per macOS convention against the registered set
            // (⌘±/⌘0/⇧⌘R/⌘R/⌘I/⌘E — never duplicated, spec §6.2).
            Button("Refit Distribution") {
                model.refitDistribution()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!hasPayload)

            Divider()

            // M2.12 (plan Step 2f — USER-DIRECTED: "Control of the update
            // interval may also be useful"): the Live Updates cadence —
            // checkmark state via the inline Picker; the SAME
            // `AppConfig.updateInterval` stored property the Settings
            // picker drives (ONE model path). Auto = the existing
            // healthy-cadence poll; Off pauses revision comparison only
            // (connection health polling continues).
            Menu("Live Updates") {
                Picker("Live Updates", selection: liveUpdatesBinding) {
                    ForEach(UpdateInterval.allCases, id: \.self) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
            }
            // M2.12 (plan Step 2f — USER-DIRECTED: "a mechanism where I can
            // choose a specific revision to look at"): History… opens the
            // revision-list popover (the SAME `popoverPresented` state the
            // toolbar's History button drives — the menu can only flip the
            // state; the popover anchors at the toolbar button), and
            // Return to Latest is the pinned mode's one-action exit —
            // the SAME unpin path as the banner's button. Disabled
            // honestly when not pinned (visible-but-greyed, never
            // vanishing).
            Button("History…") {
                history.popoverPresented = true
            }
            .accessibilityIdentifier("menu.history")
            Button("Return to Latest") {
                history.returnToLatest()
            }
            .disabled(!history.isPinned)
            .accessibilityIdentifier("menu.returnToLatest")
        }
    }

    /// The SAME live-update cadence path the Settings picker drives
    /// (M2.12 — ONE model path: `AppConfig.updateInterval`).
    private var liveUpdatesBinding: Binding<UpdateInterval> {
        Binding(
            get: { config.updateInterval },
            set: { interval in config.updateInterval = interval }
        )
    }

    /// The SAME grouping path the toolbar's Group-by menu drives.
    private var groupingBinding: Binding<GroupByMode> {
        Binding(
            get: { model.aggregation.mode },
            set: { mode in Task { await model.setGrouping(mode) } }
        )
    }

    /// The SAME k path the toolbar's Group-by menu drives.
    private var semanticKBinding: Binding<Int> {
        Binding(
            get: { model.semanticK },
            set: { k in Task { await model.setSemanticK(k) } }
        )
    }

    /// The SAME dataset path the toolbar dropdown and inline pickers drive
    /// (M2.11 — one source of truth).
    private var datasetBinding: Binding<String?> {
        Binding(
            get: { library.selectedProjectID },
            set: { id in Task { await library.selectProject(id) } }
        )
    }

    /// The SAME distribution path the toolbar's and context menu's Group-by
    /// menus drive (M2.11 — one source of truth).
    private var distributionBinding: Binding<DistributionMethod> {
        Binding(
            get: { model.distributionMethod },
            set: { method in Task { await model.setDistributionMethod(method) } }
        )
    }
}
