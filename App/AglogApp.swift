import SwiftUI
#if canImport(AppKit)
import AppKit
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

    init() {
        let config = AppConfig()
        let model = AppModel(config: config)
        _appModel = State(initialValue: model)
        _graphModel = State(initialValue: GraphModel(
            service: { model.service },
            semanticK: config.semanticK,
            persistSemanticK: { config.semanticK = $0 },
            distributionMethod: config.distributionMethod,
            persistDistributionMethod: { config.distributionMethod = $0 }
        ))
        _inspectorModel = State(initialValue: InspectorModel(service: { model.service }))
        let library = LibraryModel(service: { model.service }, defaultDays: config.defaultDays)
        #if canImport(AppKit)
        // FR-10: the production save panel (spec §6.2 MarkdownExport).
        library.savePanelPresenter = WorkstreamSavePanel.present
        #endif
        _libraryModel = State(initialValue: library)
        // M2.8 evidence pass: the FIRST line of every log session identifies
        // the binary that produced it — no stale-bundle ambiguity ever again.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        AglogTrace.event("launch", "version=\(version)", "pass=M2.11-distribution-refit")
    }

    var body: some Scene {
        WindowGroup("Aglog") {
            ContentView()
                .environment(appModel)
                .environment(graphModel)
                .environment(inspectorModel)
                .environment(libraryModel)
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
            AglogCommands(model: graphModel, library: libraryModel)
        }
        // M2.6 Tier 3 — the pop-out inspector panel (plan Task 21 Step 2c):
        // a utility-style window studying the SAME selection as the docked
        // column (`openWindow(id:)` focuses an existing panel instead of
        // stacking duplicates). The content is the SAME reusable
        // `InspectorView` component over the SAME shared `InspectorModel` —
        // two presentations of one truth. Opening the panel hides the docked
        // column (HIG panel: "typically appears only when people need it" —
        // keeping both would duplicate the same study surface); closing the
        // panel does not auto re-dock — Toggle Inspector (⌘I) is the
        // one-action way back.
        WindowGroup("Inspector", id: "inspector-panel") {
            InspectorPanelView()
                .environment(appModel)
                .environment(graphModel)
                .environment(inspectorModel)
        }
        .defaultSize(width: 340, height: 520)
        Settings {
            SettingsView()
                .environment(appModel)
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
        InspectorView(model: inspectorModel, rootID: model.selection)
            .frame(minWidth: 280, idealWidth: 340, minHeight: 320)
            .accessibilityIdentifier("inspector.popout")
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
        }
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
