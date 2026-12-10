import Testing
import Foundation
@testable import Aglog

/// M3 model seams: the `LibraryModel` (FR-1 projects list, FR-8 timeline
/// fetch/state matrix, session reveal) + the FR-10 export path (bytes
/// VERBATIM from the mock service → injected save panel → file), plus the
/// `GraphModel` project parameter (FR-1: selecting a project re-queries the
/// graph). All fixture-driven through a stub `AglogServicing` — zero network.
@MainActor
@Suite("LibraryModel + export (FR-1/FR-8/FR-10)")
struct LibraryModelTests {
    // MARK: - Stub service (fixture-backed, recording)

    @MainActor
    final class RecordingService: AglogServicing {
        struct TimelineCall { let project: String; let days: Int? }
        struct WorkstreamCall { let project: String; let days: Int? }
        struct GraphCall { let days: Int?; let project: String? }
        struct KnowledgeCall {
            let project: String?
            let concept: String?
            let actor: String?
            let days: Int?
            let q: String?
            let ref: String?
        }

        var timelineCalls: [TimelineCall] = []
        var workstreamCalls: [WorkstreamCall] = []
        var graphCalls: [GraphCall] = []
        var knowledgeCalls: [KnowledgeCall] = []
        /// When set, the next timeline/workstream call throws this instead.
        var nextTimelineError: Error?
        var nextWorkstreamError: Error?
        var nextProjectsError: Error?
        var knowledgeResult: Result<[KnowledgeEntry], Error>?
        /// Phase-capture hooks (the RecoveryResyncTests phasesAtCall
        /// discipline): run at the start of each service call.
        var onTimelineCall: (() -> Void)?
        var onKnowledgeCall: (() -> Void)?

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            graphCalls.append(GraphCall(days: days, project: project))
            return try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
        }

        func projects(ref: String?) async throws -> [ProjectSummary] {
            if let error = nextProjectsError {
                nextProjectsError = nil
                throw error
            }
            return try Fixtures.decode([ProjectSummary].self, from: "projects.json")
        }

        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            onTimelineCall?()
            timelineCalls.append(TimelineCall(project: project, days: days))
            if let error = nextTimelineError {
                nextTimelineError = nil
                throw error
            }
            return try Fixtures.decode(Timeline.self, from: "timeline.json")
        }

        func workstream(project: String, days: Int?, ref: String?) async throws -> Data {
            workstreamCalls.append(WorkstreamCall(project: project, days: days))
            if let error = nextWorkstreamError {
                nextWorkstreamError = nil
                throw error
            }
            return try Fixtures.data("workstream.md")
        }

        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }

        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            onKnowledgeCall?()
            knowledgeCalls.append(KnowledgeCall(
                project: project, concept: concept, actor: actor,
                days: days, q: q, ref: ref
            ))
            if let knowledgeResult {
                return try knowledgeResult.get()
            }
            return try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
        }
    }

    private func makeLibrary(_ service: RecordingService, defaultDays: Int = 0) -> LibraryModel {
        LibraryModel(service: { service }, defaultDays: defaultDays)
    }

    // MARK: - FR-1 projects list

    @Test func projectsLoadThroughTheStubService() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        #expect(library.projectsPhase == .loading)
        await library.loadProjects()
        #expect(library.projectsPhase == .populated)
        #expect(library.projects.map(\.id) == ["Project/model-eval", "Project/xdmod"])
        // No selection yet: the graph stays unfiltered, the timeline needs a project.
        #expect(library.selectedProjectID == nil)
        #expect(library.timelinePhase == .needsProject)
    }

    @Test func projectsFailureSurfacesAndRetryRecovers() async throws {
        let service = RecordingService()
        service.nextProjectsError = AglogAPIError(
            code: .unauthorized, message: "missing or invalid bearer token", httpStatusCode: 401
        )
        let library = makeLibrary(service)
        await library.loadProjects()
        guard case .failed(let message) = library.projectsPhase else {
            Issue.record("expected .failed after a failed projects fetch")
            return
        }
        #expect(message.contains("missing or invalid bearer token"))
        await library.retryProjects()
        #expect(library.projectsPhase == .populated)
    }

    @Test func projectsEmptyIsADesignedState() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        // Empty projects list via a service returning no projects.
        struct EmptyProjectsService: AglogServicing {
            func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
            func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
            func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
                try Fixtures.decode(GraphPayload.self, from: "graph-empty.json")
            }
            func document(id: String, ref: String?) async throws -> AglogDocument {
                try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
            }
            func rawDocument(id: String, ref: String?) async throws -> Data { Data("{}".utf8) }
            func projects(ref: String?) async throws -> [ProjectSummary] { [] }
            func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
                try Fixtures.decode(Timeline.self, from: "timeline.json")
            }
            func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
            func review(days: Int?, ref: String?) async throws -> ReviewReport {
                try Fixtures.decode(ReviewReport.self, from: "review.json")
            }
            func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
                try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
            }

            func cluster(k: Int?) async throws -> ClusterResponse {
                try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
            }
            func link(_ request: LinkRequest) async throws -> LinkResponse {
                try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
            }
        }
        let empty = LibraryModel(service: { EmptyProjectsService() })
        await empty.loadProjects()
        #expect(empty.projectsPhase == .empty)
    }

    // MARK: - FR-8 timeline fetch (project + days parameters)

    @Test func selectingAProjectFetchesTimelineWithProjectAndDays() async throws {
        let service = RecordingService()
        let library = makeLibrary(service, defaultDays: 7)
        #expect(library.daysWindow == .week, "config defaultDays maps to the window enum")
        await library.selectProject("Project/xdmod")
        #expect(library.selectedProjectID == "Project/xdmod")
        #expect(library.timelinePhase == .populated)
        #expect(service.timelineCalls.count == 1)
        #expect(service.timelineCalls[0].project == "Project/xdmod")
        #expect(service.timelineCalls[0].days == 7, "the window's API days parameter is sent")

        // Changing the window re-queries with the new days value.
        await library.setDaysWindow(.month)
        #expect(library.daysWindow == .month)
        #expect(service.timelineCalls.last?.days == 30)

        // Switching to All Projects clears the timeline surface honestly.
        await library.selectProject(nil)
        #expect(library.timelinePhase == .needsProject)
        #expect(library.timeline == nil, "the stale payload does not survive an explicit All-Projects switch")
    }

    @Test func timelineFailureKeepsStalePayloadUnderTheBannerThenRecovers() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.selectProject("Project/xdmod")
        #expect(library.timelinePhase == .populated)
        let payloadBefore = library.timeline

        // A failed re-fetch (server blip): stale data stays, failure surfaces.
        service.nextTimelineError = AglogAPIError(
            code: .serverError, message: "boom", httpStatusCode: 500
        )
        await library.setDaysWindow(.month)
        guard case .failed(let message) = library.timelinePhase else {
            Issue.record("expected .failed after a failed re-fetch")
            return
        }
        #expect(message.contains("boom"))
        #expect(library.timeline != nil, "stale payload stays visible under the banner (FR-17 discipline)")
        #expect(library.timeline == payloadBefore)

        // Retry recovers to populated (no relaunch).
        await library.retryTimeline()
        #expect(library.timelinePhase == .populated)
    }

    // MARK: - FR-17 preserving retries (2026-12-10 follow-up: the retry
    // wrappers must not flip a loading skeleton over stale content)

    /// retryTimeline over a stale payload under the failure banner must NOT
    /// flip to .loading (FR-17): the phase at the service call stays
    /// .failed — the stale content stays visible — then heals to .populated.
    @Test func retryTimelinePreservesStaleContentUnderTheFailureBanner() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.selectProject("Project/xdmod")
        #expect(library.timelinePhase == .populated)

        // The outage shape: a refresh fails OVER the visible payload
        // (stale-under-banner, FR-17).
        service.nextTimelineError = AglogAPIError(
            code: .serverError, message: "boom", httpStatusCode: 500
        )
        await library.loadTimeline(preservingPhase: true)
        guard case .failed = library.timelinePhase else {
            Issue.record("expected .failed after the failed in-place refresh")
            return
        }
        #expect(library.timeline != nil, "the stale payload stays visible under the banner")

        // The retry: the phase AT the service call must stay .failed — no
        // loading flip over the stale content.
        let failedPhase = library.timelinePhase
        var phasesAtCall: [LibraryModel.TimelinePhase] = []
        service.onTimelineCall = { phasesAtCall.append(library.timelinePhase) }
        await library.retryTimeline()
        #expect(phasesAtCall == [failedPhase],
                "retry over stale content must not flip the loading skeleton (FR-17)")
        #expect(library.timelinePhase == .populated, "the retry heals the surface")
    }

    /// retryTimeline with NO payload (a failed fetch, timeline == nil) shows
    /// the honest loading skeleton: the loader's own guard flips to .loading
    /// exactly when there is nothing to preserve.
    @Test func retryTimelineWithNoPayloadShowsTheHonestLoadingSkeleton() async throws {
        let service = RecordingService()
        service.nextTimelineError = AglogAPIError(
            code: .serverError, message: "boom", httpStatusCode: 500
        )
        let library = makeLibrary(service)
        await library.selectProject("Project/xdmod")
        guard case .failed = library.timelinePhase else {
            Issue.record("expected .failed after the first fetch")
            return
        }
        #expect(library.timeline == nil, "no payload was ever fetched")

        var phasesAtCall: [LibraryModel.TimelinePhase] = []
        service.onTimelineCall = { phasesAtCall.append(library.timelinePhase) }
        await library.retryTimeline()
        #expect(phasesAtCall == [.loading],
                "retry with nothing to preserve shows the honest loading skeleton")
        #expect(library.timelinePhase == .populated, "the retry heals the surface")
    }

    @Test func timelineEmptyWindowIsADesignedState() async throws {
        struct EmptyTimelineService: AglogServicing {
            func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
            func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
            func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
                try Fixtures.decode(GraphPayload.self, from: "graph-empty.json")
            }
            func document(id: String, ref: String?) async throws -> AglogDocument {
                try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
            }
            func rawDocument(id: String, ref: String?) async throws -> Data { Data("{}".utf8) }
            func projects(ref: String?) async throws -> [ProjectSummary] {
                try Fixtures.decode([ProjectSummary].self, from: "projects.json")
            }
            func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
                try Fixtures.decode(Timeline.self, from: "timeline.json")
                    .mapActivities { _ in [] } // simulate "no activity in the window"
            }
            func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
            func review(days: Int?, ref: String?) async throws -> ReviewReport {
                try Fixtures.decode(ReviewReport.self, from: "review.json")
            }
            func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
                try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
            }

            func cluster(k: Int?) async throws -> ClusterResponse {
                try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
            }
            func link(_ request: LinkRequest) async throws -> LinkResponse {
                try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
            }
        }
        let library = LibraryModel(service: { EmptyTimelineService() })
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        #expect(library.timelinePhase == .empty, "no activity in the selected window ≠ not connected")
        // Sessions without in-window activities still form (empty) sections —
        // the session itself is in-window truth; its header shows the count.
        #expect(library.sections.allSatisfy { $0.rows.isEmpty })
    }

    // MARK: - Derived view state + reveal

    @Test func derivedSectionsHistogramAndKnowledgeMatchThePureFunctions() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.selectProject("Project/xdmod")
        let payload = try #require(library.timeline)
        #expect(library.sections == TimelineSectioning.sections(from: payload))
        #expect(library.histogram == ActivityHistogram.dailyCounts(activities: payload.activities))
        #expect(library.knowledgeEntries.map(\.id) == KnowledgeList.entries(from: payload).map(\.id))

        // Session attribution: a knowledge entry's discovered_in activity → its session.
        #expect(library.session(ofActivity: "Activity/a1")?.id == "Session/s1")
        #expect(library.session(ofActivity: "Activity/missing") == nil)

        // Search filtering (FR-12, client-side over the fetched list).
        library.knowledgeSearchText = "sacct"
        #expect(library.filteredKnowledgeEntries.map(\.id) == ["Knowledge/k2"])
    }

    @Test func revealRequestsAreDistinctEvenForTheSameActivity() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        library.reveal(activityID: "Activity/a1")
        let first = try #require(library.revealRequest)
        #expect(first.activityID == "Activity/a1")
        library.reveal(activityID: "Activity/a1")
        #expect(library.revealRequest?.epoch != first.epoch,
                "re-revealing the same activity must re-fire the change signal")
        #expect(library.revealRequest?.activityID == "Activity/a1")
    }

    // MARK: - FR-11 All-Projects knowledge (GET /knowledge)

    @Test func allKnowledgeLoadsWithNoSelectedProjectAndMapsFiltersToQuery() async throws {
        let service = RecordingService()
        let library = LibraryModel(
            service: { service },
            defaultDays: 7,
            knowledgeQueryDebounceMilliseconds: 0
        )
        await library.setKnowledgeScope(.allProjects)

        // FR-20: no needs-project state — the corpus loads with no selection.
        #expect(library.selectedProjectID == nil)
        #expect(library.allKnowledgePhase == .populated)
        #expect(library.allKnowledge.map(\.id) == ["Knowledge/k2", "Knowledge/k1"])
        #expect(service.knowledgeCalls.count == 1)
        #expect(service.knowledgeCalls[0].project == nil)
        #expect(service.knowledgeCalls[0].concept == nil)
        #expect(service.knowledgeCalls[0].actor == nil)
        #expect(service.knowledgeCalls[0].days == 7, "the shared time window rides the query")
        #expect(service.knowledgeCalls[0].q == nil)
        #expect(service.knowledgeCalls[0].ref == nil)
        #expect(service.timelineCalls.isEmpty,
                "the All-Projects read never needs the per-project timeline")

        // Each native filter maps one-to-one to a /knowledge parameter.
        await library.setKnowledgeProject("Project/xdmod")
        await library.setKnowledgeConcept("Concept/sacct")
        await library.setKnowledgeActor("Actor/hermes")
        await library.setKnowledgeQuery("wall-clock")
        let call = try #require(service.knowledgeCalls.last)
        #expect(service.knowledgeCalls.count == 5)
        #expect(call.project == "Project/xdmod")
        #expect(call.concept == "Concept/sacct")
        #expect(call.actor == "Actor/hermes")
        #expect(call.days == 7)
        #expect(call.q == "wall-clock", "q is sent to the server, never re-filtered client-side")
    }

    @Test func allKnowledgeStateIsIndependentOfTheSelectedProject() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.setKnowledgeScope(.allProjects)
        let callsAfterScope = service.knowledgeCalls.count
        let corpus = library.allKnowledge

        // Dataset selection still drives the per-project timeline, but must
        // NOT refetch the All-Projects corpus (FR-11 independence).
        await library.selectProject("Project/xdmod")
        #expect(library.selectedProjectID == "Project/xdmod")
        #expect(service.knowledgeCalls.count == callsAfterScope)
        #expect(library.allKnowledge == corpus)
        #expect(library.allKnowledgePhase == .populated)

        // The All-Projects project FILTER is a separate control.
        await library.setKnowledgeProject("Project/xdmod")
        #expect(service.knowledgeCalls.count == callsAfterScope + 1)
    }

    @Test func hideSupersededIsAClientSideToggleOverTheFetchedSet() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.setKnowledgeScope(.allProjects)
        #expect(library.visibleAllKnowledgeEntries.map(\.id) == ["Knowledge/k2", "Knowledge/k1"])
        let calls = service.knowledgeCalls.count

        // k2 supersedes k1: hiding the OBJECT of the supersedes edge leaves
        // the chain head, with NO extra server round-trip.
        library.setHideSuperseded(true)
        #expect(library.visibleAllKnowledgeEntries.map(\.id) == ["Knowledge/k2"])
        #expect(service.knowledgeCalls.count == calls)

        library.setHideSuperseded(false)
        #expect(library.visibleAllKnowledgeEntries.map(\.id) == ["Knowledge/k2", "Knowledge/k1"])
    }

    @Test func allKnowledgeEmptyStateDistinguishesEmptyCorpusFromNoMatches() async throws {
        let service = RecordingService()
        service.knowledgeResult = .success([])
        let library = makeLibrary(service)
        await library.setKnowledgeScope(.allProjects)
        #expect(library.allKnowledgePhase == .empty)
        #expect(library.hasActiveAllKnowledgeFilters == false,
                "empty corpus is the first-run state, not no-matches")

        await library.setKnowledgeProject("Project/xdmod")
        #expect(library.allKnowledgePhase == .empty)
        #expect(library.hasActiveAllKnowledgeFilters,
                "the same empty response under a filter is the no-matches state")

        await library.resetAllKnowledgeFilters()
        #expect(library.knowledgeProject == nil)
        #expect(library.hasActiveAllKnowledgeFilters == false)
    }

    @Test func allKnowledgeFailureSurfacesAndRetryRecovers() async throws {
        let service = RecordingService()
        service.knowledgeResult = .failure(AglogAPIError(
            code: .serverError, message: "knowledge boom", httpStatusCode: 500
        ))
        let library = makeLibrary(service)
        await library.setKnowledgeScope(.allProjects)
        guard case .failed(let message) = library.allKnowledgePhase else {
            Issue.record("expected .failed after a failed knowledge fetch")
            return
        }
        #expect(message.contains("knowledge boom"))

        service.knowledgeResult = nil // back to the fixture
        await library.retryAllKnowledge()
        #expect(library.allKnowledgePhase == .populated)
    }

    /// The same no-flip property for retryAllKnowledge over a stale corpus
    /// (2026-12-10 follow-up): the phase at the service call stays .failed
    /// under the failure banner, then the retry heals.
    @Test func retryAllKnowledgePreservesStaleCorpusUnderTheFailureBanner() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.setKnowledgeScope(.allProjects)
        #expect(library.allKnowledgePhase == .populated)
        #expect(!library.allKnowledge.isEmpty)

        service.knowledgeResult = .failure(AglogAPIError(
            code: .serverError, message: "knowledge boom", httpStatusCode: 500
        ))
        await library.loadAllKnowledge(preservingPhase: true)
        guard case .failed = library.allKnowledgePhase else {
            Issue.record("expected .failed after the failed in-place refresh")
            return
        }
        #expect(!library.allKnowledge.isEmpty, "the stale corpus stays visible under the banner")

        let failedPhase = library.allKnowledgePhase
        var phasesAtCall: [LibraryModel.AllKnowledgePhase] = []
        service.onKnowledgeCall = { phasesAtCall.append(library.allKnowledgePhase) }
        service.knowledgeResult = nil // back to the fixture
        await library.retryAllKnowledge()
        #expect(phasesAtCall == [failedPhase],
                "retry over the stale corpus must not flip the loading skeleton (FR-17)")
        #expect(library.allKnowledgePhase == .populated, "the retry heals the corpus")
    }

    @Test func allKnowledgeCarriesTheCurrentRevisionPin() async throws {
        let service = RecordingService()
        var ref: String? = "commit-a"
        let library = LibraryModel(
            service: { service },
            knowledgeQueryDebounceMilliseconds: 0,
            revisionRef: { ref }
        )
        await library.setKnowledgeScope(.allProjects)
        #expect(service.knowledgeCalls.last?.ref == "commit-a")

        ref = "commit-b"
        await library.loadAllKnowledge()
        #expect(service.knowledgeCalls.last?.ref == "commit-b")
    }

    @Test func crossProjectRevealSelectsTheDerivedProjectBeforeRevealing() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        let timelineCalls = service.timelineCalls.count

        await library.reveal(activityID: "Activity/a1", projectID: "Project/other")
        #expect(library.selectedProjectID == "Project/other")
        #expect(service.timelineCalls.count == timelineCalls + 1)
        #expect(service.timelineCalls.last?.project == "Project/other")
        #expect(library.revealRequest?.activityID == "Activity/a1")
        #expect(library.revealRequest?.projectID == "Project/other")

        // Empty derived project: an honest no-op, never a silent jump into
        // whichever project happens to be selected.
        let callsBefore = service.timelineCalls.count
        await library.reveal(activityID: "Activity/a2", projectID: "")
        #expect(service.timelineCalls.count == callsBefore)
        #expect(library.revealRequest?.activityID == "Activity/a1")
    }

    // MARK: - FR-10 export (bytes verbatim, injected panel)

    @Test func exportWritesServerBytesVerbatimWithSuggestedFilename() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        #expect(library.hasSelectedProject)

        let fixtureBytes = try Fixtures.data("workstream.md")
        let destination = FileManager.default.temporaryDirectory
            .appending(path: "aglog-export-test-\(UUID().uuidString).md")
        var suggestedNames: [String] = []
        library.savePanelPresenter = { name in
            suggestedNames.append(name)
            return destination
        }

        await library.exportWorkstream()
        // The suggested filename follows workstream-<slug>.md (FR-10).
        #expect(suggestedNames == ["workstream-xdmod.md"])
        // The fetch carried the active project + window.
        #expect(service.workstreamCalls.map(\.project) == ["Project/xdmod"])
        // THE gate: the file on disk is byte-identical to the server payload.
        let written = try Data(contentsOf: destination)
        #expect(written == fixtureBytes)
        #expect(written.count == 962)
        guard case .succeeded(let url) = library.exportPhase else {
            Issue.record("expected .succeeded after a completed export")
            return
        }
        #expect(url == destination)
        try? FileManager.default.removeItem(at: destination)

        // The confirmation is transient: dismissal clears it.
        library.dismissExportConfirmation()
        #expect(library.exportPhase == .idle)
    }

    @Test func exportPanelCancelWritesNothingAndSurfacesNoError() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        library.savePanelPresenter = { _ in nil } // user cancels the save panel
        await library.exportWorkstream()
        #expect(library.exportPhase == .idle, "a cancelled panel is not an error")
    }

    @Test func exportFailureSurfacesInlineForRetry() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        service.nextWorkstreamError = AglogAPIError(
            code: .serverError, message: "kaboom", httpStatusCode: 500
        )
        library.savePanelPresenter = { _ in
            Issue.record("the panel must not present when the fetch failed")
            return nil
        }
        await library.exportWorkstream()
        guard case .failed(let message) = library.exportPhase else {
            Issue.record("expected .failed after a failed workstream fetch")
            return
        }
        #expect(message.contains("kaboom"))

        // Retry (the banner's action) completes the flow.
        library.savePanelPresenter = { _ in
            FileManager.default.temporaryDirectory.appending(path: "aglog-export-retry.md")
        }
        await library.exportWorkstream()
        if case .failed = library.exportPhase { Issue.record("retry did not recover the export") }
        try? FileManager.default.removeItem(
            at: FileManager.default.temporaryDirectory.appending(path: "aglog-export-retry.md")
        )
    }

    @Test func exportWithoutAProjectIsHonest() async throws {
        let service = RecordingService()
        let library = makeLibrary(service)
        await library.exportWorkstream()
        guard case .failed = library.exportPhase else {
            Issue.record("export without a project must surface a message, not fake success")
            return
        }
        #expect(service.workstreamCalls.isEmpty)
    }

    @Test func suggestedFilenamesSlugProjectNames() {
        #expect(WorkstreamFilename.suggested(projectName: "xdmod") == "workstream-xdmod.md")
        #expect(WorkstreamFilename.suggested(projectName: "Aglog Apple M1") == "workstream-aglog-apple-m1.md")
        #expect(WorkstreamFilename.suggested(projectName: "Xdmod Containerization!") == "workstream-xdmod-containerization.md")
        #expect(WorkstreamFilename.suggested(projectName: "!!!") == "workstream.md")
    }

    // MARK: - GraphModel project parameter (FR-1: selecting a project re-queries)

    @Test func graphModelFetchesWithTheSelectedProject() async throws {
        let service = RecordingService()
        let model = GraphModel(service: { service })
        await model.load()
        #expect(service.graphCalls.map(\.project) == [nil])

        // A project selection re-queries with the project parameter; All resets it.
        await model.setProject("Project/xdmod")
        #expect(model.projectID == "Project/xdmod")
        #expect(service.graphCalls.map(\.project) == [nil, "Project/xdmod"])

        await model.setProject(nil)
        #expect(service.graphCalls.map(\.project) == [nil, "Project/xdmod", nil])

        // Same-project re-set is a no-op (no redundant fetch).
        let fetchCount = service.graphCalls.count
        await model.setProject(nil)
        #expect(service.graphCalls.count == fetchCount)
    }
}

private extension Timeline {
    /// Test helper: a copy with the activities replaced (simulates an empty window).
    func mapActivities(_ transform: ([AglogDocument]) -> [AglogDocument]) -> Timeline {
        Timeline(project: project, sessions: sessions, activities: transform(activities), knowledge: knowledge)
    }
}
