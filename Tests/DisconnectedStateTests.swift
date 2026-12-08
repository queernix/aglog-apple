import Testing
import Foundation
@testable import Aglog

/// M2.5a disconnected-state pass (live-user retest): the state matrix must
/// RECOVER — a probe/fetch that succeeds after failures clears every error
/// surface and resumes the populated state without a relaunch. The app
/// re-probes on a backoff timer (FR-17); these tests drive the exact state
/// transitions that timer produces.
@MainActor
@Suite("Disconnected-state recovery (state matrix)")
struct DisconnectedStateTests {
    /// A service whose first `meta()`/`graph()` calls fail, then succeed —
    /// the "server came back" sequence. `failuresBeforeSuccess` set to a huge
    /// number models a server that stays down.
    @MainActor
    final class RecoveringService: AglogServicing {
        var failuresBeforeSuccess = 1
        private(set) var metaAttempts = 0
        private(set) var graphAttempts = 0

        func meta() async throws -> Meta {
            metaAttempts += 1
            if metaAttempts <= failuresBeforeSuccess {
                throw AglogAPIError(code: .unauthorized, message: "missing or invalid bearer token", httpStatusCode: 401)
            }
            return try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            graphAttempts += 1
            if graphAttempts <= failuresBeforeSuccess {
                throw AglogAPIError(code: .unauthorized, message: "missing or invalid bearer token", httpStatusCode: 401)
            }
            return try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
        }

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
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    // MARK: - GraphModel: failed → retry → populated

    @Test func retryAfterFailureRecoversToPopulatedWithoutRelaunch() async throws {
        let service = RecoveringService()
        let model = GraphModel(service: { service })
        await model.load()

        // First fetch failed: the model shows exactly the state whose UI is the
        // single full-screen error surface (payload nil + failed phase).
        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed after a failed fetch, got \(model.phase)")
            return
        }
        #expect(message.contains("missing or invalid bearer token"))
        #expect(model.payload == nil, "nothing fetched — the full-screen error state carries the message")

        // The backoff timer's equivalent: a retry once the server answers.
        await model.retry()

        // Every error surface cleared; the populated state resumed.
        #expect(model.phase == .populated, "recovered without relaunch")
        if case .failed = model.phase { Issue.record("failed phase persisted after recovery") }
        #expect(model.displayNodes.count == 14)
        #expect(model.displayLinks.count == 24)
    }

    @Test func persistentFailureStaysInTheFailedState() async throws {
        let service = RecoveringService()
        service.failuresBeforeSuccess = .max
        let model = GraphModel(service: { service })
        await model.load()
        guard case .failed = model.phase else {
            Issue.record("expected .failed after a failed fetch")
            return
        }
        // Still down: retry keeps the failed state (no fake recovery, no crash).
        await model.retry()
        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed while still failing")
            return
        }
        #expect(model.payload == nil)
        #expect(message.contains("missing or invalid bearer token"))
    }

    // MARK: - AppModel: disconnected → probe → connected

    @Test func probeAfterFailureRecoversToConnectedWithoutRelaunch() async throws {
        let service = RecoveringService()
        let model = AppModel(config: AppConfig(), clientFactory: { _ in service })

        // First probe fails (the backoff loop's first iteration).
        await model.probeOnce()
        #expect(model.state == .disconnected)
        #expect(model.lastError != nil)
        #expect(model.meta == nil)

        // The backoff timer's next probe succeeds.
        await model.probeOnce()
        #expect(model.state == .connected, "recovered without relaunch")
        #expect(model.lastError == nil, "the error surface clears on recovery")
        #expect(model.meta != nil)
    }
}
