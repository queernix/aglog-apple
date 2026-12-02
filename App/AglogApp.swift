import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

@main
struct AglogApp: App {
    @State private var appModel: AppModel
    /// The graph scene's model (M2.7 hoist): created here so `.commands` can
    /// drive the SAME model paths as the window toolbar and the on-canvas
    /// controls — one source of truth, no parallel state. ContentView receives
    /// it via the environment; selection/viewport/inspector-presentation live
    /// in it, so menu items and toolbar buttons mutate identical state.
    @State private var graphModel: GraphModel

    init() {
        let config = AppConfig()
        let model = AppModel(config: config)
        _appModel = State(initialValue: model)
        _graphModel = State(initialValue: GraphModel(service: { model.service }))
        // M2.8 evidence pass: the FIRST line of every log session identifies
        // the binary that produced it — no stale-bundle ambiguity ever again.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        AglogTrace.event("launch", "version=\(version)", "pass=M2.8-evidence")
    }

    var body: some Scene {
        WindowGroup("Aglog") {
            ContentView()
                .environment(appModel)
                .environment(graphModel)
        }
        .commands {
            AglogCommands(model: graphModel)
        }
        Settings {
            SettingsView()
                .environment(appModel)
        }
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
private struct AglogCommands: Commands {
    let model: GraphModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Aglog") {
                #if canImport(AppKit)
                NSApp.orderFrontStandardAboutPanel(nil)
                #endif
            }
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
            .keyboardShortcut("i", modifiers: [.command, .option])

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

            // Checkmark state mirrors the current mode via the Picker.
            Menu("Group By") {
                Picker("Group By", selection: groupingBinding) {
                    Text("None").tag(GroupByMode.none)
                    Text("Project").tag(GroupByMode.project)
                    Text("Session").tag(GroupByMode.session)
                    Text("Kind").tag(GroupByMode.kind)
                }
            }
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
}
