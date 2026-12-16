import Testing
import Foundation
@testable import Aglog

/// 2026-12-09 daemon-outage report (the frozen timeline): after the backend
/// daemon went down and came back, the timeline surface kept its LAST GOOD
/// (now stale) payload forever — data through 2026-12-08, no failure
/// banner, while the revision list looked current, so the user reasonably
/// concluded logging had stopped. Root cause (the server was verified
/// healthy): the RECOVERY path reloaded only the projects list. The poll
/// loop's state flip to `.connected` re-queried projects; the launch
/// `.task` did the same; the revision-epoch live refresh covered only the
/// ACTIVE destination; TimelineView's on-arrival fetch skips when a
/// payload exists; and nothing else ever re-queries the timeline — a stale
/// surface with no timer, no banner, and no refetch.
///
/// Testability note (honest): the gap is VIEW WIRING — which SwiftUI
/// `.task`/`.onChange` handler re-queries which model surface on which
/// event. There is no headless seam that can mount ContentView and drive a
/// connection-state transition (the repo's XCUI gates run in the user's GUI
/// session), so the RED gates are the SOURCE-STRUCTURE pins
/// (`#filePath`-anchored file reads, the ErrorTextSelectionTests /
/// InspectorBreadcrumbSnapshotTests discipline): each pins that a named
/// recovery handler re-syncs the stale-able library surfaces through the
/// `preservingPhase: true` in-place parameter (the stale content stays
/// visible, no loading flip). The two LibraryModel tests at the bottom are
/// NOT red against the pre-fix code — the model's in-place refresh
/// primitives already existed (the live-refresh and history-pin paths used
/// them); they pin the stale-under-failure → healed transitions the new
/// wiring depends on, as regression guards (the InspectorBreadcrumbSnapshot
/// Tests precedent).
@MainActor
@Suite("Recovery resync (2026-12-09 daemon-outage stale-timeline report)")
struct RecoveryResyncTests {

    // MARK: - Source-structure gates (#filePath discipline — the RED tests)

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    /// Comment-stripped source — the gates reason about CODE, not
    /// doc-comment mentions (a `/// …loadTimeline…` note must never satisfy
    /// a gate).
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The source slice between two anchor strings (the ErrorTextSelection
    /// Tests slicing discipline).
    private static func region(
        from startAnchor: String,
        to endAnchor: String,
        in source: String
    ) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    /// The resync helper the (re)connect path drives must reload EVERY
    /// stale-able library surface — the projects list first (a selection
    /// that vanished while the server was down must clear BEFORE the
    /// timeline guard reads it), then the timeline when a project is
    /// selected and the All-Projects corpus when that scope is active,
    /// both IN PLACE (`preservingPhase: true`: the stale content stays
    /// visible with no loading flip).
    @Test func resyncHelperReloadsProjectsThenTheStaleableSurfacesInPlace() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        #expect(code.contains("func resyncLibrarySurfaces"),
                "ContentView must define resyncLibrarySurfaces() — the (re)connect recovery sequence that reloads the stale-able library surfaces (the 2026-12-09 outage report)")
        let body = try Self.region(
            from: "func resyncLibrarySurfaces",
            to: "private var historyBanner",
            in: code
        )
        #expect(body.contains("loadProjects("),
                "the recovery sequence reloads the projects list (FR-1, the pre-existing behavior)")
        #expect(body.contains("hasSelectedProject"),
                "the timeline reload must be guarded by a selected project")
        #expect(body.contains("loadTimeline(preservingPhase: true)"),
                "the timeline reload must be in-place — preservingPhase keeps the stale payload visible with no loading flip")
        #expect(body.contains("knowledgeScope == .allProjects"),
                "the All-Projects corpus reload must be guarded by the active scope")
        #expect(body.contains("loadAllKnowledge(preservingPhase: true)"),
                "the All-Projects corpus reload must be in-place")
        // ORDER: the projects reload runs BEFORE the timeline guard — a
        // selection that vanished while the server was down clears inside
        // loadProjects (which also resets the timeline to its needs-project
        // state), so hasSelectedProject then skips the doomed fetch.
        let projectsAt = try #require(body.range(of: "loadProjects(")).lowerBound
        let timelineGuardAt = try #require(body.range(of: "hasSelectedProject")).lowerBound
        #expect(projectsAt < timelineGuardAt,
                "the projects list must reload BEFORE the timeline guard reads the selection")
    }

    /// The 2026-12-10 follow-up: the GRAPH is a stale-able Library surface
    /// too (the sidebar groups Graph under Library) and the DEFAULT
    /// destination — the (re)connect resync must heal it as well, not only
    /// projects/timeline/corpus (the outage would leave the graph frozen
    /// behind the same projects-only recovery). The graph refresh is the
    /// FIRST line: it has no dependency on the projects reload, and
    /// GraphModel.fetch shows its own honest loading skeleton when there
    /// is no payload.
    @Test func resyncHelperReloadsTheGraphSurfaceFirst() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        let body = try Self.region(
            from: "func resyncLibrarySurfaces",
            to: "private var historyBanner",
            in: code
        )
        #expect(body.contains("graphModel.refreshInPlace(source: \"reconnect\")"),
                "the (re)connect recovery must reload the graph surface — the sidebar groups Graph under Library and the graph is the default destination")
        // ORDER: the graph refresh runs FIRST, before the projects reload.
        let graphAt = try #require(body.range(of: "graphModel.refreshInPlace")).lowerBound
        let projectsAt = try #require(body.range(of: "loadProjects(")).lowerBound
        #expect(graphAt < projectsAt,
                "the graph refresh must be the resync's FIRST fetch — no dependency on the projects reload")
    }

    /// The poll loop's state flip to `.connected` is the app's ONLY "the
    /// server is back" signal on the reconnect path — the handler must run
    /// the full recovery sequence, not the projects list alone (the outage
    /// left the timeline frozen precisely because it ran projects only).
    @Test func reconnectStateTransitionResyncsTheLibrarySurfaces() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        let handler = try Self.region(
            from: ".onChange(of: appModel.state)",
            to: ".onChange(of: destination)",
            in: code
        )
        #expect(handler.contains("state == .connected"))
        #expect(handler.contains("resyncLibrarySurfaces()"),
                "the .connected transition must re-sync the library surfaces — reloading only the projects list left the timeline frozen forever (the 2026-12-09 outage report)")
    }

    /// The launch-time connected path runs the SAME recovery sequence (the
    /// two sites must not drift).
    @Test func launchTimeConnectedPathRunsTheSameRecoverySequence() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        let launchTask = try Self.region(
            from: "if appModel.state == .connected",
            to: ".onChange(of: appModel.state)",
            in: code
        )
        #expect(launchTask.contains("resyncLibrarySurfaces()"),
                "the launch .task's connected path must run the same recovery sequence as the state-change handler")
    }

    /// The revision-epoch live refresh must re-read the stale-able
    /// surfaces EVEN WHEN ANOTHER DESTINATION IS ACTIVE —
    /// refreshActiveView covers only the ACTIVE destination, so without
    /// this a head change landing while the user is elsewhere leaves the
    /// timeline frozen at its old payload (the on-arrival fetch then
    /// skips because a payload exists).
    @Test func revisionEpochLiveRefreshResyncsTheTimelineEvenWhenAnotherDestinationIsActive() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        let handler = try Self.region(
            from: ".onChange(of: appModel.revisionEpoch)",
            to: ".onChange(of: historyModel.pinnedRef)",
            in: code
        )
        #expect(handler.contains("hasSelectedProject"),
                "a head change must re-read the timeline whenever a project is selected — not only when the timeline is the visible destination")
        #expect(handler.contains("loadTimeline(preservingPhase: true)"),
                "the head-change timeline refresh must be in-place (no loading flip)")
        #expect(handler.contains("knowledgeScope == .allProjects"),
                "a head change must re-read the All-Projects corpus when that scope is active")
        #expect(handler.contains("!result.refreshedCorpus"),
                "when the active pass already reloaded the corpus the sweep must not fetch it twice — the refreshedCorpus flag replaces the old destination != .knowledge guard (same intent, uniform across destinations)")
        #expect(handler.contains("loadAllKnowledge(preservingPhase: true)"),
                "the head-change corpus refresh must be in-place (no loading flip)")
    }

    /// The 2026-12-10 follow-up (the duplicate-fetch coalescing): the
    /// active-view refresh reports which surfaces it already reloaded, and
    /// BOTH the revision-epoch and history-pin handlers skip the sweep
    /// fetch for a surface the active pass just fetched — previously the
    /// ACTIVE timeline (or per-project knowledge) was fetched twice
    /// sequentially: once by refreshActiveView, once by the sweep.
    @Test func activeRefreshHandlersCoalesceTheDuplicateSweepFetches() throws {
        let code = Self.code(try Self.source("App/Views/ContentView.swift"))
        #expect(code.contains("struct ActiveRefresh: Sendable"),
                "refreshActiveView must report what it refreshed through a result struct the handlers can read")
        #expect(code.contains("let landed: Bool"))
        #expect(code.contains("let refreshedTimeline: Bool"))
        #expect(code.contains("let refreshedCorpus: Bool"))
        #expect(code.contains("-> ActiveRefresh"),
                "refreshActiveView returns ActiveRefresh (was a bare Bool)")

        let epochHandler = try Self.region(
            from: ".onChange(of: appModel.revisionEpoch)",
            to: ".onChange(of: historyModel.pinnedRef)",
            in: code
        )
        let pinHandler = try Self.region(
            from: ".onChange(of: historyModel.pinnedRef)",
            to: "await inspectorModel.refreshStack()",
            in: code
        )
        // BOTH handlers guard each sweep fetch by the matching flag.
        for handler in [epochHandler, pinHandler] {
            #expect(handler.contains("let result = await refreshActiveView(source:"),
                    "the handler must capture the active-view refresh result")
            #expect(handler.contains("hasSelectedProject, !result.refreshedTimeline"),
                    "the timeline sweep must skip a surface the active pass already reloaded")
            #expect(handler.contains("loadTimeline(preservingPhase: true)"),
                    "the timeline sweep stays in-place (no loading flip)")
            #expect(handler.contains("knowledgeScope == .allProjects, !result.refreshedCorpus"),
                    "the corpus sweep must skip a surface the active pass already reloaded")
            #expect(handler.contains("loadAllKnowledge(preservingPhase: true)"),
                    "the corpus sweep stays in-place (no loading flip)")
        }
        // The notice gating moves onto the result struct (same meaning).
        #expect(epochHandler.contains("if result.landed"),
                "the Updated notice still gates on the active refresh landing")
    }

    /// TimelineView's on-arrival fetch previously skipped whenever a
    /// payload existed — arriving at a FAILED fetch (stale payload under
    /// the failure banner) left the surface dead behind its Retry button.
    /// Arrival is a recovery opportunity: it must retry IN PLACE (the
    /// stale content stays visible under the banner).
    @Test func timelineArrivalRefetchesAFailedFetchInPlace() throws {
        let code = Self.code(try Self.source("App/Views/TimelineView.swift"))
        let arrival = try Self.region(
            from: ".task {",
            to: ".onChange(of: model.revealRequest)",
            in: code
        )
        #expect(arrival.contains("case .failed = model.timelinePhase"),
                "arriving at a FAILED timeline must refetch — the on-arrival gap let the surface sit dead behind its Retry button")
        #expect(arrival.contains("loadTimeline(preservingPhase: true)"),
                "the arrival refetch must be in-place — the stale payload stays visible under the failure banner")
    }

    // MARK: - The model transitions the new wiring depends on (regression
    // pins — NOT red against the pre-fix code: the in-place refresh
    // primitives already existed; the bug was that no recovery event ever
    // called them for the timeline. They pin the heal the wiring drives.)

    /// Stub service: fixture-backed with one-shot failure injection and
    /// phase-capture hooks (the HistoryModelTests onTimelineCall
    /// discipline).
    @MainActor
    final class OutageStubService: AglogServicing {
        /// When set, the next meta call throws this instead (the outage).
        var nextMetaError: Error?
        /// When set, the next timeline call throws this instead (the outage).
        var nextTimelineError: Error?
        /// When set, the next fetchKnowledge call throws this instead.
        var nextKnowledgeError: Error?
        /// From the next timeline call on, serve the fixture MINUS its last
        /// activity — the "fresh data landed" shape.
        var serveTrimmedTimeline = false
        /// Phase capture at each service call.
        var onTimelineCall: (() -> Void)?
        var onKnowledgeCall: (() -> Void)?
        var onGraphCall: (() -> Void)?
        var onProjectsCall: (() -> Void)?

        func meta() async throws -> Meta {
            if let error = nextMetaError {
                nextMetaError = nil
                throw error
            }
            return try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            onGraphCall?()
            return try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
        }

        func projects(ref: String?) async throws -> [ProjectSummary] {
            onProjectsCall?()
            return try Fixtures.decode([ProjectSummary].self, from: "projects.json")
        }

        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            onTimelineCall?()
            if let error = nextTimelineError {
                nextTimelineError = nil
                throw error
            }
            let payload = try Fixtures.decode(Timeline.self, from: "timeline.json")
            guard serveTrimmedTimeline else { return payload }
            return Timeline(
                project: payload.project,
                sessions: payload.sessions,
                activities: Array(payload.activities.dropLast()),
                knowledge: payload.knowledge
            )
        }

        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }

        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }

        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            onKnowledgeCall?()
            if let error = nextKnowledgeError {
                nextKnowledgeError = nil
                throw error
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

    /// The reconnect refetch heals a FAILED timeline IN PLACE: the stale
    /// payload stays visible (no loading flip) while the fresh one is in
    /// flight, then the fresh payload REPLACES the stale one — the
    /// frozen-forever symptom, gone.
    @Test func reconnectRefetchHealsAFailedTimelineInPlace() async throws {
        let service = OutageStubService()
        let library = LibraryModel(service: { service })
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        #expect(library.timelinePhase == .populated)
        let staleCount = try #require(library.timeline).activities.count

        // The outage shape: a refresh while the server is down fails OVER
        // the visible payload (stale-under-banner, FR-17) — the exact
        // surface the user saw frozen.
        service.nextTimelineError = URLError(.cannotConnectToHost)
        await library.loadTimeline(preservingPhase: true)
        guard case .failed = library.timelinePhase else {
            Issue.record("the outage refresh must surface the failure")
            return
        }
        #expect(library.timeline != nil, "the stale payload stays visible under the failure banner")

        // The reconnect refetch — the exact call the new wiring makes.
        service.serveTrimmedTimeline = true
        let failedPhase = library.timelinePhase  // .failed with the real message
        var phasesAtCall: [LibraryModel.TimelinePhase] = []
        service.onTimelineCall = { phasesAtCall.append(library.timelinePhase) }
        await library.loadTimeline(preservingPhase: true)

        #expect(phasesAtCall == [failedPhase],
                "the in-place heal never flips the loading skeleton over the stale payload")
        #expect(library.timelinePhase == .populated)
        #expect(library.timeline?.activities.count == staleCount - 1,
                "the fresh payload replaces the stale one — the frozen-forever symptom")
    }

    /// The same heal property for the All-Projects corpus: a failed corpus
    /// refresh heals in place, stale rows visible throughout.
    @Test func reconnectRefetchHealsAFailedAllKnowledgeCorpusInPlace() async throws {
        let service = OutageStubService()
        let library = LibraryModel(service: { service })
        await library.setKnowledgeScope(.allProjects)
        #expect(library.allKnowledgePhase == .populated)
        #expect(!library.allKnowledge.isEmpty)

        service.nextKnowledgeError = URLError(.cannotConnectToHost)
        await library.loadAllKnowledge(preservingPhase: true)
        guard case .failed = library.allKnowledgePhase else {
            Issue.record("the outage refresh must surface the failure")
            return
        }
        #expect(!library.allKnowledge.isEmpty, "the stale corpus stays visible under the failure banner")

        let failedPhase = library.allKnowledgePhase  // .failed with the real message
        var phasesAtCall: [LibraryModel.AllKnowledgePhase] = []
        service.onKnowledgeCall = { phasesAtCall.append(library.allKnowledgePhase) }
        await library.loadAllKnowledge(preservingPhase: true)

        #expect(phasesAtCall == [failedPhase],
                "the in-place heal never flips the loading skeleton over the stale corpus")
        #expect(library.allKnowledgePhase == .populated)
    }

    /// FR-18 follow-up (FIX 6): Start/Stop switches the effective endpoint
    /// while AppModel is already `.connected`, so there is no state
    /// transition for ContentView's reconnect resync to observe. The
    /// launcher callbacks must call an explicit resync that re-probes and
    /// drives the same graph/library refresh machinery anyway.
    @Test func endpointChangeResyncsGraphAndLibraryEvenWhenStateStaysConnected() async throws {
        let service = OutageStubService()
        let suite = "aglog-endpoint-resync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.endpoint-resync.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let model = AppModel(config: config) { _ in service }
        let library = LibraryModel(service: { service })
        let graph = GraphModel(service: { service })

        await model.probeOnce()
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        await library.setKnowledgeScope(.allProjects)
        await graph.load()
        #expect(model.state == .connected)

        var graphSurfaceRefreshes = 0
        var libraryResyncs = 0
        var graphCalls = 0
        var projectCalls = 0
        var timelineCalls = 0
        var knowledgeCalls = 0
        service.onGraphCall = { graphCalls += 1 }
        service.onProjectsCall = { projectCalls += 1 }
        service.onTimelineCall = { timelineCalls += 1 }
        service.onKnowledgeCall = { knowledgeCalls += 1 }

        model.resyncGraphSurface = {
            graphSurfaceRefreshes += 1
            await graph.refreshInPlace(source: "endpoint-change")
        }
        model.resyncLibrarySurfaces = {
            libraryResyncs += 1
            await library.loadProjects()
            if library.hasSelectedProject {
                await library.loadTimeline(preservingPhase: true)
            }
            if library.knowledgeScope == .allProjects {
                await library.loadAllKnowledge(preservingPhase: true)
            }
        }

        // Reachable -> reachable: the runtime endpoint shadows a different
        // server while the persisted Base URL remains reachable.
        config.runtimeEndpoint = URL(string: "http://127.0.0.1:54329")
        #expect(model.state == .connected, "the endpoint switch itself must not fake a state transition")

        await model.resyncAfterEndpointChange()

        #expect(model.state == .connected)
        #expect(graphSurfaceRefreshes == 1)
        #expect(libraryResyncs == 1)
        #expect(model.graphNodeCount != nil, "the graph summary refreshes through the rebuilt client")
        #expect(graphCalls >= 1)
        #expect(projectCalls >= 1)
        #expect(timelineCalls >= 1)
        #expect(knowledgeCalls >= 1)
    }

    /// FR-18 follow-up (F6 double-resync): when the launcher's probe is what
    /// transitions AppModel into `.connected`, ContentView's state-change
    /// resync owns the graph/library surfaces. The endpoint resync must only
    /// refresh the graph summary itself and must NOT also fire the surface
    /// closures (that would duplicate every fetch).
    @Test func endpointChangeProbeTransitionToConnectedLeavesSurfaceResyncToContentView() async throws {
        let service = OutageStubService()
        let suite = "aglog-endpoint-resync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.endpoint-resync.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let model = AppModel(config: config) { _ in service }

        // Pre-probe: disconnected (the configured server is unreachable).
        service.nextMetaError = URLError(.cannotConnectToHost)
        await model.probeOnce()
        #expect(model.state == .disconnected)

        // Launcher Start: runtime endpoint shadows the configured URL; the
        // probe inside resyncAfterEndpointChange is the transition to
        // `.connected`.
        config.runtimeEndpoint = URL(string: "http://127.0.0.1:54329")
        var graphCalls = 0
        var graphSurfaceRefreshes = 0
        var libraryResyncs = 0
        service.onGraphCall = { graphCalls += 1 }
        model.resyncGraphSurface = { graphSurfaceRefreshes += 1 }
        model.resyncLibrarySurfaces = { libraryResyncs += 1 }

        await model.resyncAfterEndpointChange()

        #expect(model.state == .connected)
        #expect(graphCalls == 1, "refreshGraphSummary must still run through the rebuilt client")
        #expect(model.graphNodeCount != nil)
        #expect(graphSurfaceRefreshes == 0,
                "the probe caused the connected transition; ContentView owns the surface resync")
        #expect(libraryResyncs == 0,
                "the probe caused the connected transition; ContentView owns the surface resync")
    }

    /// FR-18 follow-up (F6): Stop can restore a configured endpoint that is
    /// itself unreachable. The post-probe `.connected` guard must suppress
    /// every resync load in that case.
    @Test func endpointChangeProbeToDisconnectedIssuesNoResyncLoads() async throws {
        let service = OutageStubService()
        let suite = "aglog-endpoint-resync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.endpoint-resync.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let model = AppModel(config: config) { _ in service }

        // Pre-probe: connected through a runtime endpoint.
        await model.probeOnce()
        #expect(model.state == .connected)
        config.runtimeEndpoint = URL(string: "http://127.0.0.1:54329")
        #expect(model.state == .connected)

        var graphCalls = 0
        var graphSurfaceRefreshes = 0
        var libraryResyncs = 0
        service.onGraphCall = { graphCalls += 1 }
        model.resyncGraphSurface = { graphSurfaceRefreshes += 1 }
        model.resyncLibrarySurfaces = { libraryResyncs += 1 }

        // Stop restores the configured endpoint, which is unreachable.
        service.nextMetaError = URLError(.cannotConnectToHost)
        config.runtimeEndpoint = nil
        await model.resyncAfterEndpointChange()

        #expect(model.state == .disconnected)
        #expect(graphCalls == 0, "no graph summary load after a failed probe")
        #expect(graphSurfaceRefreshes == 0)
        #expect(libraryResyncs == 0)
    }
}
