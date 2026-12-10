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

    /// FR-11's two knowledge scopes. The All-Projects scope reads
    /// `GET /knowledge` and is meaningful with NO selected project (FR-20);
    /// per-project stays the shared `/timeline` payload.
    enum KnowledgeScope: String, CaseIterable, Sendable {
        case perProject
        case allProjects
    }

    /// The All-Projects knowledge state matrix — deliberately has NO
    /// `needsProject` case (FR-20): the corpus is server-wide.
    enum AllKnowledgePhase: Equatable {
        case loading
        case empty
        case populated
        case failed(String)
    }

    /// A knowledge→timeline reveal request. The epoch makes re-revealing the
    /// same activity re-fire the view's change signal. `projectID` is the
    /// derived project the reveal must select first (cross-project jumps,
    /// FR-11); `nil` means "the already-selected project".
    struct RevealRequest: Equatable, Sendable {
        let activityID: String
        let projectID: String?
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

    // MARK: FR-11 All-Projects knowledge (GET /knowledge)
    //
    // This state is deliberately INDEPENDENT of `selectedProjectID`: the
    // corpus is server-wide, so All-Projects works with no project selected
    // (FR-20 — no needs-project state). Per-project mode keeps using the
    // shared `/timeline` payload above, untouched.

    private(set) var knowledgeScope: KnowledgeScope = .perProject
    private(set) var allKnowledge: [KnowledgeEntry] = []
    private(set) var allKnowledgePhase: AllKnowledgePhase = .loading

    /// Server-side `/knowledge` filters. `knowledgeProject`,
    /// `knowledgeConcept`, `knowledgeActor` map one-to-one to the endpoint's
    /// query parameters; the time window reuses `daysWindow`; `knowledgeQuery`
    /// is sent as `q` (NORMATIVE — never re-implemented client-side).
    var knowledgeProject: String?
    var knowledgeConcept: String?
    var knowledgeActor: String?
    var knowledgeQuery = ""
    /// View-level toggle over the returned `supersedes` fields (NOT an
    /// endpoint parameter): hides the objects of supersedes edges.
    var hideSuperseded = false

    /// Accumulated filter options (projects/concepts/actors) seen in the
    /// all-knowledge corpus, so a filtered response never shrinks the menus.
    private var knownKnowledgeProjects: Set<String> = []
    private var knownKnowledgeConcepts: Set<String> = []
    private var knownKnowledgeActors: Set<String> = []

    private(set) var revealRequest: RevealRequest?

    private(set) var exportPhase: ExportPhase = .idle
    /// The save-panel seam (FR-10). Injected at app build time on macOS; tests
    /// substitute a deterministic presenter.
    var savePanelPresenter: SavePanelPresenter?

    private var projectsGeneration = 0
    private var timelineGeneration = 0
    private var allKnowledgeGeneration = 0
    private var allKnowledgeQueryGeneration = 0
    private var exportGeneration = 0
    private var revealEpoch = 0
    /// Debounce for the `q` text filter (tests inject 0).
    private let knowledgeQueryDebounceMilliseconds: Int

    // MARK: Init

    init(
        service: @escaping @MainActor () -> any AglogServicing,
        defaultDays: Int = 0,
        knowledgeQueryDebounceMilliseconds: Int = 300,
        revisionRef: @escaping () -> String? = { nil }
    ) {
        self.service = service
        self.revisionRef = revisionRef
        self.knowledgeQueryDebounceMilliseconds = max(0, knowledgeQueryDebounceMilliseconds)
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

    /// Preserving retry (FR-17): keeps visible content; the loader's guard shows the honest skeleton when there is none.
    func retryProjects() async { await loadProjects(preservingPhase: true) }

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
        // The All-Projects scope reuses this same time-window state (FR-11);
        // per-project mode is unchanged (the timeline fetch above).
        if knowledgeScope == .allProjects {
            await loadAllKnowledge()
        }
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

    /// Preserving retry (FR-17): keeps visible content; the loader's guard shows the honest skeleton when there is none.
    func retryTimeline() async { await loadTimeline(preservingPhase: true) }

    // MARK: - FR-11 All-Projects knowledge (GET /knowledge)

    /// The `q` value sent on the wire (`nil` = omit → no text filter). The
    /// query text is sent verbatim when non-blank; the server owns matching
    /// (WOQL Regexp over statement/detail — clients MUST NOT re-filter).
    var knowledgeQueryParameter: String? {
        knowledgeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : knowledgeQuery
    }

    /// True when the server-side filter set narrows the corpus (drives the
    /// All-Projects empty-state copy: empty corpus vs no matches, FR-20).
    var hasActiveAllKnowledgeFilters: Bool {
        knowledgeProject != nil
            || knowledgeConcept != nil
            || knowledgeActor != nil
            || daysWindow != .all
            || knowledgeQueryParameter != nil
    }

    /// The All-Projects rows after the CLIENT-ONLY hide-superseded toggle.
    /// This is the only filtering applied to the fetched array; `q` and the
    /// project/concept/actor/days filters are all server-side (normative).
    var visibleAllKnowledgeEntries: [KnowledgeEntry] {
        guard hideSuperseded else { return allKnowledge }
        // Hide the OBJECTS of supersedes edges present in the fetched set —
        // what remains is the head of each chain (FR-11).
        let supersededIDs = Set(allKnowledge.compactMap(\.supersedes))
        return allKnowledge.filter { !supersededIDs.contains($0.id) }
    }

    /// Stable filter-menu options (accumulated across responses so applying a
    /// filter never collapses the other menus to the filtered subset).
    var availableKnowledgeProjects: [String] {
        knownKnowledgeProjects.union(knowledgeProject.map { [$0] } ?? []).sorted()
    }

    var availableKnowledgeConcepts: [String] {
        knownKnowledgeConcepts.union(knowledgeConcept.map { [$0] } ?? []).sorted()
    }

    var availableKnowledgeActors: [String] {
        knownKnowledgeActors.union(knowledgeActor.map { [$0] } ?? []).sorted()
    }

    func setKnowledgeScope(_ scope: KnowledgeScope) async {
        guard knowledgeScope != scope else { return }
        knowledgeScope = scope
        if scope == .allProjects {
            await loadAllKnowledge()
        }
    }

    func setKnowledgeProject(_ id: String?) async {
        let normalized = (id?.isEmpty == false) ? id : nil
        guard knowledgeProject != normalized else { return }
        knowledgeProject = normalized
        if knowledgeScope == .allProjects {
            await loadAllKnowledge()
        }
    }

    func setKnowledgeConcept(_ id: String?) async {
        let normalized = (id?.isEmpty == false) ? id : nil
        guard knowledgeConcept != normalized else { return }
        knowledgeConcept = normalized
        if knowledgeScope == .allProjects {
            await loadAllKnowledge()
        }
    }

    func setKnowledgeActor(_ id: String?) async {
        let normalized = (id?.isEmpty == false) ? id : nil
        guard knowledgeActor != normalized else { return }
        knowledgeActor = normalized
        if knowledgeScope == .allProjects {
            await loadAllKnowledge()
        }
    }

    /// Debounced `q` update: every keystroke re-arms the generation; only the
    /// last one after the quiet period hits the server.
    func setKnowledgeQuery(_ text: String) async {
        knowledgeQuery = text
        guard knowledgeScope == .allProjects else { return }
        allKnowledgeQueryGeneration += 1
        let generation = allKnowledgeQueryGeneration
        if knowledgeQueryDebounceMilliseconds > 0 {
            do {
                try await Task.sleep(for: .milliseconds(knowledgeQueryDebounceMilliseconds))
            } catch {
                return
            }
        }
        guard generation == allKnowledgeQueryGeneration else { return }
        await loadAllKnowledge()
    }

    func setHideSuperseded(_ hidden: Bool) {
        hideSuperseded = hidden
    }

    /// One-action way back from a no-matches empty state (FR-20): clear every
    /// server-side filter and the local hide-superseded toggle.
    func resetAllKnowledgeFilters() async {
        knowledgeProject = nil
        knowledgeConcept = nil
        knowledgeActor = nil
        knowledgeQuery = ""
        hideSuperseded = false
        if daysWindow != .all {
            daysWindow = .all
            await loadTimeline()
        }
        if knowledgeScope == .allProjects {
            await loadAllKnowledge()
        }
    }

    /// Load the All-Projects corpus with the current filter set + revision
    /// pin. Generation-guarded so a slow earlier filter response can never
    /// overwrite a newer one.
    func loadAllKnowledge(preservingPhase: Bool = false) async {
        allKnowledgeGeneration += 1
        let generation = allKnowledgeGeneration
        if !(preservingPhase && !allKnowledge.isEmpty) {
            allKnowledgePhase = .loading
        }
        do {
            let entries = try await service().fetchKnowledge(
                project: knowledgeProject,
                concept: knowledgeConcept,
                actor: knowledgeActor,
                days: daysParameter,
                q: knowledgeQueryParameter,
                ref: revisionRef()
            )
            guard generation == allKnowledgeGeneration else { return }
            allKnowledge = entries
            rememberKnowledgeFilterOptions(from: entries)
            allKnowledgePhase = entries.isEmpty ? .empty : .populated
        } catch {
            guard generation == allKnowledgeGeneration else { return }
            // Stale-under-banner, matching the graph/timeline discipline.
            allKnowledgePhase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// Preserving retry (FR-17): keeps visible content; the loader's guard shows the honest skeleton when there is none.
    func retryAllKnowledge() async { await loadAllKnowledge(preservingPhase: true) }

    private func rememberKnowledgeFilterOptions(from entries: [KnowledgeEntry]) {
        for entry in entries {
            if let project = entry.project, !project.isEmpty {
                knownKnowledgeProjects.insert(project)
            }
            knownKnowledgeConcepts.formUnion(entry.about)
            if let actors = entry.actors {
                knownKnowledgeActors.formUnion(actors)
            }
        }
    }

    /// Display name for a derived project id (the `/projects` name when
    /// known, else the id's short slug).
    func knowledgeProjectName(_ id: String) -> String {
        projects.first { $0.id == id }?.name ?? AglogID.short(id)
    }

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
        switch knowledgeScope {
        case .perProject:
            return knowledgeEntries.first { $0.id == id }
        case .allProjects:
            return allKnowledge.first { $0.id == id }
        }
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
        revealRequest = RevealRequest(
            activityID: activityID,
            projectID: selectedProjectID,
            epoch: revealEpoch
        )
    }

    /// Cross-project reveal (FR-11 All-Projects): select the derived project
    /// FIRST — awaiting its timeline load — then fire the reveal request, so
    /// the destination never renders a silent wrong-project jump. An empty
    /// derived project is REFUSED here (the view also hides the jump): there
    /// is no honest project to reveal in.
    func reveal(activityID: String, projectID: String?) async {
        guard let projectID, !projectID.isEmpty else { return }
        if projectID != selectedProjectID {
            await selectProject(projectID)
        }
        revealEpoch += 1
        revealRequest = RevealRequest(
            activityID: activityID,
            projectID: projectID,
            epoch: revealEpoch
        )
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
