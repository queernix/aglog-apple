import Testing
import Foundation
@testable import Aglog

/// Type-aware inspector presentation (T2/T3). The fixtures mirror the real
/// `/doc` and `/graph` shapes: raw aglog field names, cross-references carried
/// by graph links, Actor identity handles, and Project NameEntry values.
@Suite("DocumentPresentation (type-aware inspector/panel)")
struct DocumentPresentationTests {
    // MARK: - Embedded wire fixtures

    private static let graphJSON = #"""
    {
      "nodes": [
        {"id":"Actor/hermes","type":"Actor","label":"hermes","identities":[{"handle":"glm","context":"model"}],"operated_by":"Actor/jamie"},
        {"id":"Actor/jamie","type":"Actor","label":"jamie"},
        {"id":"Actor/agent","type":"Actor","label":"agent"},
        {"id":"Project/xdmod","type":"Project","label":"xdmod"},
        {"id":"Project/other","type":"Project","label":"other"},
        {"id":"Session/s1","type":"Session","label":"session one"},
        {"id":"Session/s2","type":"Session","label":"session two"},
        {"id":"Activity/a1","type":"Activity","label":"fix: fixed parser regex","kind":"fix","at":"2026-11-29T10:00:00Z","summary":"fixed parser regex","session":"Session/s1"},
        {"id":"Activity/a2","type":"Activity","label":"implement: built csv export","kind":"implement","at":"2026-11-29T11:00:00Z","summary":"built csv export","session":"Session/s1"},
        {"id":"Activity/a3","type":"Activity","label":"verify: checked other project","kind":"verify","at":"2026-11-29T12:00:00Z","summary":"checked other project","session":"Session/s2"},
        {"id":"Knowledge/k1","type":"Knowledge","label":"ElapsedRaw is seconds"},
        {"id":"Knowledge/k2","type":"Knowledge","label":"sacct Elapsed counts wall-clock seconds"},
        {"id":"Concept/sacct","type":"Concept","label":"sacct"},
        {"id":"Artifact/report-csv","type":"Artifact","label":"report.csv"},
        {"id":"Repository/aglog","type":"Repository","label":"aglog"}
      ],
      "links": [
        {"source":"Actor/hermes","target":"Actor/jamie","rel":"operated_by"},
        {"source":"Actor/agent","target":"Actor/hermes","rel":"operated_by"},
        {"source":"Session/s1","target":"Actor/hermes","rel":"actor"},
        {"source":"Session/s1","target":"Project/xdmod","rel":"project"},
        {"source":"Session/s1","target":"Repository/aglog","rel":"repository"},
        {"source":"Session/s2","target":"Actor/hermes","rel":"actor"},
        {"source":"Session/s2","target":"Project/other","rel":"project"},
        {"source":"Session/s2","target":"Session/s1","rel":"parent"},
        {"source":"Activity/a1","target":"Session/s1","rel":"session"},
        {"source":"Activity/a1","target":"Concept/sacct","rel":"mentions"},
        {"source":"Activity/a1","target":"Artifact/report-csv","rel":"mentions"},
        {"source":"Activity/a2","target":"Session/s1","rel":"session"},
        {"source":"Activity/a2","target":"Concept/sacct","rel":"mentions"},
        {"source":"Activity/a2","target":"Artifact/report-csv","rel":"produced"},
        {"source":"Activity/a2","target":"Activity/a1","rel":"part_of"},
        {"source":"Activity/a2","target":"Activity/a1","rel":"related_to"},
        {"source":"Activity/a3","target":"Session/s2","rel":"session"},
        {"source":"Activity/a3","target":"Concept/sacct","rel":"mentions"},
        {"source":"Knowledge/k1","target":"Activity/a1","rel":"discovered_in"},
        {"source":"Knowledge/k1","target":"Concept/sacct","rel":"about"},
        {"source":"Knowledge/k2","target":"Activity/a2","rel":"discovered_in"},
        {"source":"Knowledge/k2","target":"Concept/sacct","rel":"about"},
        {"source":"Knowledge/k2","target":"Knowledge/k1","rel":"supersedes"},
        {"source":"Project/xdmod","target":"Repository/aglog","rel":"repositories"},
        {"source":"Project/other","target":"Repository/aglog","rel":"repositories"},
        {"source":"Artifact/report-csv","target":"Repository/aglog","rel":"repository"}
      ]
    }
    """#

    private static let activityJSON = #"""
    {
      "@id":"Activity/a2","@type":"Activity","kind":"implement",
      "summary":"built csv export of usage",
      "detail":"first line\nsecond line with full detail",
      "outcome":"ok","at":"2026-11-29T11:00:00Z",
      "session":"Session/s1","actors":["Actor/hermes"],
      "mentions":["Concept/sacct","Artifact/report-csv"],
      "produced":["Artifact/report-csv"],
      "part_of":"Activity/a1","related_to":["Activity/a1"]
    }
    """#

    private static let knowledgeJSON = #"""
    {
      "@id":"Knowledge/k2","@type":"Knowledge",
      "statement":"sacct Elapsed counts wall-clock seconds",
      "detail":"multi-line\nknowledge detail",
      "about":["Concept/sacct"],"discovered_in":"Activity/a2",
      "supersedes":"Knowledge/k1","at":"2026-11-29T11:30:00Z"
    }
    """#

    private static let sessionJSON = #"""
    {
      "@id":"Session/s1","@type":"Session","summary":"debugging parser",
      "actor":"Actor/hermes","project":"Project/xdmod",
      "started_at":"2026-11-29T09:00:00Z","ended_at":"2026-11-29T12:00:00Z",
      "cwd":"/Users/dev/src/aglog","model":"glm-5.2","provider":"zai"
    }
    """#

    private static let artifactJSON = #"""
    {
      "@id":"Artifact/report-csv","@type":"Artifact",
      "path":"/Users/dev/src/aglog/reports/report.csv",
      "commit":"a1b2c3d4","repository":"Repository/aglog",
      "at":"2026-11-29T11:05:00Z"
    }
    """#

    private static let conceptJSON = #"""
    {"@id":"Concept/sacct","@type":"Concept","label":"sacct","description":"Slurm accounting"}
    """#

    private static let actorJSON = #"""
    {
      "@id":"Actor/hermes","@type":"Actor","name":"hermes","actor_type":"agent",
      "identities":[{"handle":"glm","context":"model"},{"handle":"hermes"}],
      "operated_by":"Actor/jamie"
    }
    """#

    private static let projectJSON = #"""
    {
      "@id":"Project/xdmod","@type":"Project","name":"xdmod",
      "names":[
        {"name":"XDMoD Usage Portal","valid_from":"2026-11-01T09:00:00Z","valid_to":"2026-11-20T09:00:00Z"},
        {"name":"xdmod-legacy","valid_to":"2026-11-01T09:00:00Z"}
      ],
      "repositories":["Repository/aglog"],"actors":["Actor/hermes"],
      "started_at":"2026-11-01T09:00:00Z"
    }
    """#

    private static let repositoryJSON = #"""
    {"@id":"Repository/aglog","@type":"Repository","name":"aglog"}
    """#

    // MARK: - Migration-008 wire fixtures (spec §3.2 graph projection)

    private static let telemetryGraphJSON = #"""
    {
      "nodes": [
        {"id":"Actor/kim","type":"Actor","label":"kim"},
        {"id":"Actor/kim/agent","type":"Actor","label":"agent","instance_of":"AgentHarness/hermes"},
        {"id":"Session/s9","type":"Session","label":"session nine"},
        {"id":"Activity/a9","type":"Activity","label":"run: eval pass","at":"2026-12-10T10:00:00Z","session":"Session/s9"},
        {"id":"Provider/acme","type":"Provider","label":"Acme","kind":"acme","endpoint":"https://acme.example.com/v1"},
        {"id":"Model/acme/ultra","type":"Model","label":"ultra","provider":"Provider/acme"},
        {"id":"ModelUsage/u1","type":"ModelUsage","label":"ultra","model":"Model/acme/ultra","session":"Session/s9","at":"2026-12-10T10:00:00Z","activity":"Activity/a9","reasoning_level":"ultra-high"},
        {"id":"ModelUsage/u2","type":"ModelUsage","label":"ultra","model":"Model/acme/ultra","session":"Session/s9","at":"2026-12-10T11:00:00Z"},
        {"id":"AgentHarness/hermes","type":"AgentHarness","label":"hermes"}
      ],
      "links": [
        {"source":"Model/acme/ultra","target":"Provider/acme","rel":"provider"},
        {"source":"ModelUsage/u1","target":"Model/acme/ultra","rel":"model"},
        {"source":"ModelUsage/u1","target":"Session/s9","rel":"session"},
        {"source":"ModelUsage/u1","target":"Activity/a9","rel":"activity"},
        {"source":"ModelUsage/u2","target":"Model/acme/ultra","rel":"model"},
        {"source":"ModelUsage/u2","target":"Session/s9","rel":"session"},
        {"source":"Activity/a9","target":"Session/s9","rel":"session"},
        {"source":"Actor/kim/agent","target":"AgentHarness/hermes","rel":"instance_of"},
        {"source":"Actor/kim/agent","target":"Actor/kim","rel":"operated_by"}
      ]
    }
    """#

    private static let providerJSON = #"""
    {"@id":"Provider/acme","@type":"Provider","name":"Acme","kind":"acme","endpoint":"https://acme.example.com/v1"}
    """#

    private static let modelJSON = #"""
    {"@id":"Model/acme/ultra","@type":"Model","name":"ultra","provider":"Provider/acme"}
    """#

    private static let modelUsageJSON = #"""
    {"@id":"ModelUsage/u1","@type":"ModelUsage","model":"Model/acme/ultra","session":"Session/s9",
     "activity":"Activity/a9","at":"2026-12-10T10:00:00Z","reasoning_level":"ultra-high"}
    """#

    private static let sessionLevelUsageJSON = #"""
    {"@id":"ModelUsage/u2","@type":"ModelUsage","model":"Model/acme/ultra","session":"Session/s9",
     "at":"2026-12-10T11:00:00Z"}
    """#

    private static let agentHarnessJSON = #"""
    {"@id":"AgentHarness/hermes","@type":"AgentHarness","name":"hermes"}
    """#

    private static let harnessedActorJSON = #"""
    {"@id":"Actor/kim/agent","@type":"Actor","name":"agent","actor_type":"agent",
     "instance_of":"AgentHarness/hermes","operated_by":"Actor/kim"}
    """#

    // MARK: - Helpers

    private func graph() throws -> GraphPayload {
        try JSONDecoder().decode(GraphPayload.self, from: Data(Self.graphJSON.utf8))
    }

    private func document(_ json: String) throws -> AglogDocument {
        try JSONDecoder().decode(AglogDocument.self, from: Data(json.utf8))
    }

    private func presentation(_ json: String, graph: GraphPayload? = nil) throws -> DocumentPresentation {
        DocumentPresentation.make(document: try document(json), graph: graph)
    }

    private func section(_ p: DocumentPresentation, _ id: String) throws -> DocumentPresentation.Section {
        try #require(p.section(id), "missing section \(id); have \(p.sections.map(\.id))")
    }

    private func references(_ p: DocumentPresentation) throws -> [DocumentPresentation.ReferenceGroup] {
        guard case .references(let groups) = try section(p, "\(p.nodeType?.rawValue.lowercased() ?? "unknown").references").content else {
            Issue.record("expected references content")
            return []
        }
        return groups
    }

    private func group(_ groups: [DocumentPresentation.ReferenceGroup], _ title: String) throws -> [DocumentPresentation.ReferenceItem] {
        try #require(groups.first { $0.title == title }, "missing group \(title); have \(groups.map(\.title))").references
    }

    // MARK: - Activity

    @Test func activityRendersBadgesSummaryMultilineDetailAndGroupedReferences() throws {
        let p = try presentation(Self.activityJSON, graph: try graph())
        #expect(p.nodeType == .activity)
        #expect(p.title == "built csv export of usage")

        #expect(p.sections.map(\.id) == [
            "activity.kind", "activity.summary", "activity.detail",
            "activity.outcome", "activity.details", "activity.references",
        ])
        guard case .badges(let kind) = try section(p, "activity.kind").content else { Issue.record("kind"); return }
        #expect(kind.map(\.value) == ["implement"])
        guard case .prose(let summary) = try section(p, "activity.summary").content else { Issue.record("summary"); return }
        #expect(summary.text == "built csv export of usage")
        #expect(summary.role == .headline)
        guard case .prose(let detail) = try section(p, "activity.detail").content else { Issue.record("detail"); return }
        #expect(detail.text.contains("\n"))
        #expect(detail.role == .body)
        guard case .badges(let outcome) = try section(p, "activity.outcome").content else { Issue.record("outcome"); return }
        #expect(outcome.map(\.value) == ["ok"])
        guard case .facts(let facts) = try section(p, "activity.details").content else { Issue.record("facts"); return }
        #expect(facts.first { $0.key == "at" }?.value == "2026-11-29T11:00:00Z")

        let groups = try references(p)
        #expect(try group(groups, "Session").map(\.targetID) == ["Session/s1"])
        #expect(try group(groups, "Project").map(\.targetID) == ["Project/xdmod"])
        #expect(try group(groups, "Actors").map(\.targetID) == ["Actor/hermes"])
        #expect(try group(groups, "Mentions (Concepts)").map(\.targetID) == ["Concept/sacct"])
        #expect(try group(groups, "Mentions (Artifacts)").map(\.targetID) == ["Artifact/report-csv"])
        #expect(try group(groups, "Produced artifacts").map(\.targetID) == ["Artifact/report-csv"])
        #expect(try group(groups, "Parent").map(\.targetID) == ["Activity/a1"])
        #expect(try group(groups, "Related to").map(\.targetID) == ["Activity/a1"])
        #expect(try group(groups, "Session").first?.label == "session one")
    }

    @Test func activityWithoutDetailOmitsDetailSection() throws {
        let json = #"""
        {"@id":"Activity/a1","@type":"Activity","kind":"fix","summary":"fixed parser regex","at":"2026-11-29T10:00:00Z","session":"Session/s1","actors":["Actor/hermes"],"mentions":["Concept/sacct"],"outcome":"ok"}
        """#
        let p = try presentation(json, graph: try graph())
        #expect(p.section("activity.detail") == nil)
        #expect(p.section("activity.summary") != nil)
    }

    // MARK: - Knowledge

    @Test func knowledgeRendersStatementDetailAboutDiscoveredAndSupersedesChain() throws {
        let p = try presentation(Self.knowledgeJSON, graph: try graph())
        #expect(p.sections.map(\.id) == [
            "knowledge.statement", "knowledge.detail", "knowledge.details", "knowledge.references",
        ])
        guard case .prose(let statement) = try section(p, "knowledge.statement").content else { Issue.record("statement"); return }
        #expect(statement.role == .prominent)
        let groups = try references(p)
        #expect(try group(groups, "About").map(\.targetID) == ["Concept/sacct"])
        #expect(try group(groups, "Discovered in").map(\.targetID) == ["Activity/a2"])
        #expect(try group(groups, "Supersedes").map(\.targetID) == ["Knowledge/k1"])
    }

    // MARK: - Session

    @Test func sessionRendersFactsAndChronologicalActivitiesFromGraphLinks() throws {
        let p = try presentation(Self.sessionJSON, graph: try graph())
        #expect(p.sections.map(\.id) == [
            "session.summary", "session.facts", "session.activities", "session.references",
        ])
        guard case .facts(let facts) = try section(p, "session.facts").content else { Issue.record("facts"); return }
        #expect(facts.first { $0.key == "cwd" }?.style == .monospaced)
        guard case .items(let activities) = try section(p, "session.activities").content else { Issue.record("activities"); return }
        #expect(activities.map(\.id) == ["Activity/a1", "Activity/a2"])
        #expect(activities.map(\.badge) == ["fix", "implement"])
        #expect(try section(p, "session.activities").count == 2)
        let groups = try references(p)
        #expect(try group(groups, "Actor").map(\.targetID) == ["Actor/hermes"])
        #expect(try group(groups, "Project").map(\.targetID) == ["Project/xdmod"])
        #expect(groups.first { $0.title == "Parent session" } == nil)
    }

    @Test func sessionReferencesFallBackToGraphLinksForSparseDocument() throws {
        let p = try presentation(#"{"@id":"Session/s2","@type":"Session"}"#, graph: try graph())
        let groups = try references(p)
        #expect(try group(groups, "Actor").map(\.targetID) == ["Actor/hermes"])
        #expect(try group(groups, "Project").map(\.targetID) == ["Project/other"])
        #expect(try group(groups, "Parent session").map(\.targetID) == ["Session/s1"])
    }

    @Test func sessionActivitiesAreChronologicalEvenWhenGraphOrderIsReversed() throws {
        let reversed = #"""
        {"nodes":[
          {"id":"Session/s1","type":"Session","label":"s1"},
          {"id":"Activity/a2","type":"Activity","label":"implement: second","kind":"implement","at":"2026-11-29T11:00:00Z"},
          {"id":"Activity/a1","type":"Activity","label":"fix: first","kind":"fix","at":"2026-11-29T10:00:00Z"}
        ],"links":[
          {"source":"Activity/a2","target":"Session/s1","rel":"session"},
          {"source":"Activity/a1","target":"Session/s1","rel":"session"}
        ]}
        """#
        let g = try JSONDecoder().decode(GraphPayload.self, from: Data(reversed.utf8))
        let p = try presentation(Self.sessionJSON, graph: g)
        guard case .items(let activities) = try section(p, "session.activities").content else { Issue.record("activities"); return }
        #expect(activities.map(\.id) == ["Activity/a1", "Activity/a2"])
    }

    // MARK: - Artifact

    @Test func artifactRendersMonospacedPathProvenanceAndMentions() throws {
        let p = try presentation(Self.artifactJSON, graph: try graph())
        #expect(p.sections.map(\.id) == ["artifact.facts", "artifact.references"])
        guard case .facts(let facts) = try section(p, "artifact.facts").content else { Issue.record("facts"); return }
        #expect(facts.first { $0.key == "path" }?.style == .monospaced)
        #expect(facts.first { $0.key == "commit" }?.value == "a1b2c3d4")
        let groups = try references(p)
        #expect(try group(groups, "Repository").map(\.targetID) == ["Repository/aglog"])
        #expect(try group(groups, "Produced by").map(\.targetID) == ["Activity/a2"])
        #expect(try group(groups, "Mentioned by").map(\.targetID) == ["Activity/a1"])
    }

    // MARK: - Concept (global discovery)

    @Test func conceptMentionsSpanAllProjectsInLoadedPayload() throws {
        let p = try presentation(Self.conceptJSON, graph: try graph())
        #expect(p.sections.map(\.id) == ["concept.label", "concept.description", "concept.references"])
        let groups = try references(p)
        // Activity/a3 belongs to Project/other: no project filter may be applied.
        #expect(try group(groups, "Mentioned by").map(\.targetID) == ["Activity/a1", "Activity/a2", "Activity/a3"])
        #expect(try group(groups, "Knowledge").map(\.targetID) == ["Knowledge/k1", "Knowledge/k2"])
    }

    // MARK: - Actor

    @Test func actorRendersIdentitiesOperatedByInverseOperatesAndSessionsWithCounts() throws {
        let p = try presentation(Self.actorJSON, graph: try graph())
        #expect(p.sections.map(\.id) == [
            "actor.type", "actor.identities", "actor.references", "actor.sessions",
        ])
        guard case .badges(let type) = try section(p, "actor.type").content else { Issue.record("type"); return }
        #expect(type.map(\.value) == ["agent"])
        guard case .identities(let identities) = try section(p, "actor.identities").content else { Issue.record("identities"); return }
        // The graph node carries the materialized identity, so it wins over
        // the document's richer list (graph-first inspector precedence).
        #expect(identities.map(\.handle) == ["glm"])
        #expect(identities.map(\.context) == ["model"])
        let groups = try references(p)
        #expect(try group(groups, "Operated by").map(\.targetID) == ["Actor/jamie"])
        #expect(try group(groups, "Operates").map(\.targetID) == ["Actor/agent"])
        guard case .items(let sessions) = try section(p, "actor.sessions").content else { Issue.record("sessions"); return }
        #expect(sessions.map(\.id) == ["Session/s1", "Session/s2"])
        #expect(sessions.map(\.count) == [2, 1])
    }

    // MARK: - Project

    @Test func projectRendersNameHistoryRepositoriesActorsAndCounts() throws {
        let p = try presentation(Self.projectJSON, graph: try graph())
        #expect(p.sections.map(\.id) == [
            "project.facts", "project.names", "project.counts", "project.references",
        ])
        guard case .names(let names) = try section(p, "project.names").content else { Issue.record("names"); return }
        #expect(names.map(\.name) == ["XDMoD Usage Portal", "xdmod-legacy"])
        #expect(names.first?.validFrom == "2026-11-01T09:00:00Z")
        #expect(names.first?.validTo == "2026-11-20T09:00:00Z")
        guard case .counts(let counts) = try section(p, "project.counts").content else { Issue.record("counts"); return }
        #expect(counts.first { $0.id == "sessions" }?.value == 1)
        #expect(counts.first { $0.id == "activities" }?.value == 2)
        let groups = try references(p)
        #expect(try group(groups, "Repositories").map(\.targetID) == ["Repository/aglog"])
        #expect(try group(groups, "Actors").map(\.targetID) == ["Actor/hermes"])
    }

    // MARK: - Repository

    @Test func repositoryRendersLinkedProjectsAndArtifacts() throws {
        let p = try presentation(Self.repositoryJSON, graph: try graph())
        #expect(p.sections.map(\.id) == ["repository.facts", "repository.references"])
        let groups = try references(p)
        #expect(try group(groups, "Projects").map(\.targetID) == ["Project/xdmod", "Project/other"])
        #expect(try group(groups, "Artifacts").map(\.targetID) == ["Artifact/report-csv"])
    }

    // MARK: - Migration 008 (Provider, Model, ModelUsage, AgentHarness)

    private func telemetryGraph() throws -> GraphPayload {
        try JSONDecoder().decode(GraphPayload.self, from: Data(Self.telemetryGraphJSON.utf8))
    }

    @Test func providerRendersNameEndpointKindAndServedModels() throws {
        let p = try presentation(Self.providerJSON, graph: try telemetryGraph())
        #expect(p.isKnownType)
        #expect(p.typeTitle == "Provider")
        #expect(p.title == "Acme")
        #expect(p.sections.map(\.id) == ["provider.facts", "provider.references"])
        guard case .facts(let facts) = try section(p, "provider.facts").content else { Issue.record("facts"); return }
        #expect(facts.map(\.key) == ["name", "endpoint", "kind"])
        #expect(facts.first { $0.key == "endpoint" }?.value == "https://acme.example.com/v1")
        #expect(facts.first { $0.key == "endpoint" }?.style == .monospaced)
        let groups = try references(p)
        #expect(try group(groups, "Models").map(\.targetID) == ["Model/acme/ultra"])
    }

    @Test func modelRendersProviderAndUsedInSessions() throws {
        let p = try presentation(Self.modelJSON, graph: try telemetryGraph())
        #expect(p.typeTitle == "Model")
        #expect(p.title == "ultra")
        #expect(p.sections.map(\.id) == ["model.facts", "model.references"])
        let groups = try references(p)
        #expect(try group(groups, "Provider").map(\.targetID) == ["Provider/acme"])
        // The model set is derived ONLY through ModelUsage records (spec §3.2):
        // "used in sessions" rides the usage→session edges, never a direct
        // Session→Model binding — which does not exist on the wire.
        #expect(try group(groups, "Used in sessions").map(\.targetID) == ["Session/s9"])
    }

    @Test func modelUsageRendersReasoningLevelAndSessionActivityContext() throws {
        let p = try presentation(Self.modelUsageJSON, graph: try telemetryGraph())
        #expect(p.typeTitle == "ModelUsage")
        // The usage's display title is the used model's graph label.
        #expect(p.title == "ultra")
        #expect(p.sections.map(\.id) == ["modelusage.details", "modelusage.references"])
        guard case .facts(let facts) = try section(p, "modelusage.details").content else { Issue.record("details"); return }
        #expect(facts.map(\.key) == ["reasoning_level", "at"])
        // reasoning_level is a provider-specific free string, rendered verbatim.
        #expect(facts.first { $0.key == "reasoning_level" }?.value == "ultra-high")
        let groups = try references(p)
        #expect(try group(groups, "Model").map(\.targetID) == ["Model/acme/ultra"])
        #expect(try group(groups, "Session").map(\.targetID) == ["Session/s9"])
        #expect(try group(groups, "Activity").map(\.targetID) == ["Activity/a9"])
    }

    @Test func sessionLevelUsageOmitsAbsentActivityAndReasoning() throws {
        let p = try presentation(Self.sessionLevelUsageJSON, graph: try telemetryGraph())
        guard case .facts(let facts) = try section(p, "modelusage.details").content else { Issue.record("details"); return }
        #expect(facts.map(\.key) == ["at"], "no reasoning fact when the level is unknown")
        let groups = try references(p)
        #expect(try group(groups, "Session").map(\.targetID) == ["Session/s9"])
        #expect(groups.allSatisfy { $0.title != "Activity" }, "no activity group on a session-level usage")
    }

    @Test func agentHarnessRendersInstances() throws {
        let p = try presentation(Self.agentHarnessJSON, graph: try telemetryGraph())
        #expect(p.typeTitle == "AgentHarness")
        #expect(p.title == "hermes")
        #expect(p.sections.map(\.id) == ["agentharness.facts", "agentharness.references"])
        let groups = try references(p)
        #expect(try group(groups, "Instances").map(\.targetID) == ["Actor/kim/agent"])
    }

    @Test func actorRendersInstanceOfHarness() throws {
        let p = try presentation(Self.harnessedActorJSON, graph: try telemetryGraph())
        let groups = try references(p)
        // Harness identity (instance_of) sits beside tenancy (operated_by) in
        // the actor's references — distinct edges, distinct meanings (spec §3.2).
        #expect(try group(groups, "Instance of").map(\.targetID) == ["AgentHarness/hermes"])
        #expect(try group(groups, "Operated by").map(\.targetID) == ["Actor/kim"])
    }

    // MARK: - Unknown/future types

    @Test func unknownTypeFallsBackToGenericRendering() throws {
        let json = #"""
        {"@id":"Future/thing","@type":"FutureType","summary":"future summary","custom_field":"ignored"}
        """#
        let p = try presentation(json, graph: try graph())
        #expect(p.nodeType == nil)
        #expect(!p.isKnownType)
        #expect(p.sections.isEmpty, "InspectorView keeps DocumentFields/DocumentReferences for unknown types")
        #expect(p.title == "future summary")
    }

    // MARK: - Decoding compatibility

    @Test func graphNodeAndProjectNamesTolerateAdditiveShapes() throws {
        let g = try graph()
        let hermes = try #require(g.nodes.first { $0.id == "Actor/hermes" })
        #expect(hermes.identities?.first?.handle == "glm")
        #expect(hermes.operatedBy == "Actor/jamie")

        let p = try presentation(Self.projectJSON)
        #expect(p.section("project.names") != nil)
    }
}