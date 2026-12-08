import Testing
import Foundation
@testable import Aglog

/// M2.12 (plan Step 2f): the PINNED-MODE fetch seams. The invariant: EVERY
/// document-backed read carries the pinned ref while a revision is pinned,
/// and none does in live mode — enforced by construction (the models read
/// the ref at fetch time through the injected provider), asserted here by
/// driving the real fetch paths against a recording service. Plus the
/// /cluster live-only gate (Semantic grouping refuses while pinned) and
/// HistoryModel's list/pin state machine.
@MainActor
@Suite("M2.12 history + pinned-mode seams")
struct HistoryModelTests {
    // MARK: - The recording service (every call's ref is asserted)

    @MainActor
    final class RefRecordingService: AglogServicing {
        struct Call { let method: String; let ref: String?; let id: String? }

        var calls: [Call] = []
        var revisionsList: [RevisionInfo] = []
        var revisionsLimits: [Int?] = []
        /// Executed at the moment of each graph call — the caller records
        /// the model's phase here (the in-place refresh's no-skeleton proof).
        var onGraphCall: (() -> Void)?
        /// Same hook for the timeline read (the LibraryModel seam test).
        var onTimelineCall: (() -> Void)?
        /// When set, this id 404s (used by the inspector stack refresh test).
        var missingIDAtPinnedRef: String?
        private var pinnedBox: () -> String?

        init(pinnedBox: @escaping () -> String? = { nil }) {
            self.pinnedBox = pinnedBox
        }

        private var isPinned: Bool { pinnedBox() != nil }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] {
            revisionsLimits.append(limit)
            // Honor the window like the server does (default 50, clamp 500)
            // so the Load More pagination logic is testable end to end.
            return Array(revisionsList.prefix(limit ?? HistoryModel.initialLimit))
        }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            calls.append(Call(method: "graph", ref: ref, id: nil))
            onGraphCall?()
            return try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            calls.append(Call(method: "doc", ref: ref, id: id))
            if isPinned, id == missingIDAtPinnedRef {
                throw AglogAPIError(code: .notFound, message: "\(id) not found", httpStatusCode: 404)
            }
            return Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
        }

        func projects(ref: String?) async throws -> [ProjectSummary] {
            calls.append(Call(method: "projects", ref: ref, id: nil))
            return try Fixtures.decode([ProjectSummary].self, from: "projects.json")
        }

        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            calls.append(Call(method: "timeline", ref: ref, id: nil))
            onTimelineCall?()
            return try Fixtures.decode(Timeline.self, from: "timeline.json")
        }

        func workstream(project: String, days: Int?, ref: String?) async throws -> Data {
            calls.append(Call(method: "workstream", ref: ref, id: nil))
            return try Fixtures.data("workstream.md")
        }

        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            calls.append(Call(method: "review", ref: ref, id: nil))
            return try Fixtures.decode(ReviewReport.self, from: "review.json")
        }

        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            calls.append(Call(method: "cluster", ref: nil, id: nil))
            return try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
        }
    }

    /// The mutable pin the models read (what HistoryModel.pinnedRef is in
    /// the app wiring).
    @MainActor
    final class PinnedBox {
        var ref: String?
    }

    private func fixtureRevisions(count: Int) -> [RevisionInfo] {
        (0..<count).map { index in
            RevisionInfo(
                id: "rev\(index)0000000000000000000000000000",
                timestamp: "2026-12-0\(index % 9 + 1)T12:00:00Z",
                author: "hermes",
                message: "commit \(index)"
            )
        }
    }

    // MARK: - GraphModel: every read carries the ref in pinned mode

    @Test func graphModelLiveFetchCarriesNoRefAndPinnedFetchCarriesIt() async {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let model = GraphModel(service: { service }, revisionRef: { box.ref })

        // LIVE: no ref on the wire.
        await model.load()
        #expect(service.calls.map(\.method) == ["graph"])
        #expect(service.calls[0].ref == nil, "live mode reads at head (no ref parameter)")

        // PINNED: the same fetch path carries the ref.
        box.ref = "rev-pinned-0000000000000000000000000"
        await model.refreshInPlace(source: "history")
        #expect(service.calls.count == 2)
        #expect(service.calls[1].ref == "rev-pinned-0000000000000000000000000",
                "pinned mode pins the graph read to the commit")

        // Quick-look / copy-JSON doc reads carry the pin too. (The quick-look
        // fetch runs in a spawned model task — yield until it lands.)
        model.presentQuickLook(for: "Concept/sacct")
        for _ in 0..<50 where service.calls.last?.method != "doc" {
            await Task.yield()
        }
        #expect(service.calls.last?.method == "doc")
        #expect(service.calls.last?.ref == "rev-pinned-0000000000000000000000000")
    }

    @Test func graphModelRefreshInPlacePreservesPhaseAndNeverTouchesTheViewport() async {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let model = GraphModel(service: { service }, revisionRef: { box.ref })
        model.canvasSize = CGSize(width: 800, height: 600)

        // The phase at each graph call: the load flips to .loading first;
        // the in-place refresh must NOT (no skeleton flash over live data).
        var phasesAtCall: [GraphModel.Phase] = []
        service.onGraphCall = { phasesAtCall.append(model.phase) }

        await model.load()
        #expect(model.phase == .populated)
        #expect(phasesAtCall == [.loading])

        // The user's viewport: panned and zoomed somewhere deliberate.
        model.viewport = model.viewport.zoomed(by: 1.7, around: CGPoint(x: 100, y: 90))
        model.viewport = model.viewport.panned(by: CGSize(width: 120, height: -80), rubberBanding: model.contentBounds, in: CGSize(width: 800, height: 600))
        let before = model.viewport

        await model.refreshInPlace(source: "live-refresh")
        #expect(phasesAtCall == [.loading, .populated],
                "the refresh fetch runs OVER the live picture — no loading skeleton")
        #expect(model.viewport == before,
                "the fill-view invariant: NO auto-fit on refresh — the viewport value is untouched")
        #expect(model.phase == .populated)
        #expect(model.payload != nil)
    }

    // MARK: - GraphModel: Semantic grouping is live-only (/cluster gate)

    @Test func semanticGroupingRefusesWhilePinnedWithoutCallingCluster() async {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let model = GraphModel(service: { service }, revisionRef: { box.ref })
        model.canvasSize = CGSize(width: 800, height: 600)
        await model.load()

        box.ref = "rev-pinned-0000000000000000000000000"
        await model.setGrouping(.semantic)
        #expect(model.aggregation.mode == .none, "the mode is refused, not entered")
        #expect(service.calls.contains { $0.method == "cluster" } == false,
                "the client must not attempt /cluster at a ref — the endpoint is live-only (spec §3.2)")
        #expect(model.groupingError != nil, "the refusal surfaces as the inline notice")
        #expect(model.groupingError?.contains("viewing history") == true)

        // The pinned refusal is a notice, not a retryable failure: retry
        // must not fetch HEAD assignments for a pinned graph either.
        await model.retrySemanticGrouping()
        #expect(service.calls.contains { $0.method == "cluster" } == false,
                "retry is a no-op while pinned")
        #expect(model.aggregation.mode == .none)

        // Picking another mode clears the notice (the user moved on).
        await model.setGrouping(.project)
        #expect(model.groupingError == nil)
        #expect(model.aggregation.mode == .project)
    }

    @Test func semanticGroupingWorksLiveAndExitsHonestlyWhenAPinLands() async {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let model = GraphModel(service: { service }, revisionRef: { box.ref })
        model.canvasSize = CGSize(width: 800, height: 600)
        await model.load()

        // LIVE: semantic mode enters through the real /cluster call.
        await model.setGrouping(.semantic)
        #expect(model.aggregation.mode == .semantic)
        #expect(service.calls.contains { $0.method == "cluster" })
        #expect(model.groupingError == nil)

        // A pin landing while semantic is active: the refresh exits the
        // mode with the notice instead of clustering the pinned graph with
        // HEAD assignments (the only honest answer).
        box.ref = "rev-pinned-0000000000000000000000000"
        await model.refreshInPlace(source: "history")
        #expect(model.aggregation.mode == .none,
                "semantic mode exits when a revision is pinned")
        #expect(model.groupingError?.contains("viewing history") == true)
    }

    // MARK: - LibraryModel: projects / timeline / workstream / doc seams

    @Test func libraryModelCarriesThePinOnEveryDocumentBackedRead() async throws {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let library = LibraryModel(service: { service }, revisionRef: { box.ref })

        // LIVE: no ref anywhere.
        await library.loadProjects()
        await library.selectProject("Project/xdmod")
        _ = try await library.document(id: "Concept/sacct")
        await library.exportWorkstream()
        #expect(service.calls.allSatisfy { $0.ref == nil },
                "live mode reads at head — no read carries a ref")

        // PINNED: every read carries it.
        let ref = "rev-pinned-0000000000000000000000000"
        box.ref = ref
        await library.loadProjects(preservingPhase: true)
        await library.loadTimeline(preservingPhase: true)
        _ = try await library.document(id: "Concept/sacct")
        await library.exportWorkstream()
        #expect(service.calls.count >= 8)
        // The PINNED window's calls: exactly the four reads after the flip,
        // every one carrying the pin.
        let pinnedCalls = service.calls.filter { $0.ref != nil }
        #expect(pinnedCalls.count == 4)
        #expect(pinnedCalls.map(\.method).sorted() == ["doc", "projects", "timeline", "workstream"])
        #expect(pinnedCalls.allSatisfy { $0.ref == ref },
                "projects, timeline, the doc seam, AND the workstream export (a legitimate historical export) all read at the pinned commit")
    }

    @Test func libraryModelInPlaceTimelineRefreshKeepsTheOldPayloadVisible() async {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let library = LibraryModel(service: { service }, revisionRef: { box.ref })
        await library.loadProjects()

        var phasesAtCall: [LibraryModel.TimelinePhase] = []
        service.onTimelineCall = { phasesAtCall.append(library.timelinePhase) }

        // The initial (project-selected) load flips to .loading first.
        await library.selectProject("Project/xdmod")
        #expect(library.timelinePhase == .populated)
        #expect(phasesAtCall == [.loading])

        // The in-place refresh fetches OVER the visible payload — the
        // skeleton never shows.
        await library.loadTimeline(preservingPhase: true)
        #expect(phasesAtCall == [.loading, .populated],
                "the in-place refresh never flips to the loading skeleton")
        #expect(library.timelinePhase == .populated)
        #expect(library.timeline != nil)
    }

    // MARK: - InspectorModel: drill-down + stack refresh at the pin

    @Test func inspectorDrillCarriesThePinAndStackRefreshDropsDocsAbsentAtTheCommit() async throws {
        let box = PinnedBox()
        let service = RefRecordingService(pinnedBox: { box.ref })
        let inspector = InspectorModel(service: { service }, revisionRef: { box.ref })

        // LIVE: build a two-entry drill-down stack, no ref on the wire.
        await inspector.open("Concept/sacct")
        await inspector.drill(to: "Activity/a1")
        #expect(inspector.breadcrumb == ["Concept/sacct", "Activity/a1"])
        #expect(service.calls.prefix(2).allSatisfy { $0.ref == nil })

        // PIN: the stack refresh re-resolves at the commit; an entry that
        // does not exist there (created later) drops out honestly.
        let ref = "rev-pinned-0000000000000000000000000"
        box.ref = ref
        service.missingIDAtPinnedRef = "Activity/a1"
        await inspector.refreshStack()
        #expect(inspector.breadcrumb == ["Concept/sacct"],
                "entries absent at the pinned commit drop; the stack shape otherwise survives")
        let refreshCalls = service.calls.filter { $0.method == "doc" }.suffix(2)
        #expect(refreshCalls.allSatisfy { $0.ref == ref })

        // New drill-downs at the pin carry the ref.
        await inspector.drill(to: "Activity/a2")
        #expect(service.calls.last?.ref == ref)
    }

    // MARK: - HistoryModel: list, Load More, pin/unpin

    @Test func historyModelLoadsNewestFirstAndGrowsTheWindow() async {
        let service = RefRecordingService()
        service.revisionsList = fixtureRevisions(count: 50)
        let history = HistoryModel(service: { service })

        #expect(history.phase == .loading)
        await history.loadRevisions()
        #expect(history.phase == .populated)
        #expect(history.revisions.count == 50)
        #expect(service.revisionsLimits == [50], "the initial window is the server default limit")
        #expect(history.hasMore, "a full page means the history may extend beyond the window")

        await history.loadMoreRevisions()
        #expect(service.revisionsLimits == [50, 100], "Load More widens the window one page")
        #expect(history.loadedLimit == 100)
    }

    @Test func historyModelHasMoreEndsAtTheCapAndOnShortPages() async {
        let service = RefRecordingService()
        service.revisionsList = fixtureRevisions(count: 30) // shorter than the page
        let history = HistoryModel(service: { service })
        await history.loadRevisions()
        #expect(!history.hasMore, "a short page is the end of the history")

        // The window caps at the server's 500 clamp: paging through a long
        // history stops offering Load More exactly at the cap.
        let long = RefRecordingService()
        long.revisionsList = fixtureRevisions(count: 600)
        let paged = HistoryModel(service: { long })
        await paged.loadRevisions()
        var pages = 1
        while paged.hasMore, pages < 20 {
            await paged.loadMoreRevisions()
            pages += 1
        }
        #expect(paged.loadedLimit == HistoryModel.maximumLimit)
        #expect(!paged.hasMore, "the window caps at the server's 500 clamp")
        #expect(paged.revisions.count == 500, "the server clamps the response at 500")
    }

    @Test func pinSetsTheRefAndReturnToLatestClearsIt() {
        let service = RefRecordingService()
        let history = HistoryModel(service: { service })
        #expect(!history.isPinned)
        #expect(history.pinnedRef == nil)
        #expect(history.pinnedBannerText == nil, "live mode shows no history banner")

        let revision = fixtureRevisions(count: 1)[0]
        history.pin(revision)
        #expect(history.isPinned)
        #expect(history.pinnedRef == revision.id)
        #expect(history.pinnedBannerText == HistoryBanner.pinnedText(for: revision))
        #expect(history.popoverPresented == false, "pinning dismisses the popover")

        // Re-pinning the same revision is a no-op; a different one switches.
        history.pin(revision)
        #expect(history.pinnedRef == revision.id)
        let other = fixtureRevisions(count: 2)[1]
        history.pin(other)
        #expect(history.pinnedRef == other.id)

        // Return to Latest — the ONE unpin path; a second call is a no-op.
        history.returnToLatest()
        #expect(!history.isPinned)
        #expect(history.pinnedRef == nil)
        history.returnToLatest()
        #expect(!history.isPinned)
    }

    @Test func revisionsFailureSurfacesWithRetry() async {
        struct FailingService: AglogServicing {
            func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
            func revisions(limit: Int?) async throws -> [RevisionInfo] {
                throw AglogAPIError(code: .serverError, message: "log unavailable", httpStatusCode: 500)
            }
            func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { GraphPayload(nodes: [], links: []) }
            func document(id: String, ref: String?) async throws -> AglogDocument {
                try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
            }
            func rawDocument(id: String, ref: String?) async throws -> Data { Data() }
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
            func link(_ request: LinkRequest) async throws -> LinkResponse { LinkResponse(result: .linked) }
        }
        let history = HistoryModel(service: { FailingService() })
        await history.loadRevisions()
        guard case .failed(let message) = history.phase else {
            Issue.record("expected a failed revisions phase")
            return
        }
        #expect(message.contains("log unavailable"))
    }
}
