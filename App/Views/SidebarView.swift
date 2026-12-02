import SwiftUI

/// FR-1 sidebar structure (Projects / Library / Curation). M1: destinations are
/// placeholders — Graph, Timeline, Knowledge, and Review views arrive in M2–M4.
/// Sidebar selection persistence across relaunches also lands with those views.
struct SidebarView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        List {
            // FR-1 §1: Projects — dynamic list from /projects (placeholder in M1).
            Section("Projects") {
                if let meta = appModel.meta {
                    Label(meta.database, systemImage: "folder")
                        .foregroundStyle(.secondary)
                } else {
                    Label("No server connection", systemImage: "folder.badge.questionmark")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Library") {
                destinationPlaceholder("Graph", systemImage: "circle.hexagongrid")
                destinationPlaceholder("Timeline", systemImage: "calendar.day.timeline.left")
                destinationPlaceholder("Knowledge", systemImage: "book")
            }
            Section("Curation") {
                destinationPlaceholder("Review", systemImage: "checklist")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Aglog")
    }

    private func destinationPlaceholder(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .help("\(title) arrives in a later milestone (spec §6.3)")
    }
}
