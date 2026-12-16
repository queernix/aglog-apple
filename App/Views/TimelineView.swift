import SwiftUI
import Charts

/// FR-8 project timeline: a `Table` (at / kind / summary / actor) with SESSION
/// SECTIONS and KNOWLEDGE CALLOUTS, plus the FR-9 activity-cadence histogram
/// and the FR-10 workstream-export entry point.
///
/// Design calls (M3):
/// - **Table, sections, callouts-as-rows.** One `Table` keeps the timeline a
///   single lazy, sortable, keyboard-navigable, VoiceOver-readable structure
///   (NFR-1/NFR-4; macOS `Table` is virtualized by default — large projects
///   cost nothing extra). Knowledge callouts render as their OWN rows
///   immediately after the activity they were `discovered_in` — an in-cell
///   annotation would break the four-column contract and `Table`'s column
///   layout; a distinct row cannot. Callout rows are visually distinct
///   (lightbulb, knowledge tint, italic statement) so they read as annotations
///   of the row above, not as activities.
/// - **Sessions as sections, newest session section first, newest rows within
///   a section** (binding M3 spec). Per-section counts live in the section
///   header ("3 activities · 2 lessons") so density is visible before scrolling.
/// - **Chart above the table** (FR-9): the cadence histogram is the window's
///   executive summary — context before rows. Compact (110pt), semantic
///   `.tint` bars only (spec §6.2), collapsible via a standard
///   `DisclosureGroup` (mouse + keyboard paths, no gestures-only affordance).
/// - **State matrix = the graph's** (loading skeleton / needs-project /
///   empty-window / one-surface error with Retry / stale-under-banner).
///   Toolbar items are declared INSIDE this inspected content (the standing
///   toolbar discipline) and disable honestly when their action is
///   unavailable.
struct TimelineView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(LibraryModel.self) private var model
    @Environment(ServerLauncher.self) private var launcher: ServerLauncher?

    /// Table row selection (activity ids) — the knowledge view's
    /// discovered-in reveal drives it.
    @State private var selectedRowIDs: Set<String> = []
    /// The FR-9 cadence chart collapses per the user's choice.
    @State private var chartExpanded = true

    var body: some View {
        ZStack(alignment: .top) {
            content
            banners
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("timeline.view")
        .toolbar {
            timelineToolbar
        }
        .task {
            // Arriving at the destination with a project already selected but
            // nothing fetched (e.g. selected while on Graph) still needs data.
            if model.selectedProjectID != nil, model.timeline == nil {
                await model.loadTimeline()
            }
            // 2026-12-09 daemon-outage report: arriving at a FAILED fetch
            // (stale payload under the failure banner — e.g. the last
            // refresh ran while the server was down) retries IN PLACE:
            // arrival is a recovery opportunity, not just the banner's
            // Retry button. The `timeline != nil` clause keeps this
            // disjoint from the first fetch above (a no-payload failure
            // already refetches there) and preserves the stale content
            // under the banner — no loading flip.
            if model.selectedProjectID != nil, case .failed = model.timelinePhase, model.timeline != nil {
                await model.loadTimeline(preservingPhase: true)
            }
            // Cross-project reveal (FR-11): the destination may be mounted
            // AFTER `LibraryModel.reveal` fired, so apply the current request
            // here as well as in `.onChange` below.
            applyRevealRequest(model.revealRequest)
        }
        .onChange(of: model.revealRequest) { _, request in
            applyRevealRequest(request)
        }
    }

    /// Reveal = select the discovered-in activity's row (its section and
    /// position follow; the selection is the visible highlight). Requests
    /// carry the project they belong to; a stale request for a different
    /// project is ignored rather than selecting a look-alike row.
    private func applyRevealRequest(_ request: LibraryModel.RevealRequest?) {
        guard let request else { return }
        if let projectID = request.projectID, projectID != model.selectedProjectID {
            return
        }
        selectedRowIDs = [request.activityID]
    }

    // MARK: - State matrix

    @ViewBuilder
    private var content: some View {
        switch model.timelinePhase {
        case .needsProject:
            needsProjectState
        case .loading:
            ListSkeleton(title: "Loading timeline")
        case .empty:
            emptyWindowState
        case .populated:
            populatedContent
        case .failed(let message):
            if model.timeline != nil {
                // Stale payload stays visible under the banner (FR-17).
                populatedContent
            } else {
                LibraryErrorState(
                    title: "Timeline unavailable",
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

    /// FR-20 distinction: "choose a project" is NOT "not connected" — this
    /// state offers the projects the sidebar holds, inline.
    private var needsProjectState: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label("Choose a project", systemImage: "calendar.day.timeline.left")
            } description: {
                Text("The timeline shows one project's sessions and activities. Choose a project from the Dataset menu (toolbar or File ▸ Dataset), or here:")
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
                .accessibilityIdentifier("timeline.projectPicker")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// FR-20: "No activity in this window" ≠ not connected ≠ no data at all.
    private var emptyWindowState: some View {
        ContentUnavailableView {
            Label("No activity in the selected window", systemImage: "calendar.badge.exclamationmark")
        } description: {
            Text("Project “\(model.selectedProject?.name ?? "")” has no activity in the \(model.daysWindow.title) window. Widen the window, or choose another project.")
        } actions: {
            Button("Retry") { Task { await model.retryTimeline() } }
            if model.daysWindow != .all {
                Button("Show All Time") { Task { await model.setDaysWindow(.all) } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var populatedContent: some View {
        VStack(spacing: 0) {
            cadenceChart
            Divider()
            timelineTable
        }
    }

    // MARK: - FR-9 cadence histogram

    private var cadenceChart: some View {
        DisclosureGroup(isExpanded: $chartExpanded) {
            Chart(model.histogram) { bin in
                BarMark(
                    x: .value("Day", bin.day, unit: .day),
                    y: .value("Activities", bin.count)
                )
                .foregroundStyle(.tint) // semantic color only (spec §6.2)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month().day())
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .frame(height: 110)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("timeline.cadenceChart")
        } label: {
            Label("Activity cadence", systemImage: "chart.bar.fill")
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - FR-8 table

    private var timelineTable: some View {
        Table(of: TimelineRow.self, selection: $selectedRowIDs) {
            TableColumn("At") { row in
                atCell(row)
            }
            .width(min: 72, ideal: 92)

            TableColumn("Kind") { row in
                kindCell(row)
            }
            .width(min: 64, ideal: 84)

            TableColumn("Summary") { row in
                summaryCell(row)
            }

            TableColumn("Actor") { row in
                actorCell(row)
            }
            .width(min: 72, ideal: 110)
        } rows: {
            ForEach(model.sections) { section in
                // macOS `Table` sections take a string header: the counts and
                // provenance ride the header TEXT (visible before scrolling).
                Section(sectionHeaderText(section)) {
                    ForEach(section.rows) { row in
                        // Custom cells live on the TableColumn closures above
                        // (the macOS 26 TableRow carries only its value).
                        TableRow(row)
                    }
                }
            }
        }
        .accessibilityIdentifier("timeline.table")
    }

    /// Per-section counts ride the section header (visible before scrolling).
    private func sectionHeaderText(_ section: TimelineSection) -> String {
        var text = "\(section.title)"
        if let startedAt = section.session.startedAt {
            text += " · \(dateText(startedAt))"
        }
        text += " — \(section.activityCount) activit\(section.activityCount == 1 ? "y" : "ies")"
        if section.knowledgeCount > 0 {
            text += " · \(section.knowledgeCount) lesson\(section.knowledgeCount == 1 ? "" : "s")"
        }
        if let actor = section.session.actor {
            text += " · \(AglogID.short(actor))"
        }
        return text
    }

    private func atCell(_ row: TimelineRow) -> some View {
        Group {
            if let date = AglogTimestamp.date(row.document.at) {
                Text(date, format: .dateTime.month().day().hour().minute())
                    .foregroundStyle(row.kind == .knowledge ? .secondary : .primary)
            } else {
                Text("—").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func kindCell(_ row: TimelineRow) -> some View {
        switch row.kind {
        case .activity:
            Text(row.document.kind ?? "—")
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(NodeTypeColor.color(for: .activity).opacity(0.18))
                )
                .foregroundStyle(NodeTypeColor.color(for: .activity))
        case .knowledge:
            Label("Lesson", systemImage: "lightbulb")
                .foregroundStyle(NodeTypeColor.color(for: .knowledge))
        }
    }

    /// Summary + FR-8's mentions/produced chips. Knowledge callout rows render
    /// the statement (italic, knowledge tint) — the row that reads as an
    /// annotation of the activity above it.
    private func summaryCell(_ row: TimelineRow) -> some View {
        HStack(spacing: 8) {
            switch row.kind {
            case .activity:
                Text(row.document.summary ?? "")
                    .lineLimit(2)
                chips((row.document.mentions ?? []) + (row.document.produced ?? []))
            case .knowledge:
                Text(row.document.statement ?? "")
                    .italic()
                    .foregroundStyle(NodeTypeColor.color(for: .knowledge))
            }
        }
    }

    private func actorCell(_ row: TimelineRow) -> some View {
        // The activity's own `actors` set is the ground truth (spec §3.2
        // deviation-edge rule — a missing actors LINK never means unattributed).
        Text(row.kind == .activity ? AglogID.shortNames(row.document.actors ?? []) : "")
            .foregroundStyle(.secondary)
    }

    /// Small reference chips (FR-8): short ids, caption, no custom colors.
    private func chips(_ ids: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(ids, id: \.self) { id in
                Text(AglogID.short(id))
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().strokeBorder(.quaternary))
                    .foregroundStyle(.secondary)
                    .help(id)
            }
        }
    }

    // MARK: - Toolbar (declared inside the inspected content — the standing
    // discipline; the File menu owns the ⌘E shortcut, the button keeps .help)

    @ToolbarContentBuilder
    private var timelineToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Picker("Time window", selection: windowBinding) {
                ForEach(GraphFilters.DaysWindow.allCases, id: \.self) { window in
                    Text(window.title).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 232)
            .accessibilityLabel("Timeline window")
            .disabled(!model.hasSelectedProject)
        }
        ToolbarItemGroup {
            Button {
                Task { await model.exportWorkstream() }
            } label: {
                Label("Export Workstream", systemImage: "square.and.arrow.up")
            }
            .accessibilityLabel("Export workstream")
            .help("Export Workstream… (⌘E) — saves the server's canonical markdown verbatim")
            .disabled(!model.hasSelectedProject)
            .accessibilityIdentifier("toolbar.exportWorkstream")
        }
    }

    private var windowBinding: Binding<GraphFilters.DaysWindow> {
        Binding(
            get: { model.daysWindow },
            set: { window in Task { await model.setDaysWindow(window) } }
        )
    }

    private var projectSelectionBinding: Binding<String?> {
        Binding(
            get: { model.selectedProjectID },
            set: { id in Task { await model.selectProject(id) } }
        )
    }

    // MARK: - Banners (one surface per purpose, top-aligned, defined stack)

    /// FR-18: the Start-server affordance derived from the launcher phase.
    /// `.idle`/`.failed` offers the action; `.starting` shows a spinner in
    /// the secondary slot; `.running` hides it (the child already runs).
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

    /// True when the full-screen error state already carries the failure —
    /// the banners stay hidden rather than duplicate it.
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
                    actionTitle: "Reconnect",
                    action: { Task { await appModel.probeOnce() } },
                    secondaryActionTitle: startServerTitle,
                    secondaryAction: { startServer() },
                    secondaryActionInProgress: startServerInProgress,
                    launchStatus: launcher?.phase
                )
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

    private func dateText(_ raw: String) -> String {
        guard let date = AglogTimestamp.date(raw) else { return raw }
        return date.formatted(.dateTime.month().day().hour().minute())
    }
}

#Preview("Timeline — fixture service") {
    let service = PreviewFixtureService()
    let library = LibraryModel(service: { service })
    let config = AppConfig()
    let app = AppModel(config: config, clientFactory: { _ in service })
    let launcher = ServerLauncher(config: config)
    return TimelineView()
        .environment(app)
        .environment(library)
        .environment(launcher)
        .frame(width: 720, height: 480)
}
