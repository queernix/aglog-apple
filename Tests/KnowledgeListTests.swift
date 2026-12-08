import Testing
import Foundation
@testable import Aglog

/// FR-11/FR-12 knowledge list construction + term search — fixture-driven over
/// the vendored `timeline.json` (the knowledge universe the wire exposes is the
/// active project's timeline payload; spec §3.2 has no /knowledge endpoint).
@Suite("Knowledge list + search (FR-11/FR-12)")
struct KnowledgeListTests {
    let timeline = try! Fixtures.decode(Timeline.self, from: "timeline.json")

    @Test func entriesOrderNewestFirst() {
        let entries = KnowledgeList.entries(from: timeline)
        #expect(entries.map(\.id) == ["Knowledge/k2", "Knowledge/k1"],
                "k2 (11:30) before k1 (10:05) — newest first")
        #expect(entries[0].date! > entries[1].date!)
    }

    @Test func entryAnatomyStatementChipsSupersedes() {
        let entries = KnowledgeList.entries(from: timeline)
        let k2 = entries[0]
        let k1 = entries[1]

        // Statement (the primary text).
        #expect(k2.statement == "sacct Elapsed counts wall-clock seconds")
        #expect(k1.statement == "ElapsedRaw is seconds")

        // about-chips: k2 carries Concept/sacct, k1 none (empty set renders no chips).
        #expect(k2.about == ["Concept/sacct"])
        #expect(k1.about.isEmpty)

        // supersedes indicator: visible only when the entry supersedes another.
        #expect(k2.supersedes == "Knowledge/k1")
        #expect(k1.supersedes == nil)

        // discovered_in provenance (drives the timeline session link).
        #expect(k2.discoveredIn == "Activity/a2")
        #expect(k1.discoveredIn == "Activity/a1")

        // Per-project timeline entries carry no All-Projects derived context
        // (additive decode: absent keys stay nil, never a failure).
        #expect(entries.allSatisfy { $0.project == nil })
        #expect(entries.allSatisfy { $0.actors == nil })
    }

    @Test func searchMatchesStatementDetailAndAboutChips() {
        let entries = KnowledgeList.entries(from: timeline)

        // Empty query → everything (no dimming, no filtering).
        #expect(KnowledgeList.filter(entries, query: "").count == 2)
        #expect(KnowledgeList.filter(entries, query: "   ").count == 2)

        // Statement text, case-insensitive.
        #expect(KnowledgeList.filter(entries, query: "elapsed").count == 2)
        // About-chip match — full id or short label both match ("sacct").
        #expect(KnowledgeList.filter(entries, query: "sacct").map(\.id) == ["Knowledge/k2"])
        #expect(KnowledgeList.filter(entries, query: "concept/sacct").map(\.id) == ["Knowledge/k2"])
        // Multi-term containment: ALL terms must occur somewhere.
        #expect(KnowledgeList.filter(entries, query: "sacct wall-clock").map(\.id) == ["Knowledge/k2"])
        // Non-matches filter out (the list stays a list — see the view for why).
        #expect(KnowledgeList.filter(entries, query: "postgres").isEmpty)
        // Detail participates (k entries have no detail in the fixture; the
        // synthetic check below covers it).
        #expect(KnowledgeList.matches("seconds", entry: entries[1]))
    }

    @Test func detailParticipatesInSearch() throws {
        var knowledge = timeline.knowledge
        knowledge.append(try makeKnowledge(id: "Knowledge/k-detail", discoveredIn: "Activity/a1"))
        // Patch a detail onto the synthetic entry through the wire.
        var object: [String: Any] = [
            "@id": "Knowledge/k-detail", "@type": "Knowledge",
            "statement": "unrelated words", "detail": "the needle is here",
            "at": "2026-11-29T10:06:00Z", "about": [] as [String],
        ]
        knowledge[2] = try decodeDocument(object)
        let payload = Timeline(project: timeline.project, sessions: timeline.sessions, activities: timeline.activities, knowledge: knowledge)
        let entries = KnowledgeList.entries(from: payload)
        #expect(KnowledgeList.filter(entries, query: "needle").map(\.id) == ["Knowledge/k-detail"])
    }

    @Test func unparseableAtSortsLastDeterministically() throws {
        var knowledge = timeline.knowledge
        knowledge.append(try makeKnowledge(id: "Knowledge/k-no-date", discoveredIn: "Activity/a1"))
        // Strip `at` from the synthetic entry.
        var object: [String: Any] = [
            "@id": "Knowledge/k-no-date", "@type": "Knowledge",
            "statement": "undated", "about": [] as [String],
            "discovered_in": "Activity/a1",
        ]
        knowledge[2] = try decodeDocument(object)
        let payload = Timeline(project: timeline.project, sessions: timeline.sessions, activities: timeline.activities, knowledge: knowledge)
        let entries = KnowledgeList.entries(from: payload)
        #expect(entries.last?.id == "Knowledge/k-no-date", "missing at sorts last")
    }
}
