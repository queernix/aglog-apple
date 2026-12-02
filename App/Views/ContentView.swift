import SwiftUI

/// Sidebar destinations (FR-1): Projects / Library (Graph, Timeline, Knowledge) /
/// Curation (Review). M2: Graph is live; Timeline/Knowledge arrive in M3 and
/// Review in M4 (spec §6.3) — they render placeholder detail views until then.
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
/// M2.5a fix (live-user report: "toolbar items overlap the inspector panel"):
/// the `.inspector` now attaches to the **NavigationSplitView** — the level
/// that owns the window toolbar — instead of the detail column. An inspector
/// narrowing only the detail column left the window-level toolbar (time
/// window, type filters, `.searchable`, and every M2.5a control) laid out at
/// full window width, overlapping the inspector's leading edge. Attached at
/// the split-view level the toolbar compresses and slides left with the
/// inspector, for the pre-existing items and the new zoom/group-by/filter
/// controls alike. Hierarchy fix only — no custom backgrounds (§6.1).
struct ContentView: View {
    @Environment(AppModel.self) private var appModel

    @State private var destination: Destination? = .graph
    @State private var selectedNodeID: String?
    @State private var inspectorPresented = false

    // Feature models live here (not inside their views) so switching sidebar
    // destinations preserves graph/inspector state (FR-17); they are created once
    // with a service *provider* so config-driven client rebuilds stay visible.
    @State private var graphModel: GraphModel?
    @State private var inspectorModel: InspectorModel?

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $destination)
        } detail: {
            detail
        }
        .inspector(isPresented: $inspectorPresented) {
            if let inspectorModel {
                InspectorView(model: inspectorModel, rootID: selectedNodeID)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    inspectorPresented.toggle()
                } label: {
                    Label("Toggle Inspector", systemImage: "sidebar.trailing")
                }
                .accessibilityLabel("Toggle inspector")
            }
        }
        .task {
            await appModel.run()
        }
        .task {
            if graphModel == nil {
                graphModel = GraphModel(service: { appModel.service })
            }
            if inspectorModel == nil {
                inspectorModel = InspectorModel(service: { appModel.service })
            }
        }
        .onChange(of: selectedNodeID) { _, id in
            inspectorPresented = id != nil
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch destination {
        case .graph:
            if let graphModel {
                GraphView(model: graphModel, selection: $selectedNodeID)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .timeline:
            upcomingDestination(.timeline, milestone: "M3")
        case .knowledge:
            upcomingDestination(.knowledge, milestone: "M3")
        case .review:
            upcomingDestination(.review, milestone: "M4")
        case nil:
            Text("Select a destination in the sidebar")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func upcomingDestination(_ destination: Destination, milestone: String) -> some View {
        ContentUnavailableView(
            destination.title,
            systemImage: destination.systemImage,
            description: Text("This view arrives in milestone \(milestone) (spec §6.3).")
        )
    }
}

#Preview {
    let model = AppModel(config: AppConfig())
    return ContentView()
        .environment(model)
}
