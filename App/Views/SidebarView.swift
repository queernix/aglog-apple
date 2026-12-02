import SwiftUI

/// FR-1 sidebar structure: Projects / Library / Curation, in order. M2: the
/// Library destinations select live views (Graph live; the rest placeholder
/// detail until M3/M4). The Projects section becomes the dynamic `/projects`
/// list when the Timeline lands (M3) — it shows the connected database until then.
struct SidebarView: View {
    @Environment(AppModel.self) private var appModel
    @Binding var selection: Destination?

    var body: some View {
        List(selection: $selection) {
            Section("Projects") {
                if let meta = appModel.meta {
                    Label(meta.database, systemImage: "folder")
                        .foregroundStyle(.secondary)
                        .help("Dynamic project list arrives with the Timeline view (M3)")
                } else {
                    Label("No server connection", systemImage: "folder.badge.questionmark")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Library") {
                ForEach([Destination.graph, .timeline, .knowledge]) { destination in
                    Label(destination.title, systemImage: destination.systemImage)
                        .tag(Optional(destination))
                }
            }
            Section("Curation") {
                Label(Destination.review.title, systemImage: Destination.review.systemImage)
                    .tag(Optional(Destination.review))
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Aglog")
    }
}
