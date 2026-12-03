import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Popover target for a chip / lineage badge: the document id to show.
struct KnowledgeChipTarget: Identifiable, Hashable {
    let id: String
    let isSupersedes: Bool
}

/// FR-11/FR-12 knowledge list: all knowledge entries of the active project's
/// timeline payload, newest first, with `about`-concept chips, `supersedes`
/// lineage indicators, a discovered-in session link, and a client-side term
/// search.
///
/// Design calls (M3):
/// - **Filter, not dim, on search.** The graph's dimming idiom is canvas
///   semantics (a picture stays whole); a LIST stays honest when its visible
///   rows ARE the result set — VoiceOver and keyboard navigation count what
///   is shown, and an honest "no matches" state replaces false silence.
/// - **Chip click = in-view detail popover** (label/statement + description
///   from `/doc`), with a "Show in Graph" escalation into the app's
///   established inspector path (the popover stays local because the concept
///   need not be in the current graph payload).
/// - **Supersedes indicator** is the lineage affordance: when the superseded
///   entry is in the list, the badge SELECTS it (the one-action way back);
///   when it dangles (out-of-window tolerance, spec §3.2), the badge pops its
///   `/doc` statement so the lineage never dead-ends.
/// - **Discovered-in session link** jumps to the timeline: it reveals the
///   exact activity row (table selection) inside its session section.
/// - State matrix = the graph's (skeleton / needs-project / empty / error /
///   stale-under-banner); every state view fills.
struct KnowledgeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(LibraryModel.self) private var model

    /// Escalations owned by the shell (destination switching lives in
    /// `ContentView` — the knowledge view just asks).
    let onRevealInTimeline: (_ activityID: String) -> Void
    let onShowInGraph: (_ id: String) -> Void

    /// The active popover target (`nil` = closed). The ROW owns the
    /// `.popover(item:)` attachment (anchored at its chips), so the binding
    /// flows down.
    @State private var chipTarget: KnowledgeChipTarget?
    /// List selection — the supersedes badge drives it (select the superseded entry).
    @State private var selectedEntryIDs: Set<String> = []

    var body: some View {
        ZStack(alignment: .top) {
            content
            banners
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("knowledge.view")
        .toolbar {
            searchToolbar
        }
        .task {
            // Arriving with a project already selected but nothing fetched
            // (the shared timeline belongs to whichever view landed first).
            if model.selectedProjectID != nil, model.timeline == nil {
                await model.loadTimeline()
            }
        }
    }

    // MARK: - State matrix

    @ViewBuilder
    private var content: some View {
        switch model.timelinePhase {
        case .needsProject:
            needsProjectState
        case .loading:
            ListSkeleton(title: "Loading knowledge")
        case .empty:
            // No ACTIVITY in the window at all — FR-20's per-project copy.
            ContentUnavailableView {
                Label("No activity in the selected window", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("Knowledge is listed per project — and this project has no activity in the \(model.daysWindow.title) window. Widen the window or choose another project.")
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .populated:
            knowledgeList
        case .failed(let message):
            if model.timeline != nil {
                knowledgeList // stale-under-banner
            } else {
                LibraryErrorState(
                    title: "Knowledge unavailable",
                    message: message
                ) {
                    Task {
                        await appModel.probeOnce()
                        await model.retryTimeline()
                    }
                }
            }
        }
    }

    private var needsProjectState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label("Choose a project", systemImage: "book")
            } description: {
                Text("Knowledge is listed per project. Choose a project from the Dataset menu (toolbar or File ▸ Dataset), or here:")
            }
            .textSelection(.enabled)
            if !model.projects.isEmpty {
                Picker("Project", selection: projectSelectionBinding) {
                    Text("Select…").tag(String?.none)
                    ForEach(model.projects, id: \.id) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 240)
                .accessibilityIdentifier("knowledge.projectPicker")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - FR-11 list

    private var knowledgeList: some View {
        let entries = model.filteredKnowledgeEntries
        return Group {
            if model.knowledgeEntries.isEmpty {
                // Populated timeline, zero lessons — its own honest state.
                ContentUnavailableView {
                    Label("No lessons recorded", systemImage: "lightbulb")
                } description: {
                    Text("This project's timeline has activity, but no knowledge entries yet — agents record lessons with `aglog know`.")
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView {
                    Label("No matches", systemImage: "magnifyingglass")
                } description: {
                    Text("No knowledge matches “\(model.knowledgeSearchText)”. Clear the search to see all \(model.knowledgeEntries.count) entr\(model.knowledgeEntries.count == 1 ? "y" : "ies").")
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedEntryIDs) {
                    if isFiltering {
                        Text("\(entries.count) match\(entries.count == 1 ? "" : "es") for “\(model.knowledgeSearchText)”")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("knowledge.matchCount")
                    }
                    ForEach(entries) { entry in
                        KnowledgeRow(
                            entry: entry,
                            sessionSummary: entry.discoveredIn.flatMap { model.session(ofActivity: $0)?.summary },
                            supersedesEntry: entry.supersedes.flatMap { model.knowledgeEntry($0) },
                            chipTarget: $chipTarget,
                            onSelectEntry: { id in selectedEntryIDs = [id] },
                            onRevealInTimeline: onRevealInTimeline,
                            onShowInGraph: onShowInGraph
                        )
                        .tag(entry.id)
                        .accessibilityIdentifier("knowledge.entry.\(entry.id)")
                    }
                }
                .listStyle(.inset)
                .accessibilityIdentifier("knowledge.list")
            }
        }
    }

    private var isFiltering: Bool {
        !model.knowledgeSearchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Toolbar (search = a plain TextField in a toolbar item, the
    // standing discipline; no `.searchable` managed field)

    @ToolbarContentBuilder
    private var searchToolbar: some ToolbarContent {
        ToolbarItemGroup {
            TextField("Search statements, details, concepts", text: searchBinding)
                .textFieldStyle(.roundedBorder)
                .frame(width: 210)
                .accessibilityLabel("Search knowledge")
                .disabled(model.knowledgeEntries.isEmpty)
                .help("Filter the knowledge list by term (statement, detail, or about concept)")
                .accessibilityIdentifier("toolbar.knowledgeSearch")
        }
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { model.knowledgeSearchText },
            set: { model.knowledgeSearchText = $0 }
        )
    }

    private var projectSelectionBinding: Binding<String?> {
        Binding(
            get: { model.selectedProjectID },
            set: { id in Task { await model.selectProject(id) } }
        )
    }

    // MARK: - Banners (one surface per purpose)

    private var showsFullScreenError: Bool {
        if case .failed = model.timelinePhase, model.timeline == nil { return true }
        return false
    }

    private var banners: some View {
        VStack(spacing: 8) {
            if appModel.state == .disconnected, !showsFullScreenError {
                StateBanner(
                    icon: "wifi.slash",
                    text: appModel.lastError ?? "Disconnected from server",
                    actionTitle: "Reconnect"
                ) {
                    Task { await appModel.probeOnce() }
                }
            }
            if case .failed(let message) = model.timelinePhase,
               model.timeline != nil, !showsFullScreenError {
                StateBanner(
                    icon: "exclamationmark.triangle",
                    text: message,
                    actionTitle: "Retry"
                ) {
                    Task { await model.retryTimeline() }
                }
            }
        }
        .padding()
    }
}

// MARK: - One knowledge row (statement + provenance + lineage + chips)

private struct KnowledgeRow: View {
    let entry: KnowledgeEntry
    let sessionSummary: String?
    /// Non-nil when the superseded entry is IN the list (selectable lineage).
    let supersedesEntry: KnowledgeEntry?
    let chipTarget: Binding<KnowledgeChipTarget?>
    let onSelectEntry: (_ id: String) -> Void
    let onRevealInTimeline: (_ activityID: String) -> Void
    let onShowInGraph: (_ id: String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                // FR-11: the statement, attributed.
                Text(entry.statement)
                    .font(.body.weight(.medium))
                Spacer(minLength: 8)
                if let date = entry.date {
                    Text(date, format: .dateTime.month().day().year())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                // Discovered-in session link (FR-11 + the M3 reveal).
                if let discoveredIn = entry.discoveredIn {
                    Button {
                        onRevealInTimeline(discoveredIn)
                    } label: {
                        Label(
                            sessionSummary.map { "in \($0)" } ?? "in timeline",
                            systemImage: "arrow.turn.down.right"
                        )
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel("Show in timeline — the session this was discovered in")
                    .help("Reveal the session where this was discovered, in the Timeline view")
                }

                // Supersedes indicator (FR-11): visible only when the entry
                // supersedes another. In-list → SELECT it (one-action way
                // back); dangling → popover its /doc statement.
                if let supersedes = entry.supersedes {
                    Button {
                        if let supersedesEntry {
                            onSelectEntry(supersedesEntry.id)
                        } else {
                            chipTarget.wrappedValue = KnowledgeChipTarget(id: supersedes, isSupersedes: true)
                        }
                    } label: {
                        Label(
                            supersedesEntry.map { "supersedes “\($0.statement)”" }
                                ?? "supersedes \(AglogID.short(supersedes))",
                            systemImage: "arrow.up.circle"
                        )
                        .foregroundStyle(.tint)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel("Supersedes an earlier knowledge entry")
                    .help("This lesson replaces an earlier one — click to see it")
                }

                // About-concept chips (FR-11): click = concept detail popover.
                ForEach(entry.about, id: \.self) { conceptID in
                    Button {
                        chipTarget.wrappedValue = KnowledgeChipTarget(id: conceptID, isSupersedes: false)
                    } label: {
                        Text(AglogID.short(conceptID))
                            .font(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.quaternary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Concept \(AglogID.short(conceptID))")
                    .help(conceptID)
                }
            }
        }
        .padding(.vertical, 2)
        .popover(item: chipTarget) { target in
            DocumentPopover(
                id: target.id,
                isSupersedes: target.isSupersedes,
                onShowInGraph: onShowInGraph
            )
        }
    }
}

// MARK: - Concept / document detail popover (chips + dangling supersedes)

private struct DocumentPopover: View {
    @Environment(LibraryModel.self) private var library
    let id: String
    let isSupersedes: Bool
    let onShowInGraph: (_ id: String) -> Void

    @State private var document: AglogDocument?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let document {
                if let statement = document.statement, !statement.isEmpty {
                    Text(statement).font(.body.weight(.medium))
                } else if let label = document.label, !label.isEmpty {
                    Text(label).font(.body.weight(.medium))
                }
                if let description = document.description, !description.isEmpty {
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(id)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Divider()
                HStack {
                    Button("Show in Graph") { onShowInGraph(id) }
                        .buttonStyle(.link)
                        .font(.callout)
                        .accessibilityIdentifier("knowledge.popover.showInGraph")
                    Spacer()
                    Button("Copy ID") {
                        #if canImport(AppKit)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                        #endif
                    }
                    .font(.callout)
                }
            } else if failed {
                Text(isSupersedes
                     ? "Couldn't load the superseded entry"
                     : "Couldn't load \(AglogID.short(id))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading…").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .task {
            do {
                // M2.12: through the library model's seam — the read carries
                // the current revision pin (no view can read at head while a
                // revision is pinned by accident).
                document = try await library.document(id: id)
                failed = false
            } catch {
                failed = true
            }
        }
    }
}

#Preview("Knowledge — fixture service") {
    let service = PreviewFixtureService()
    let library = LibraryModel(service: { service })
    let app = AppModel(config: AppConfig(), clientFactory: { _ in service })
    return KnowledgeView(
        onRevealInTimeline: { _ in },
        onShowInGraph: { _ in }
    )
    .environment(app)
    .environment(library)
    .frame(width: 640, height: 520)
}
