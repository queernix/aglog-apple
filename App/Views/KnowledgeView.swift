import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Popover target for a chip / lineage badge: the document id to show plus
/// the graph project scope a "Show in Graph" escalation should start from
/// (`nil` = All Projects / global node).
struct KnowledgeChipTarget: Identifiable, Hashable {
    let id: String
    let isSupersedes: Bool
    let projectID: String?
}

/// FR-11/FR-12 knowledge list. Two scopes share the view:
///
/// - **Per-project (unchanged):** the selected project's knowledge rides the
///   shared `/timeline` payload — no extra fetch — with the existing
///   client-side term search, `about` chips, `supersedes` lineage, and the
///   discovered-in timeline reveal.
/// - **All-Projects (FR-11/FR-20):** `GET /knowledge` returns every project's
///   knowledge newest-first with derived project/actor context. Project,
///   concept, actor, time window, and text are NATIVE controls that map
///   one-to-one to backend WOQL query parameters; hide-superseded is the one
///   client-side view toggle. This scope has NO needs-project state and works
///   with no selected project.
///
/// Design calls (M3, retained):
/// - **Filter, not dim, on search.** A LIST stays honest when its visible
///   rows ARE the result set.
/// - **Chip click = in-view detail popover** with a "Show in Graph"
///   escalation into the app's anchored graph-reveal path.
/// - **Supersedes indicator** selects the superseded entry when it is in the
///   visible list; otherwise it pops the `/doc` statement (dangling lineage
///   never dead-ends).
/// - **Discovered-in link** jumps to the timeline, selecting the derived
///   project first for cross-project All-Projects rows.
/// - State matrix = the graph's (skeleton / empty / error / populated /
///   stale-under-banner); every state view fills.
struct KnowledgeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(LibraryModel.self) private var model
    @Environment(ServerLauncher.self) private var launcher: ServerLauncher?

    /// Escalations owned by the shell (destination switching lives in
    /// `ContentView` — the knowledge view just asks).
    let onRevealInTimeline: (_ activityID: String, _ projectID: String?) -> Void
    let onShowInGraph: (_ id: String, _ projectID: String?) -> Void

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
            knowledgeToolbar
        }
        .task {
            switch model.knowledgeScope {
            case .perProject:
                // Arriving with a project already selected but nothing fetched
                // (the shared timeline belongs to whichever view landed first).
                if model.selectedProjectID != nil, model.timeline == nil {
                    await model.loadTimeline()
                }
            case .allProjects:
                // FR-20: meaningful with no selected project. Re-read on
                // appearance at the CURRENT revision pin (a pin change while
                // another destination was active must not leave stale rows).
                await model.loadAllKnowledge(preservingPhase: true)
            }
        }
    }

    // MARK: - State matrix (scope-selected)

    @ViewBuilder
    private var content: some View {
        switch model.knowledgeScope {
        case .perProject:
            perProjectContent
        case .allProjects:
            allProjectsContent
        }
    }

    /// The M3 per-project state matrix, untouched (shared `/timeline`).
    @ViewBuilder
    private var perProjectContent: some View {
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
            perProjectKnowledgeList
        case .failed(let message):
            if model.timeline != nil {
                perProjectKnowledgeList // stale-under-banner
            } else {
                LibraryErrorState(
                    title: "Knowledge unavailable",
                    message: message,
                    retry: {
                        Task {
                            await appModel.probeOnce()
                            await model.retryTimeline()
                        }
                    },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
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

    // MARK: - FR-11 All-Projects scope

    /// Filters stay visible across loading/empty/error so the user can always
    /// change or clear them (the state matrix's honest-affordance rule).
    private var allProjectsContent: some View {
        VStack(spacing: 0) {
            allKnowledgeFilterBar
            Divider()
            allKnowledgeStateContent
        }
    }

    /// Native controls only — a menu Picker per server-side filter, the
    /// shared time-window Picker, and a checkbox Toggle for the one
    /// client-side view option. Every change re-queries `/knowledge`
    /// (debounced for the text field); none filters the corpus locally.
    private var allKnowledgeFilterBar: some View {
        HStack(spacing: 12) {
            Picker("Project", selection: knowledgeProjectBinding) {
                Text("All Projects").tag(String?.none)
                ForEach(model.availableKnowledgeProjects, id: \.self) { id in
                    Text(model.knowledgeProjectName(id)).tag(Optional(id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel("Project filter")
            .accessibilityIdentifier("knowledge.filter.project")
            .help("Filter to knowledge discovered in one project's sessions")

            Picker("Concept", selection: knowledgeConceptBinding) {
                Text("All Concepts").tag(String?.none)
                ForEach(model.availableKnowledgeConcepts, id: \.self) { id in
                    Text(AglogID.short(id)).tag(Optional(id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel("Concept filter")
            .accessibilityIdentifier("knowledge.filter.concept")
            .help("Filter to knowledge whose about set contains this concept")

            Picker("Actor", selection: knowledgeActorBinding) {
                Text("All Actors").tag(String?.none)
                ForEach(model.availableKnowledgeActors, id: \.self) { id in
                    Text(AglogID.short(id)).tag(Optional(id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel("Actor filter")
            .accessibilityIdentifier("knowledge.filter.actor")
            .help("Filter to knowledge whose discovering activity's actors contain this actor")

            Picker("Time window", selection: daysBinding) {
                ForEach(GraphFilters.DaysWindow.allCases, id: \.self) { window in
                    Text(window.title).tag(window)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel("Time window filter")
            .accessibilityIdentifier("knowledge.filter.days")
            .help("Filter knowledge by its at timestamp (the shared days window)")

            Toggle("Hide superseded", isOn: hideSupersededBinding)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("knowledge.filter.hideSuperseded")
                .help("Hide entries another entry supersedes — client-side over the fetched set")

            if model.hasActiveAllKnowledgeFilters || model.hideSuperseded {
                Button("Clear") {
                    Task { await model.resetAllKnowledgeFilters() }
                }
                .buttonStyle(.link)
                .font(.caption)
                .accessibilityIdentifier("knowledge.filter.clear")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var allKnowledgeStateContent: some View {
        switch model.allKnowledgePhase {
        case .loading:
            ListSkeleton(title: "Loading knowledge")
        case .empty:
            if model.hasActiveAllKnowledgeFilters {
                allKnowledgeNoMatchesState
            } else {
                allKnowledgeFirstRunState
            }
        case .populated:
            allKnowledgeList
        case .failed(let message):
            if !model.allKnowledge.isEmpty {
                allKnowledgeList // stale-under-banner
            } else {
                LibraryErrorState(
                    title: "Knowledge unavailable",
                    message: message,
                    retry: {
                        Task {
                            await appModel.probeOnce()
                            await model.retryAllKnowledge()
                        }
                    },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
            }
        }
    }

    /// FR-20: an empty corpus is the first-run state, NOT a needs-project
    /// prompt and NOT "no matches".
    private var allKnowledgeFirstRunState: some View {
        ContentUnavailableView {
            Label("No knowledge yet", systemImage: "lightbulb")
        } description: {
            Text("No data yet — agents record lessons with `aglog know` after `aglog session start`…")
        } actions: {
            Button("Copy Example") {
                PasteboardWriter.copy("aglog session start --actor hermes --project \"My Project\"")
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("knowledge.all.emptyCorpus")
    }

    private var allKnowledgeNoMatchesState: some View {
        ContentUnavailableView {
            Label("No matches", systemImage: "magnifyingglass")
        } description: {
            Text("No knowledge matches the current filters. Clear them to see the whole corpus.")
        } actions: {
            Button("Clear Filters") {
                Task { await model.resetAllKnowledgeFilters() }
            }
            .buttonStyle(.borderedProminent)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("knowledge.all.noMatches")
    }

    private var allKnowledgeList: some View {
        let entries = model.visibleAllKnowledgeEntries
        return Group {
            if entries.isEmpty {
                // The fetched set was non-empty but hide-superseded removed
                // every row (e.g. a supersedes cycle): honest no-matches.
                allKnowledgeNoMatchesState
            } else {
                List(selection: $selectedEntryIDs) {
                    if model.hasActiveAllKnowledgeFilters || model.hideSuperseded {
                        Text("\(entries.count) result\(entries.count == 1 ? "" : "s")")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("knowledge.all.matchCount")
                    }
                    ForEach(entries) { entry in
                        KnowledgeRow(
                            entry: entry,
                            showsDerivedContext: true,
                            timelineProjectID: entry.project,
                            canRevealInTimeline: (entry.discoveredIn != nil)
                                && (entry.project?.isEmpty == false),
                            sessionSummary: nil,
                            supersedesEntry: entries.first { $0.id == entry.supersedes },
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

    // MARK: - FR-11 per-project list (unchanged data path)

    private var perProjectKnowledgeList: some View {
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
                            showsDerivedContext: false,
                            timelineProjectID: model.selectedProjectID,
                            canRevealInTimeline: entry.discoveredIn != nil,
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

    // MARK: - Toolbar (native scope switch + search; no `.searchable`)

    @ToolbarContentBuilder
    private var knowledgeToolbar: some ToolbarContent {
        ToolbarItem {
            Picker("Scope", selection: scopeBinding) {
                Text("This Project").tag(LibraryModel.KnowledgeScope.perProject)
                Text("All Projects").tag(LibraryModel.KnowledgeScope.allProjects)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Knowledge scope")
            .accessibilityIdentifier("knowledge.scope")
            .help("Switch between the selected project's knowledge and every project's knowledge")
        }
        ToolbarItemGroup {
            TextField(
                model.knowledgeScope == .allProjects
                    ? "Search statements and details"
                    : "Search statements, details, concepts",
                text: searchBinding
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 210)
            .accessibilityLabel("Search knowledge")
            .disabled(searchDisabled)
            .help(model.knowledgeScope == .allProjects
                  ? "Server-side literal search over statement and detail (WOQL Regexp)"
                  : "Filter the knowledge list by term (statement, detail, or about concept)")
            .accessibilityIdentifier("toolbar.knowledgeSearch")
        }
    }

    private var searchDisabled: Bool {
        switch model.knowledgeScope {
        case .perProject: return model.knowledgeEntries.isEmpty
        case .allProjects: return false
        }
    }

    private var scopeBinding: Binding<LibraryModel.KnowledgeScope> {
        Binding(
            get: { model.knowledgeScope },
            set: { scope in Task { await model.setKnowledgeScope(scope) } }
        )
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: {
                model.knowledgeScope == .allProjects
                    ? model.knowledgeQuery
                    : model.knowledgeSearchText
            },
            set: { value in
                if model.knowledgeScope == .allProjects {
                    // Immediate local echo + debounced server query (q).
                    model.knowledgeQuery = value
                    Task { await model.setKnowledgeQuery(value) }
                } else {
                    model.knowledgeSearchText = value
                }
            }
        )
    }

    private var knowledgeProjectBinding: Binding<String?> {
        Binding(
            get: { model.knowledgeProject },
            set: { id in Task { await model.setKnowledgeProject(id) } }
        )
    }

    private var knowledgeConceptBinding: Binding<String?> {
        Binding(
            get: { model.knowledgeConcept },
            set: { id in Task { await model.setKnowledgeConcept(id) } }
        )
    }

    private var knowledgeActorBinding: Binding<String?> {
        Binding(
            get: { model.knowledgeActor },
            set: { id in Task { await model.setKnowledgeActor(id) } }
        )
    }

    private var daysBinding: Binding<GraphFilters.DaysWindow> {
        Binding(
            get: { model.daysWindow },
            set: { window in Task { await model.setDaysWindow(window) } }
        )
    }

    private var hideSupersededBinding: Binding<Bool> {
        Binding(
            get: { model.hideSuperseded },
            set: { model.setHideSuperseded($0) }
        )
    }

    private var projectSelectionBinding: Binding<String?> {
        Binding(
            get: { model.selectedProjectID },
            set: { id in Task { await model.selectProject(id) } }
        )
    }

    // MARK: - Banners (one surface per purpose)

    /// FR-18: the Start-server affordance derived from the launcher phase
    /// (same derivation as TimelineView).
    private var startServerTitle: String? {
        guard let launcher, launcher.isAvailable else { return nil }
        switch launcher.phase {
        case .idle, .failed: return "Start server"
        case .starting, .running: return nil
        }
    }

    private var startServerInProgress: Bool {
        guard let launcher, launcher.isAvailable else { return false }
        return launcher.phase == .starting
    }

    private func startServer() {
        guard let launcher else { return }
        Task { await launcher.start() }
    }

    private var showsFullScreenError: Bool {
        switch model.knowledgeScope {
        case .perProject:
            if case .failed = model.timelinePhase, model.timeline == nil { return true }
        case .allProjects:
            if case .failed = model.allKnowledgePhase, model.allKnowledge.isEmpty { return true }
        }
        return false
    }

    private var banners: some View {
        VStack(spacing: 8) {
            if appModel.state == .disconnected, !showsFullScreenError {
                StateBanner(
                    icon: "wifi.slash",
                    text: appModel.lastError ?? "Disconnected from server",
                    actionTitle: "Reconnect",
                    action: { Task { await appModel.probeOnce() } },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
            }
            if model.knowledgeScope == .perProject,
               case .failed(let message) = model.timelinePhase,
               model.timeline != nil, !showsFullScreenError {
                StateBanner(
                    icon: "exclamationmark.triangle",
                    text: message,
                    actionTitle: "Retry"
                ) {
                    Task { await model.retryTimeline() }
                }
            }
            if model.knowledgeScope == .allProjects,
               case .failed(let message) = model.allKnowledgePhase,
               !model.allKnowledge.isEmpty, !showsFullScreenError {
                StateBanner(
                    icon: "exclamationmark.triangle",
                    text: message,
                    actionTitle: "Retry"
                ) {
                    Task { await model.retryAllKnowledge() }
                }
            }
        }
        .padding()
    }
}

// MARK: - One knowledge row (statement + provenance + lineage + chips)

private struct KnowledgeRow: View {
    let entry: KnowledgeEntry
    /// All-Projects rows show the derived project/actor context; per-project
    /// rows keep their original timeline/session presentation.
    let showsDerivedContext: Bool
    /// The project the discovered-in timeline jump must select first
    /// (`nil`/empty = no honest timeline jump for this row).
    let timelineProjectID: String?
    let canRevealInTimeline: Bool
    let sessionSummary: String?
    /// Non-nil when the superseded entry is IN the visible list (selectable lineage).
    let supersedesEntry: KnowledgeEntry?
    let chipTarget: Binding<KnowledgeChipTarget?>
    let onSelectEntry: (_ id: String) -> Void
    let onRevealInTimeline: (_ activityID: String, _ projectID: String?) -> Void
    let onShowInGraph: (_ id: String, _ projectID: String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsDerivedContext {
                HStack(spacing: 10) {
                    Label(projectTitle, systemImage: "folder")
                        .accessibilityIdentifier("knowledge.entry.project.\(entry.id)")
                    if let actors = entry.actors, !actors.isEmpty {
                        Label(
                            actors.map(AglogID.short).joined(separator: ", "),
                            systemImage: "person.2"
                        )
                        .accessibilityIdentifier("knowledge.entry.actors.\(entry.id)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline) {
                // FR-11: the statement, attributed.
                Text(entry.statement)
                    .font(.body.weight(.medium))
                    .accessibilityIdentifier("knowledge.entry.statement.\(entry.id)")
                Spacer(minLength: 8)
                if let date = entry.date {
                    Text(date, format: .dateTime.month().day().year())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                // Discovered-in timeline link (FR-11 + cross-project reveal).
                if let discoveredIn = entry.discoveredIn, canRevealInTimeline {
                    Button {
                        onRevealInTimeline(discoveredIn, timelineProjectID)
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
                    .accessibilityIdentifier("knowledge.entry.timeline.\(entry.id)")
                }

                // Supersedes indicator (FR-11): visible only when the entry
                // supersedes another. In-list → SELECT it (one-action way
                // back); dangling/hidden → popover its /doc statement.
                if let supersedes = entry.supersedes {
                    Button {
                        if let supersedesEntry {
                            onSelectEntry(supersedesEntry.id)
                        } else {
                            chipTarget.wrappedValue = KnowledgeChipTarget(
                                id: supersedes,
                                isSupersedes: true,
                                projectID: showsDerivedContext ? entry.project : timelineProjectID
                            )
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
                    .accessibilityIdentifier("knowledge.entry.supersedes.\(entry.id)")
                }

                // About-concept chips (FR-11): click = concept detail popover.
                // Concepts are global nodes, so Show in Graph starts from All
                // Projects (nil projectID), not the entry's project.
                ForEach(entry.about, id: \.self) { conceptID in
                    Button {
                        chipTarget.wrappedValue = KnowledgeChipTarget(
                            id: conceptID,
                            isSupersedes: false,
                            projectID: nil
                        )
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
                    .accessibilityIdentifier("knowledge.concept.\(conceptID)")
                }
            }
        }
        .padding(.vertical, 2)
        .popover(item: chipTarget) { target in
            DocumentPopover(
                id: target.id,
                isSupersedes: target.isSupersedes,
                projectID: target.projectID,
                onShowInGraph: onShowInGraph
            )
        }
    }

    private var projectTitle: String {
        guard let project = entry.project, !project.isEmpty else {
            return "No project"
        }
        return AglogID.short(project)
    }
}

// MARK: - Concept / document detail popover (chips + dangling supersedes)

private struct DocumentPopover: View {
    @Environment(LibraryModel.self) private var library
    let id: String
    let isSupersedes: Bool
    /// Graph scope for "Show in Graph" (`nil` = All Projects/global).
    let projectID: String?
    let onShowInGraph: (_ id: String, _ projectID: String?) -> Void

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
                    Button("Show in Graph") { onShowInGraph(id, projectID) }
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
    let config = AppConfig()
    let app = AppModel(config: config, clientFactory: { _ in service })
    let launcher = ServerLauncher(config: config)
    return KnowledgeView(
        onRevealInTimeline: { _, _ in },
        onShowInGraph: { _, _ in }
    )
    .environment(app)
    .environment(library)
    .environment(launcher)
    .frame(width: 760, height: 520)
}