import SwiftUI

/// M2.11 SIDEBAR IA RESTRUCTURE (user-chosen shape): the DATASET selector —
/// a standard menu-style `Picker` in a leading `ToolbarItem`. Project
/// selection moved OUT of the sidebar (the sidebar is pure view navigation
/// now); this dropdown is the primary dataset affordance, and it renders on
/// EVERY destination (declared on the detail content in ContentView, the
/// standing toolbar discipline — inside the region that narrows with the
/// inspector): the timeline and knowledge views NEED a project, so the
/// affordance cannot be graph-scoped without dead-ending them.
///
/// One source of truth: `LibraryModel.selectedProjectID` / `selectProject`
/// (which re-queries the graph AND the timeline) — the same path the
/// File-menu Dataset submenu (parent-sequenced in AglogApp's `.commands`)
/// and the needs-project empty states' inline pickers drive. "All Projects"
/// stays the reset row: the one-action way back to the unfiltered graph.
struct DatasetMenu: View {
    @Environment(AppModel.self) private var appModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Picker("Dataset", selection: selection) {
            Text("All Projects").tag(String?.none)
            ForEach(library.projects, id: \.id) { project in
                Text(project.name).tag(String?.some(project.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(!menuState.isEnabled)
        .help(menuState.helpText)
        .accessibilityIdentifier("toolbar.dataset")
    }

    /// The SAME selection path every dataset affordance drives (the menu
    /// item, the inline pickers, and this dropdown) — one model function.
    private var selection: Binding<String?> {
        Binding(
            get: { library.selectedProjectID },
            set: { id in Task { await library.selectProject(id) } }
        )
    }

    /// The honesty rules (visible-but-greyed, never vanishing): the
    /// dropdown's enabled/help state derives from the SAME state matrix
    /// the old sidebar Projects section carried, as a testable value type.
    private var menuState: DatasetMenuState {
        let phase: DatasetMenuState.ProjectsState
        if appModel.state != .connected {
            phase = .disconnected
        } else {
            switch library.projectsPhase {
            case .loading: phase = .loading
            case .empty: phase = .empty
            case .failed: phase = .failed
            case .populated: phase = .populated
            }
        }
        return DatasetMenuState.compute(projectsState: phase)
    }
}

/// The dataset dropdown's enabled + help-text state — a value type so the
/// disable-honestly rules (disconnected / loading / failed / empty) are
/// unit-testable without a GUI, the same discipline as
/// `ToolbarSearchPresentation`.
struct DatasetMenuState: Equatable, Sendable {
    enum ProjectsState: Equatable, Sendable {
        case disconnected
        case loading
        case failed
        case empty
        case populated
    }

    let isEnabled: Bool
    let helpText: String

    static func compute(projectsState: ProjectsState) -> DatasetMenuState {
        switch projectsState {
        case .disconnected:
            return DatasetMenuState(
                isEnabled: false,
                helpText: "Projects load when the server is reachable."
            )
        case .loading:
            return DatasetMenuState(
                isEnabled: false,
                helpText: "Loading projects…"
            )
        case .failed:
            return DatasetMenuState(
                isEnabled: false,
                helpText: "Couldn't load projects — reconnect or retry from a view's banner."
            )
        case .empty:
            return DatasetMenuState(
                isEnabled: false,
                helpText: "No projects yet — projects appear when agents log work (aglog session start)."
            )
        case .populated:
            return DatasetMenuState(
                isEnabled: true,
                helpText: "Choose the dataset — the graph, timeline, and knowledge views show its data. All Projects resets the filter."
            )
        }
    }
}
