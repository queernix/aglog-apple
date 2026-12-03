import Foundation
import Observation

/// M3 shared state (FR-1 dynamic projects + FR-8 timeline + FR-11 knowledge +
/// FR-10 export). One `@Observable` model, main-actor-isolated, created by
/// `AglogApp` so the sidebar, the timeline, the knowledge list, the toolbar
/// button, and the File-menu command all drive the SAME paths.
///
/// The Timeline and Knowledge views share ONE `/timeline` fetch: the knowledge
/// list IS the payload's knowledge set (spec §3.2 exposes no /knowledge
/// endpoint), one fetch keeps both views coherent, and the knowledge view's
/// discovered-in link can reveal the exact session in the timeline because
/// both read the same payload.
@MainActor
@Observable
final class LibraryModel {
    // MARK: Phases (the state matrix — same discipline as the graph)

    enum ProjectsPhase: Equatable {
        case loading
        case populated
        case empty
        case failed(String)
    }

    enum TimelinePhase: Equatable {
        /// No project selected: an honest per-view state (FR-20's
        /// populated/empty distinction — "choose a project" ≠ "not connected").
        case needsProject
        case loading
        case empty
        case populated
        case failed(String)
    }

    enum ExportPhase: Equatable {
        case idle
        case fetching
        case succeeded(URL)
        case failed(String)
    }

    /// A knowledge→timeline reveal request. The epoch makes re-revealing the
    /// same activity re-fire the view's change signal.
    struct RevealRequest: Equatable, Sendable {
        let activityID: String
        let epoch: Int
    }

    // MARK: State

    private let service: @MainActor () -> any AglogServicing

    /// M2.12: the revision pin every document-backed fetch carries (`nil` =
    /// live/head) — wired by the app to `HistoryModel.pinnedRef`, so the
    /// projects list, the shared timeline payload, and the workstream
    /// export all read at the commit the user is viewing.
    private let revisionRef: () -> String?

    private(set) var projects: [ProjectSummary] = []
    private(set) var projectsPhase: ProjectsPhase = .loading
    private(set) var selectedProjectID: String?

    private(set) var timeline: Timeline?
    private(set) var timelinePhase: TimelinePhase = .needsProject
    private(set) var daysWindow: GraphFilters.DaysWindow
    /// FR-12 search text; client-side over the fetched knowledge list (never re-queries).
    var knowledgeSearchText = ""

    private(set) var revealRequest: RevealRequest?

    private(set) var exportPhase: ExportPhase = .idle
    /// The save-panel seam (FR-10). Injected at app build time on macOS; tests
    /// substitute a deterministic presenter.
    var savePanelPresenter: SavePanelPresenter?

    private var projectsGeneration = 0
    private var timelineGeneration = 0
    private var exportGeneration = 0
    private var revealEpoch = 0

    // MARK: Init

    init(
        service: @escaping @MainActor () -> any AglogServicing,
        defaultDays: Int = 0,
        revisionRef: @escaping () -> String? = { nil }
    ) {
        self.service = service
        self.revisionRef = revisionRef
        switch defaultDays {
        case GraphFilters.DaysWindow.week.rawValue: self.daysWindow = .week
        case GraphFilters.DaysWindow.month.rawValue: self.daysWindow = .month
        case GraphFilters.DaysWindow.quarter.rawValue: self.daysWindow = .quarter
        default: self.daysWindow = .all
        }
    }

    // MARK: FR-1 — dynamic projects list

    /// - Parameter preservingPhase: M2.12 in-place refresh — keep the current
    ///   payload visible (no loading flip) while the fresh one is in flight;
    ///   used by the live-update / history-pin refresh paths.
    func loadProjects(preservingPhase: Bool = false) async {
        projectsGeneration += 1
        let generation = projectsGeneration
        if !(preservingPhase && !projects.isEmpty) {
            projectsPhase = .loading
        }
        do {
            let fetched = try await service().projects(ref: revisionRef())
            guard generation == projectsGeneration else { return }
            projects = fetched
            // A selection that vanished from the list (deleted project) clears.
            if let selectedProjectID, !fetched.contains(where: { $0.id == selectedProjectID }) {
                self.selectedProjectID = nil
                timeline = nil
                timelinePhase = .needsProject
            }
            projectsPhase = fetched.isEmpty ? .empty : .populated
        } catch {
            guard generation == projectsGeneration else { return }
            projectsPhase = .failed(AglogErrorDescription.describe(error))
        }
    }

    func retryProjects() async { await loadProjects() }

    var selectedProject: ProjectSummary? {
        projects.first { $0.id == selectedProjectID }
    }

    var hasSelectedProject: Bool { selectedProject != nil }

    // MARK: FR-8 — timeline fetch (project + days)

    /// The API `days` parameter for the current window (`nil` = omit → all time).
    var daysParameter: Int? { daysWindow == .all ? nil : daysWindow.rawValue }

    /// Selecting a project (sidebar) re-queries the timeline (FR-1). `nil` =
    /// All Projects → the timeline surface resets to its needs-project state.
    func selectProject(_ id: String?) async {
        selectedProjectID = id
        await loadTimeline()
    }

    func setDaysWindow(_ window: GraphFilters.DaysWindow) async {
        guard daysWindow != window else { return }
        daysWindow = window
        await loadTimeline()
    }

    /// - Parameter preservingPhase: M2.12 in-place refresh — keep the current
    ///   timeline visible (no loading flip) while the fresh one is in flight;
    ///   used by the live-update / history-pin refresh paths.
    func loadTimeline(preservingPhase: Bool = false) async {
        guard let projectID = selectedProjectID else {
            timelineGeneration += 1 // supersede any in-flight fetch
            timeline = nil
            timelinePhase = .needsProject
            return
        }
        timelineGeneration += 1
        let generation = timelineGeneration
        if !(preservingPhase && timeline != nil) {
            timelinePhase = .loading
        }
        do {
            let payload = try await service().timeline(
                project: projectID,
                days: daysParameter,
                ref: revisionRef()
            )
            guard generation == timelineGeneration else { return } // superseded
            timeline = payload
            timelinePhase = payload.activities.isEmpty ? .empty : .populated
        } catch {
            guard generation == timelineGeneration else { return }
            // The previous payload stays visible under the failure banner
            // (the graph's stale-under-banner discipline, FR-17).
            timelinePhase = .failed(AglogErrorDescription.describe(error))
        }
    }

    func retryTimeline() async { await loadTimeline() }

    // MARK: Derived view state (pure functions, unit-tested)

    var sections: [TimelineSection] {
        timeline.map { TimelineSectioning.sections(from: $0) } ?? []
    }

    var histogram: [DailyCount] {
        timeline.map { ActivityHistogram.dailyCounts(activities: $0.activities) } ?? []
    }

    var knowledgeEntries: [KnowledgeEntry] {
        timeline.map { KnowledgeList.entries(from: $0) } ?? []
    }

    var filteredKnowledgeEntries: [KnowledgeEntry] {
        KnowledgeList.filter(knowledgeEntries, query: knowledgeSearchText)
    }

    func activity(_ id: String) -> AglogDocument? {
        timeline?.activities.first { $0.id == id }
    }

    /// The session an activity belongs to (the knowledge view's discovered-in
    /// session link derives from this).
    func session(ofActivity id: String) -> AglogDocument? {
        guard let activity = activity(id), let sessionID = activity.session else { return nil }
        return timeline?.sessions.first { $0.id == sessionID }
    }

    func knowledgeEntry(_ id: String) -> KnowledgeEntry? {
        knowledgeEntries.first { $0.id == id }
    }

    /// M2.12: one raw document, read at the CURRENT revision pin — the
    /// seam the Knowledge view's detail popover fetches through (the model
    /// owns the ref, so no view can accidentally read at head while a
    /// revision is pinned).
    func document(id: String) async throws -> AglogDocument {
        try await service().document(id: id, ref: revisionRef())
    }

    // MARK: Reveal (knowledge → timeline navigation)

    func reveal(activityID: String) {
        revealEpoch += 1
        revealRequest = RevealRequest(activityID: activityID, epoch: revealEpoch)
    }

    // MARK: FR-10 — workstream export (ONE path: menu command + toolbar button)

    func exportWorkstream() async {
        guard let project = selectedProject else {
            // The menu disables this honestly; the guard is a safety net.
            exportPhase = .failed("Choose a project first — the workstream export covers one project.")
            return
        }
        exportGeneration += 1
        let generation = exportGeneration
        exportPhase = .fetching
        do {
            // The server's canonical markdown, VERBATIM — the client owns
            // nothing but the bytes (no transformation, FR-10 / spec §3.2).
            // M2.12: the read carries the current revision pin — exporting
            // a project's workstream AS OF the viewed revision is a
            // legitimate historical export (a document-backed read that
            // happens to land on disk).
            let bytes = try await service().workstream(
                project: project.id,
                days: daysParameter,
                ref: revisionRef()
            )
            guard generation == exportGeneration else { return }
            guard let presenter = savePanelPresenter else {
                exportPhase = .failed("No save dialog is available on this platform.")
                return
            }
            guard let url = await presenter(WorkstreamFilename.suggested(projectName: project.name)) else {
                exportPhase = .idle // user cancelled the panel: not an error
                return
            }
            try WorkstreamWriter.write(bytes, to: url)
            guard generation == exportGeneration else { return }
            exportPhase = .succeeded(url)
        } catch {
            guard generation == exportGeneration else { return }
            exportPhase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// The transient success confirmation clears on its own timer (the view
    /// drives the timer); clearing anything else is a no-op.
    func dismissExportConfirmation() {
        if case .succeeded = exportPhase {
            exportPhase = .idle
        }
    }
}
