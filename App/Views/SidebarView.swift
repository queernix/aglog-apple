import SwiftUI

/// FR-1 sidebar: Projects (dynamic `/projects` list) / Library / Curation.
///
/// M3: the Projects section is LIVE — selecting a project re-queries the graph
/// and the timeline (the selection lives in `LibraryModel`; ContentView wires
/// it into `GraphModel.setProject`). An explicit **All Projects** row keeps
/// the unfiltered graph one click away — the one-action-way-back rule.
/// Timeline and Knowledge destinations are the real M3 views; Review stays a
/// placeholder but its detail renders the honest "in development" state.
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
                    Label(destination.title, systemImage: destination.systemImage)
                        .tag(Optional(destination))
                        .accessibilityIdentifier("sidebar.destination.\(destination.rawValue)")
                }
            }
            Section("Curation") {
                Label(Destination.review.title, systemImage: Destination.review.systemImage)
                    .tag(Optional(Destination.review))
                    .accessibilityIdentifier("sidebar.destination.review")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Aglog")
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
