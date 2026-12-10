import Testing
import Foundation
@testable import Aglog

/// Inspector tests (FR-2 + FR-21): reference extraction/resolution, the unbounded
/// drill-down stack, telemetry placement, and the verbatim raw-JSON export.
/// All against a stub `AglogServicing` (spec §6.5) — no server, no view layer.
@MainActor
@Suite("Inspector (drill-down, references, FR-21 telemetry, raw export)")
struct InspectorTests {
    // MARK: - Stub service

    /// Serves a minimal document for ANY requested id (raw bytes recorded) —
    /// drill-down must be unbounded, so the stub must be too.
    @MainActor
    final class StubDocService: AglogServicing {
        private(set) var requestedIDs: [String] = []
        var failure: Error?

        func rawDocument(id: String, ref: String?) async throws -> Data {
            requestedIDs.append(id)
            if let failure { throw failure }
            return Data("""
            {"@id": "\(id)", "@type": "Concept", "label": "\(id)"}
            """.utf8)
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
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

    private func makeModel(service: StubDocService) -> InspectorModel {
        InspectorModel(service: { service })
    }

    // MARK: - Reference extraction (from the vendored fixtures)

    @Test func activityReferencesCoverSessionMentionsActors() throws {
        // a1 from the vendored timeline fixture: session + mentions + actors.
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        let activity = try #require(timeline.activities.first { $0.id == "Activity/a1" })

        let references = DocumentReferences.references(in: activity)
        let byField = Dictionary(grouping: references, by: \.field)

        #expect(byField["Session"]?.map(\.target) == ["Session/s1"])
        #expect(byField["Mentions"]?.map(\.target) == ["Concept/sacct"])
        #expect(byField["Actors"]?.map(\.target) == ["Actor/jamie/hermes"])
        // No empty sections for fields the document doesn't carry.
        #expect(byField["Produced"] == nil)
        #expect(byField["Supersedes"] == nil)
    }

    @Test func sessionReferencesCoverActorProjectRepositoryButNotTelemetryParent() throws {
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        // s2 has a parent session; parent is FR-21 telemetry (inspector-only), so
        // it must NOT appear in the generic references section.
        let session = try #require(timeline.sessions.first { $0.id == "Session/s2" })

        let references = DocumentReferences.references(in: session)
        let byField = Dictionary(grouping: references, by: \.field)

        #expect(byField["Actor"]?.map(\.target) == ["Actor/jamie/hermes"])
        #expect(byField["Project"]?.map(\.target) == ["Project/xdmod"])
        #expect(byField["Parent"] == nil) // owned by the telemetry section
    }

    // MARK: - FR-21 telemetry placement

    private func sessionWithTelemetry() throws -> AglogDocument {
        try JSONDecoder().decode(AglogDocument.self, from: Data(#"""
        {
          "@id": "Session/s9",
          "@type": "Session",
          "actor": "Actor/hermes",
          "model": "gpt-5.3",
          "provider": "parcc",
          "parent": "Session/s1"
        }
        """#.utf8))
    }

    private func artifactWithTelemetry() throws -> AglogDocument {
        try JSONDecoder().decode(AglogDocument.self, from: Data(#"""
        {
          "@id": "Artifact/report-csv",
          "@type": "Artifact",
          "path": "/tmp/report.csv",
          "kind": "data",
          "commit": "0198ab",
          "repository": "Repository/aglog"
        }
        """#.utf8))
    }

    @Test func telemetryFieldsRenderPerDocumentType() throws {
        let session = try sessionWithTelemetry()
        let telemetry = ResearchTelemetry.fields(for: session)
        #expect(telemetry.map(\.key) == ["model", "provider", "parent"])
        #expect(telemetry[0].value == "gpt-5.3")
        #expect(telemetry[1].value == "parcc")
        #expect(telemetry[2].referenceTarget == "Session/s1") // clickable

        let activity = try #require(
            Fixtures.decode(Timeline.self, from: "timeline.json").activities.first { $0.id == "Activity/a1" }
        )
        let activityTelemetry = ResearchTelemetry.fields(for: activity)
        #expect(activityTelemetry.map(\.key) == ["outcome"])
        #expect(activityTelemetry[0].value == "ok")
        #expect(activityTelemetry[0].referenceTarget == nil) // scalar, not a ref

        let artifact = try artifactWithTelemetry()
        let artifactTelemetry = ResearchTelemetry.fields(for: artifact)
        #expect(artifactTelemetry.map(\.key) == ["commit", "path", "repository"])
        #expect(artifactTelemetry[2].referenceTarget == "Repository/aglog") // clickable

        // Non-telemetry types carry nothing.
        let concept = try Fixtures.decode(AglogDocument.self, from: "doc.json")
        #expect(ResearchTelemetry.fields(for: concept).isEmpty)
    }

    @Test func telemetryIsAbsentFromGenericSectionsAndTheGraphWire() throws {
        let session = try sessionWithTelemetry()

        // Generic fields section: no telemetry scalars.
        let genericKeys = Set(DocumentFields.fields(in: session).map(\.key))
        #expect(!genericKeys.contains("model"))
        #expect(!genericKeys.contains("provider"))
        #expect(genericKeys.isDisjoint(with: ResearchTelemetry.scalarKeys))

        // Generic references section: the telemetry-owned parent ref is excluded.
        let referenceFields = Set(DocumentReferences.references(in: session).map(\.field))
        #expect(!referenceFields.contains("Parent"))

        // The default graph view physically cannot render telemetry: /graph
        // nodes carry only the display/derivation shape (spec §3.2) — the
        // base id/type/label, the Actor tenancy/identity/harness fields
        // (migrations 006/008), and, since migration 008, the shared-model
        // node payloads (Provider endpoint/kind, Model provider, ModelUsage
        // model/session/at/activity/reasoning_level). Every key on the wire
        // is within that known additive universe — asserted against the
        // raw fixture bytes.
        let graphData = try Fixtures.data("graph.json")
        let wire = try #require(
            try JSONSerialization.jsonObject(with: graphData) as? [String: Any]
        )
        let nodes = try #require(wire["nodes"] as? [[String: Any]])
        let knownKeys: Set<String> = [
            "id", "type", "label",
            "identities", "operated_by", "instance_of",
            "kind", "summary", "at", "session",
            "endpoint", "provider", "model", "activity", "reasoning_level",
        ]
        #expect(nodes.allSatisfy { Set($0.keys).isSubset(of: knownKeys) })
        // Legacy Session telemetry (Session.model/provider strings) still
        // projects NOWHERE: no Session-typed node carries them — the 008
        // model fields ride the ModelUsage/Model nodes instead.
        #expect(nodes.filter { $0["type"] as? String == "Session" }.allSatisfy {
            Set($0.keys).isDisjoint(with: ["model", "provider"])
        })
        // The exercised Actor fields: the corpus agent carries its identity
        // handles, its operated_by owner, and its AgentHarness identity.
        let agent = nodes.first { $0["id"] as? String == "Actor/jamie/hermes" }
        #expect(agent?["identities"] != nil)
        #expect(agent?["operated_by"] as? String == "Actor/jamie")
        #expect(agent?["instance_of"] as? String == "AgentHarness/hermes")
        // The 008 materialization: ModelUsage nodes carry the used model and
        // session; Model nodes carry their provider.
        let usage = nodes.first { $0["type"] as? String == "ModelUsage" }
        #expect(usage?["model"] as? String == "Model/openai/gpt-4")
        #expect(usage?["session"] as? String != nil)
        let model = nodes.first { $0["type"] as? String == "Model" }
        #expect(model?["provider"] as? String == "Provider/openai")
    }

    // MARK: - Drill-down stack (FR-2, unbounded)

    @Test func openResetsTheStackAndDrillingIsUnboundedAndNavigable() async throws {
        let service = StubDocService()
        let model = makeModel(service: service)

        #expect(model.phase == .nothingSelected)

        await model.open("Concept/root")
        #expect(model.phase == .populated)
        #expect(model.stack.count == 1)
        #expect(model.current?.id == "Concept/root")
        #expect(!model.canGoBack)

        // Ten levels of drill-down: unbounded (FR-2), each pushing one entry.
        for depth in 1...10 {
            await model.drill(to: "Concept/level-\(depth)")
        }
        #expect(model.stack.count == 11)
        #expect(model.breadcrumb.first == "Concept/root")
        #expect(model.breadcrumb.last == "Concept/level-10")

        // Back = pop one; breadcrumb = pop to index.
        model.pop()
        #expect(model.breadcrumb.last == "Concept/level-9")
        model.pop(to: 0)
        #expect(model.stack.count == 1)
        #expect(model.breadcrumb == ["Concept/root"])

        // Selecting a new root replaces the whole stack.
        await model.open("Concept/other")
        #expect(model.stack.count == 1)
        #expect(model.current?.id == "Concept/other")
    }

    @Test func sameRootSelectionPreservesDrillState() async throws {
        let service = StubDocService()
        let model = makeModel(service: service)

        await model.open("Concept/root")
        await model.drill(to: "Concept/deeper")
        #expect(model.stack.count == 2)

        // Re-presenting the inspector pane re-runs `open()` with the same root
        // (view remount): the drill-down state must survive (FR-17).
        await model.open("Concept/root")
        #expect(model.stack.count == 2)
        #expect(model.breadcrumb == ["Concept/root", "Concept/deeper"])

        // A different root selection replaces the stack.
        await model.open("Concept/other")
        #expect(model.stack.count == 1)
        #expect(model.current?.id == "Concept/other")
    }

    @Test func everyExtractedReferenceResolvesToAFetchableID() async throws {
        func drillOnce(_ target: String) async {
            let service = StubDocService()
            let model = makeModel(service: service)
            await model.drill(to: target)
            #expect(model.phase == .populated)
            #expect(model.current?.id == target)
            #expect(service.requestedIDs == [target])
        }

        // Reference resolution: each clickable ref must be an id the /doc endpoint
        // accepts — proven by drilling through a stub that serves any id.
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        let activity = try #require(timeline.activities.first { $0.id == "Activity/a1" })
        let references = DocumentReferences.references(in: activity)
        #expect(!references.isEmpty)

        for reference in references {
            // Shape check: a well-formed aglog id ("<Type>/<name>").
            #expect(reference.target.contains("/"))
            // Fetch check: the model can drill to it (stub serves any id).
            await drillOnce(reference.target)
        }
    }

    @Test func rawExportShipsTheVerbatimDocBytes() async throws {
        let service = StubDocService()
        let model = makeModel(service: service)

        await model.open("Concept/sacct")
        let entry = try #require(model.current)

        // FR-21: the export payload is the raw /doc bytes, verbatim.
        #expect(service.requestedIDs == ["Concept/sacct"])
        #expect(entry.rawJSON == Data("""
        {"@id": "Concept/sacct", "@type": "Concept", "label": "Concept/sacct"}
        """.utf8))
        // The typed decode of the same bytes agrees.
        #expect(entry.document.type == "Concept")
    }

    // MARK: - Failure handling

    @Test func fetchFailureKeepsTheStackAndRetryRecovers() async throws {
        let service = StubDocService()
        let model = makeModel(service: service)

        await model.open("Concept/root")
        #expect(model.stack.count == 1)

        // A failing drill-down (e.g. 404 on a dangling reference) keeps the
        // current document; the failed id is retried.
        service.failure = AglogAPIError(
            code: .notFound, message: "Activity/missing not found", httpStatusCode: 404
        )
        await model.drill(to: "Activity/missing")
        guard case .failed(let message) = model.phase else {
            Issue.record("expected .failed phase, got \(model.phase)")
            return
        }
        #expect(message.contains("Activity/missing not found")) // verbatim (§3.1)
        #expect(model.stack.count == 1) // previous document preserved

        service.failure = nil
        await model.retry()
        #expect(model.phase == .populated)
        #expect(model.stack.count == 2)
        #expect(model.current?.id == "Activity/missing")
    }
}
