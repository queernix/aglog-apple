import SwiftUI

/// FR-1 sidebar: Projects (dynamic `/projects` list) / Library / Curation.
///
/// M3: the Projects section is LIVE — selecting a project re-queries the graph
/// and the timeline (the selection lives in `LibraryModel`; ContentView wires
/// it into `GraphModel.setProject`). An explicit **All Projects** row keeps
/// the unfiltered graph one click away — the one-action-way-back rule.
/// Timeline and Knowledge destinations are the real M3 views; Review stays a
/// placeholder but its detail renders the honest "in development" state.
///
/// M3.1 — THE DESTINATION ROWS ARE EXPLICIT-ACTION ROWS (user-reported
/// 2026-12-02: "everything in the left sidebar except for the projects
/// category currently doesn't do anything"). The M2 construction — plain
/// tagged `Label`s in a selection-bound sidebar `List`, the canonical
/// documented shape (`List(selection:)` + `.tag()`, Apple's own
/// NavigationSplitView example) — never engaged live on this macOS 26
/// build: clicks on the destination rows changed nothing while the
/// Projects rows (explicit buttons) worked in the SAME list. Root cause
/// NOT convictable from code + docs: tag/binding types match exactly
/// (both `Destination?`), the row construction is canonical, no macOS 26
/// List-selection regression is documented, and the path had NEVER been
/// live-verified (M2 shipped with no XCUI click coverage; M3's UI test
/// that clicks these rows has never executed — GUI-session limitation).
/// Per the evidence-pass rule (three strikes → stop hypothesizing), the
/// fix takes the pattern PROVEN in this very list on this very build:
/// each destination row is a button whose action writes the selection
/// binding — the exact mechanism the working Projects rows use (and the
/// well-known direction of the button-vs-row conflict: a button inside a
/// List row receives the click; row selection does not). The `.tag`
/// stays on the row so the list still renders the selected-row highlight
/// when the binding is set — the documented direction "programmatic
/// changes to the selection property affect the list appearance". The
/// `destination_change` trace event (ContentView) is the localization
/// instrument: a row click with no trace line means the click never
/// reached the binding at all.
struct SidebarView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(LibraryModel.self) private var library
    @Binding var selection: Destination?

    var body: some View {
        List(selection: $selection) {
            Section("Projects") {
                projectsSection
            }
            Section("Library") {
                ForEach([Destination.graph, .timeline, .knowledge]) { destination in
                    destinationRow(destination)
                }
            }
            Section("Curation") {
                destinationRow(.review)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Aglog")
    }

    // MARK: - FR-1 destination rows (explicit-action; see the header's M3.1 note)

    /// A destination row: an explicit-action button that writes the selection
    /// binding — the Projects-row mechanism proven live on this build — with
    /// the row-level `.tag` kept so the list still highlights the active
    /// destination from the binding (and so the selection appearance is the
    /// native sidebar highlight, not a hand-rolled indicator).
    private func destinationRow(_ destination: Destination) -> some View {
        Button {
            selection = destination
        } label: {
            Label(destination.title, systemImage: destination.systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(Optional(destination))
        .accessibilityIdentifier("sidebar.destination.\(destination.rawValue)")
    }

    // MARK: - FR-1 dynamic projects (state matrix, lightweight rows)

    @ViewBuilder
    private var projectsSection: some View {
        if appModel.state == .disconnected {
            Label("No server connection", systemImage: "folder.badge.questionmark")
                .foregroundStyle(.secondary)
                .help("Projects load when the server is reachable")
        } else {
            switch library.projectsPhase {
            case .loading:
                Label("Loading projects…", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            case .empty:
                // FR-20 first-run copy, where the sidebar can carry it.
                Label("No projects yet", systemImage: "folder.badge.questionmark")
                    .foregroundStyle(.secondary)
                    .help("Projects appear when agents log work: aglog session start --actor A --project P")
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn't load projects")
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        Task { await library.retryProjects() }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("sidebar.projectsRetry")
                }
                .help(message)
            case .populated:
                projectRow(id: nil, name: "All Projects", icon: "square.grid.2x2")
                ForEach(library.projects, id: \.id) { project in
                    projectRow(id: project.id, name: project.name, icon: "folder")
                        .accessibilityIdentifier("sidebar.project.\(AglogSlug.slugify(project.name))")
                }
            }
        }
    }

    /// A project row: a plain button (selection state = the filled folder) —
    /// clicking sets the active project; it never hijacks the destination.
    private func projectRow(id: String?, name: String, icon: String) -> some View {
        Button {
            Task { await library.selectProject(id) }
        } label: {
            HStack {
                Label(
                    name,
                    systemImage: library.selectedProjectID == id
                        ? icon + ".fill"
                        : icon
                )
                if library.selectedProjectID == id {
                    Spacer()
                    Image(systemName: "checkmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(id == nil ? "All projects" : "Project \(name)")
        .help(id == nil
              ? "Show every project (unfiltered graph and no single-project timeline)"
              : "Make \(name) the active project — the graph and timeline re-query for it")
    }
}
