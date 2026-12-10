import Testing
import Foundation
@testable import Aglog

/// Spec §3.3 conformance gate: every vendored JSON fixture must decode with the typed
/// models, asserting key field values (not just decode-success). The 4 error-envelope
/// fixtures are covered in `ErrorEnvelopeTests`; `workstream.md` is byte-checked here.
@Suite("Vendored fixture decoding (spec §3.3)")
struct FixtureDecodingTests {
    @Test func metaFixtureDecodesWithKeyFields() throws {
        let meta = try Fixtures.decode(Meta.self, from: "meta.json")
        #expect(meta.product == "aglog")
        #expect(meta.version == "0.1.0")
        #expect(meta.api == 1)
        #expect(meta.database == "admin/agentlog")
        #expect(meta.isUp == true)
        // M2.12: the head commit id — the change signal for revision-aware
        // live updates (spec §3.2), self-consistent with revisions.json's
        // first row (the fixture's normative invariant).
        #expect(meta.revision == "q7x2v9m4k8t3w6y1c5r0b9d4f7h2j5ln")
        let revisions = try Fixtures.decode([RevisionInfo].self, from: "revisions.json")
        #expect(meta.revision == revisions.first?.id,
                "meta.revision is head — the newest revisions.json row")
    }

    @Test func revisionsFixtureDecodesNewestFirst() throws {
        let revisions = try Fixtures.decode([RevisionInfo].self, from: "revisions.json")
        #expect(revisions.count == 3)
        // Newest-first: timestamps descending (spec §3.2 — deterministic).
        let timestamps = revisions.map(\.timestamp)
        #expect(timestamps == timestamps.sorted(by: >))
        // Field shapes, verbatim.
        #expect(revisions[0].id == "q7x2v9m4k8t3w6y1c5r0b9d4f7h2j5ln")
        #expect(revisions[0].timestamp == "2026-11-30T12:00:00Z")
        #expect(revisions[0].author == "aglog")
        #expect(revisions[0].message == "review findings over the fixture corpus")
        #expect(revisions[1].author == "hermes")
        #expect(revisions.allSatisfy { !$0.id.isEmpty && !$0.message.isEmpty })
    }

    @Test func metaToleratesAPreRevisionServer() throws {
        // Spec §3.1: servers add fields only additively — a pre-M2.12
        // server omits `revision` entirely; that is "no signal" (empty),
        // never a decode failure.
        let legacy = #"{"product":"aglog","version":"0.1.0","api":1,"database":"admin/agentlog","up":true}"#
        let meta = try JSONDecoder().decode(Meta.self, from: Data(legacy.utf8))
        #expect(meta.isUp)
        #expect(meta.revision == "")
    }

    @Test func graphFixtureDecodesAllTwelveNodeTypesAndAllTwentyOneRels() throws {
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph.json")
        // 33 nodes: 4 Actor, 2 Project, 3 Session, 4 Activity, 2 Knowledge,
        // 1 Concept, 1 Artifact, 1 Repository, 3 Provider, 3 Model, 7 ModelUsage,
        // 2 AgentHarness — the fixture exercises all 12 node types (spec §3.2;
        // migration 008 grew the normative set from 8 to 12).
        #expect(graph.nodes.count == 33)
        let types = Set(graph.nodes.map(\.type))
        #expect(types == Set(NodeType.allCases))
        // 50 links exercising all 21 rels (spec §3.2 normative link.rel set).
        // Migration 008's provider/model/activity/instance_of are all present,
        // the pre-existing session rel also renders ModelUsage→Session, and
        // co_mention now rides the corpus's second project pair.
        #expect(graph.links.count == 50)
        let rels = Set(graph.links.map(\.rel))
        #expect(rels == Set(LinkRel.allCases))
        // Spot-check identity + direction (source = subject, target = object).
        let sacct = graph.nodes.first { $0.id == "Concept/sacct" }
        #expect(sacct?.type == .concept)
        #expect(sacct?.label == "sacct")
        // operated_by tenancy direction (migration 006): the AGENT actor is
        // the source, the HUMAN owner the target — directed; the 008 corpus
        // carries two tenancy edges (jamie's and maria's hermes agents).
        let tenancy = graph.links.filter { $0.rel == .operatedBy }
        #expect(tenancy.count == 2)
        #expect(tenancy.contains { $0.source == "Actor/jamie/hermes" && $0.target == "Actor/jamie" })
        #expect(tenancy.contains { $0.source == "Actor/maria/hermes" && $0.target == "Actor/maria" })
        // Deviation-edge rule fixture evidence: a4→jamie renders `actors` because jamie
        // deviates from the session primary (jamie/hermes); a1 (attributed solely to the
        // session primary) emits NO actors link (spec §3.2).
        let a4Actors = graph.links.filter { $0.source == "Activity/a4" && $0.rel == .actors }
        #expect(a4Actors.map(\.target) == ["Actor/jamie"])
        let primaryOnlyActors = graph.links.filter { $0.source == "Activity/a1" && $0.rel == .actors }
        #expect(primaryOnlyActors.isEmpty)
        // Global no-dangling invariant (spec §3.2, made normative for 008):
        // every emitted link has both endpoints in `nodes`.
        let ids = Set(graph.nodes.map(\.id))
        for link in graph.links {
            #expect(ids.contains(link.source), "dangling source \(link.source)")
            #expect(ids.contains(link.target), "dangling target \(link.target)")
        }
    }

    @Test func graphEmptyFixtureDecodes() throws {
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph-empty.json")
        #expect(graph.nodes.isEmpty)
        #expect(graph.links.isEmpty)
        #expect(graph.isEmpty)
    }

    @Test func docFixtureDecodesVerbatimSchemaFields() throws {
        let doc = try Fixtures.decode(AglogDocument.self, from: "doc.json")
        #expect(doc.id == "Concept/sacct")
        #expect(doc.type == "Concept")
        #expect(doc.label == "sacct")
        // Absent optional fields decode as nil (clients ignore unknown/absent fields).
        #expect(doc.mentions == nil)
        #expect(doc.summary == nil)
    }

    @Test func projectsFixtureDecodesSortedByIdName() throws {
        let projects = try Fixtures.decode([ProjectSummary].self, from: "projects.json")
        #expect(projects.count == 2)
        #expect(projects[0].id == "Project/model-eval")
        #expect(projects[0].name == "model-eval")
        #expect(projects[1].id == "Project/xdmod")
        #expect(projects[1].name == "xdmod")
    }

    @Test func timelineFixtureDecodesRawDocumentsSorted() throws {
        let timeline = try Fixtures.decode(Timeline.self, from: "timeline.json")
        #expect(timeline.project.id == "Project/xdmod")
        #expect(timeline.project.type == "Project")
        #expect(timeline.project.name == "xdmod")
        #expect(timeline.project.repositories == ["Repository/aglog"])

        // Sessions sorted by started_at ascending.
        #expect(timeline.sessions.count == 2)
        #expect(timeline.sessions[0].id == "Session/s1")
        #expect(timeline.sessions[0].startedAt! <= timeline.sessions[1].startedAt!)
        #expect(timeline.sessions[0].actor == "Actor/jamie/hermes")
        #expect(timeline.sessions[1].parent == "Session/s1")
        // Legacy session telemetry (spec §3.2 migration 008): Session.model and
        // Session.provider strings remain maintained by session start only —
        // they are NOT graph relationships and never model derivation input.
        #expect(timeline.sessions[0].model == "GPT-4")
        #expect(timeline.sessions[0].provider == "OpenAI")

        // Activities sorted by `at` ascending; sets always present (possibly empty).
        #expect(timeline.activities.count == 4)
        #expect(timeline.activities.map(\.id) == ["Activity/a1", "Activity/a2", "Activity/a3", "Activity/a4"])
        #expect(timeline.activities[0].outcome == "ok")
        #expect(timeline.activities[1].produced == ["Artifact/report-csv"])
        #expect(timeline.activities[1].relatedTo == ["Activity/a1"])
        #expect(timeline.activities[0].produced == [])
        // The `actors` set is never empty (spec §3.2).
        #expect(timeline.activities.allSatisfy { !($0.actors ?? []).isEmpty })

        // Knowledge whose discovered_in is in the activity set, sorted by `at`.
        #expect(timeline.knowledge.count == 2)
        #expect(timeline.knowledge[0].statement == "ElapsedRaw is seconds")
        #expect(timeline.knowledge[0].about == [])
        #expect(timeline.knowledge[0].discoveredIn == "Activity/a1")
        #expect(timeline.knowledge[1].supersedes == "Knowledge/k1")
        #expect(timeline.knowledge[1].about == ["Concept/sacct"])
    }

    @Test func knowledgeFixtureDecodesAllProjectsDerivedContext() throws {
        let entries = try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        // Newest-first (at desc; @id asc tiebreak) — the server's normative order.
        #expect(entries.map(\.id) == ["Knowledge/k2", "Knowledge/k1"])
        let k2 = entries[0]
        #expect(k2.statement == "sacct Elapsed counts wall-clock seconds")
        #expect(k2.project == "Project/xdmod")
        #expect(k2.actors == ["Actor/jamie/hermes"])
        #expect(k2.about == ["Concept/sacct"])
        #expect(k2.supersedes == "Knowledge/k1")
        #expect(entries[1].project == "Project/xdmod")
        #expect(entries[1].actors == ["Actor/jamie/hermes"])
    }

    @Test func reviewFixtureDecodesCountsAndAllFindings() throws {
        let review = try Fixtures.decode(ReviewReport.self, from: "review.json")
        #expect(review.generatedAt == "2026-11-30T12:00:00Z")
        #expect(review.windowDays == 7)
        #expect(review.counts.projects == 2)
        #expect(review.counts.sessions == 3)
        #expect(review.counts.activities == 4)
        #expect(review.counts.knowledge == 2)
        #expect(review.counts.concepts == 1)
        #expect(review.conceptUsage == ["Concept/sacct": 4])
        #expect(review.findings.count == 3)

        let kinds = review.findings.map(\.kind)
        #expect(kinds.contains(.knowledgeWithoutConcepts))
        #expect(kinds.contains(.activityWithoutMentions))
        #expect(kinds.contains(.activityWithoutOutcome))
        // Pre-fill values: `about` for the knowledge finding, null predicate for the
        // outcome finding (spec §3.2 — null when the server cannot pre-fill).
        let knowledge = review.findings.first { $0.kind == .knowledgeWithoutConcepts }
        #expect(knowledge?.subject == "Knowledge/k1")
        #expect(knowledge?.suggestedPredicate == .about)
        #expect(knowledge?.suggestedObject == nil)
        let outcomeless = review.findings.first { $0.kind == .activityWithoutOutcome }
        #expect(outcomeless?.subject == "Activity/a3")
        #expect(outcomeless?.suggestedPredicate == nil)
        #expect(outcomeless?.hint == "Add --outcome ok|failed|blocked to the log entry")
        // Hints render verbatim.
        #expect(review.findings.allSatisfy { !$0.hint.isEmpty })
        #expect(review.findings.allSatisfy { $0.severity == "info" })
    }

    @Test func linkFixtureDecodesResult() throws {
        let response = try Fixtures.decode(LinkResponse.self, from: "link.json")
        #expect(response.result == .linked)
    }

    @Test func clusterFixtureDecodesAssignmentsEchoedKAndCounts() throws {
        // GET /cluster?k=2 over the fixture corpus (spec §3.2): assignments
        // cover every graph.json node id; C1 is the sacct/elapsed multi-member
        // cluster, C2 gathers the csv-export activity/project cluster,
        // everything else a singleton; k echoes the effective value; counts
        // match the assignment math.
        let cluster = try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        #expect(cluster.assignments.count == 33)
        #expect(cluster.assignments["Activity/a1"] == "C1")
        #expect(cluster.assignments["Concept/sacct"] == "C1")
        #expect(cluster.assignments["Knowledge/k1"] == "C1")
        #expect(cluster.assignments["Knowledge/k2"] == "C1")
        #expect(cluster.assignments["Activity/a2"] == "C2")
        #expect(cluster.assignments["Project/xdmod"] == "C2")
        #expect(cluster.assignments["Project/model-eval"] == "C2")
        #expect(cluster.assignments["Actor/jamie"] == "C3")
        // The eight unembedded types (migration 008 adds Provider, Model,
        // ModelUsage, AgentHarness) cluster singly — no semantic vectors.
        #expect(cluster.assignments["Provider/openai"] == "C21")
        #expect(cluster.assignments["Model/openai/gpt-4"] == "C11")
        #expect(cluster.k == 2, "the effective k is echoed")
        #expect(cluster.generatedAt == "2026-11-30T12:00:00Z")
        #expect(cluster.counts.nodes == 33)
        #expect(cluster.counts.clusters == 26)
        // Wire-universe invariant (spec §3.2): assignments cover the /graph
        // node universe — same ids, no strays.
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph.json")
        #expect(Set(cluster.assignments.keys) == Set(graph.nodes.map(\.id)))
        // Deterministic serialization order (assignments sorted by node id)
        // pins the fixture: re-decoding produces the same key order.
        let redecoded = try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        #expect(redecoded.assignments.keys.sorted() == cluster.assignments.keys.sorted())
    }

    @Test func modelUsageDocFixturesDecodeVerbatimSchemaFields() throws {
        // Migration 008 /doc fixtures: ModelUsage documents carry the runtime
        // fields verbatim (spec §3.2); `telemetry` is optional sys:JSON the
        // client does not interpret — FR-21's raw-JSON export carries it.
        let usage = try Fixtures.decode(AglogDocument.self, from: "doc-model-usage.json")
        #expect(usage.id == "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571")
        #expect(usage.type == "ModelUsage")
        #expect(usage.model == "Model/openai/gpt-4")
        #expect(usage.session == "Session/s2")
        #expect(usage.activity == "Activity/a3")
        #expect(usage.reasoningLevel == "high")
        #expect(usage.at == "2026-11-29T12:10:00Z")

        // Session-level usage: no activity binding, distinct reasoning level.
        let sessionLevel = try Fixtures.decode(AglogDocument.self, from: "doc-model-usage-2.json")
        #expect(sessionLevel.id == "ModelUsage/01a25c62-23c1-760b-b791-c4f1971be22c")
        #expect(sessionLevel.activity == nil)
        #expect(sessionLevel.reasoningLevel == "low")
        #expect(sessionLevel.at == "2026-11-15T09:00:00Z")

        // Backfill usage: deterministic 16-hex hashID; unknown reasoning and
        // activity stay ABSENT — no migration-time substitution (spec §3.2).
        let backfill = try Fixtures.decode(AglogDocument.self, from: "doc-model-usage-backfill.json")
        #expect(backfill.id == "ModelUsage/cd05000697b285d3")
        #expect(backfill.reasoningLevel == nil)
        #expect(backfill.activity == nil)
        #expect(backfill.session == "Session/s1")
        #expect(backfill.at == "2026-11-29T09:00:00Z", "backfill at = Session.started_at")
    }

    @Test func providerDocFixtureDecodesWithoutInventedMetadata() throws {
        let provider = try Fixtures.decode(AglogDocument.self, from: "doc-provider-backfill.json")
        #expect(provider.id == "Provider/openai")
        #expect(provider.type == "Provider")
        #expect(provider.name == "OpenAI")
        // Endpoint/kind stay absent when legacy telemetry carried none —
        // the backfill never invents provider metadata (spec §3.2).
        #expect(provider.endpoint == nil)
        #expect(provider.kind == nil)
    }

    @Test func workstreamFixtureRoundTripsByteIdentically() throws {
        // The one non-JSON golden: clients must ship the server bytes verbatim (FR-10),
        // so the fixture must survive a read→string→bytes round trip unchanged.
        let data = try Fixtures.data("workstream.md")
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(Data(text.utf8) == data)
        #expect(data.count == 962)
        #expect(text.hasPrefix("# Workstream: xdmod"))
        #expect(text.contains("_portal_"))
        // All 4 fixture activities render as timeline sections.
        #expect(text.components(separatedBy: "### ").count - 1 == 4)
        // The 008 regen dropped the summary line's closing underscore; the
        // client ships bytes verbatim (FR-10), so the pin matches the bytes.
        #expect(text.contains("_2 session(s), 4 activities, 2 lesson(s) — generated 2026-11-30T12:00:00Z"))
        #expect(text.contains("### 2026-11-29T10:00 — fix: fixed parser regex"))
        #expect(text.contains("- [Knowledge/k2] sacct Elapsed counts wall-clock seconds"))
        // Migration-006/008 tenancy: the session actor column carries the
        // owner-qualified agent id.
        #expect(text.contains("| Actor/jamie/hermes | debugging |"))
    }
}
