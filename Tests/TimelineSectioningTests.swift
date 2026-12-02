import Testing
import Foundation
@testable import Aglog

/// FR-8 sectioning + FR-9 histogram binning + timestamp/slug helpers —
/// fixture-driven over the vendored `timeline.json` (spec §3.3), zero network.
@Suite("Timeline sectioning + histogram (FR-8/FR-9)")
struct TimelineSectioningTests {
    let timeline = try! Fixtures.decode(Timeline.self, from: "timeline.json")

    // MARK: - Helpers

    @Test func rfc3339TimestampParsing() {
        #expect(AglogTimestamp.date("2026-11-29T10:00:00Z") != nil)
        #expect(AglogTimestamp.date("2026-11-29T10:00:00.123Z") != nil)
        #expect(AglogTimestamp.date("not-a-date") == nil)
        #expect(AglogTimestamp.date("") == nil)
        #expect(AglogTimestamp.date(nil) == nil)
        // The fixture's timestamps parse to the documented instants.
        let calendar = UTCalendar()
        let date = AglogTimestamp.date("2026-11-29T10:00:00Z")!
        #expect(calendar.dateComponents([.year, .month, .day, .hour], from: date)
            == DateComponents(year: 2026, month: 11, day: 29, hour: 10))
    }

    @Test func slugMatchesCLISemantics() {
        #expect(AglogSlug.slugify("xdmod") == "xdmod")
        #expect(AglogSlug.slugify("Xdmod Containerization!") == "xdmod-containerization")
        #expect(AglogSlug.slugify("  Aglog   Apple M1 ") == "aglog-apple-m1")
        #expect(AglogSlug.slugify("cert_manager-v2") == "cert-manager-v2")
        #expect(AglogSlug.slugify("---") == "")
        #expect(AglogSlug.slugify("") == "")
    }

    // MARK: - FR-8 sections

    @Test func fixtureSectionsNewestSessionFirstNewestRowsWithin() throws {
        let sections = TimelineSectioning.sections(from: timeline)
        // 2 sessions; newest (s2, 12:00) before s1 (09:00).
        #expect(sections.map(\.id) == ["Session/s2", "Session/s1"])

        // Per-section counts (activities · callouts).
        #expect(sections[0].activityCount == 1)
        #expect(sections[0].knowledgeCount == 0)
        #expect(sections[1].activityCount == 3)
        #expect(sections[1].knowledgeCount == 2)

        // s1 rows newest-first: a4 (13:00), a2 (11:00) + k2 callout, a1 (10:00) + k1.
        #expect(sections[1].rows.map(\.id) == ["Activity/a4", "Activity/a2", "Knowledge/k2", "Activity/a1", "Knowledge/k1"])
        // s2 rows: a3 only.
        #expect(sections[0].rows.map(\.id) == ["Activity/a3"])

        // Section title = session summary (falls back to the id).
        #expect(sections[0].title == "serve tour subagent")
        #expect(sections[1].title == "debugging")
    }

    @Test func knowledgeCalloutsAnchorToTheirDiscoveredInActivity() throws {
        let sections = TimelineSectioning.sections(from: timeline)
        let s1 = sections[1]
        // Each callout row is the row DIRECTLY after its discovered_in activity.
        let ids = s1.rows.map(\.id)
        #expect(ids.firstIndex(of: "Knowledge/k2") == ids.firstIndex(of: "Activity/a2").map { $0 + 1 })
        #expect(ids.firstIndex(of: "Knowledge/k1") == ids.firstIndex(of: "Activity/a1").map { $0 + 1 })
        // Callout rows carry the knowledge kind (visually distinct rows).
        #expect(s1.rows.first { $0.id == "Knowledge/k2" }?.kind == .knowledge)
        #expect(s1.rows.first { $0.id == "Activity/a2" }?.kind == .activity)
    }

    @Test func danglingDiscoveredInAndUnknownSessionsAreTolerated() throws {
        // Spec §3.2 days-window tolerance: knowledge whose discovered_in is
        // outside the activity set, and activities whose session is unknown,
        // SKIP — no error, no crash.
        let sessions = timeline.sessions
        let activities = timeline.activities
        var knowledge = timeline.knowledge
        knowledge.append(try makeKnowledge(id: "Knowledge/dangling", discoveredIn: "Activity/absent"))
        var activitiesWithOrphan = activities
        activitiesWithOrphan.append(try makeActivity(id: "Activity/orphan", session: "Session/absent", at: "2026-11-29T14:00:00Z"))

        let payload = Timeline(
            project: timeline.project,
            sessions: sessions,
            activities: activitiesWithOrphan,
            knowledge: knowledge
        )
        let sections = TimelineSectioning.sections(from: payload)
        let allRowIDs = sections.flatMap { $0.rows.map(\.id) }
        #expect(!allRowIDs.contains("Knowledge/dangling"), "dangling discovered_in must be skipped")
        #expect(!allRowIDs.contains("Activity/orphan"), "activity with unknown session must be skipped")
        // The known rows are unaffected.
        #expect(allRowIDs.contains("Activity/a4"))
        #expect(allRowIDs.contains("Knowledge/k1"))
    }

    @Test func multipleCalloutsOnOneAnchorOrderNewestFirst() throws {
        var knowledge = timeline.knowledge
        knowledge.append(try makeKnowledge(id: "Knowledge/k3-late", discoveredIn: "Activity/a1", at: "2026-11-29T10:30:00Z"))
        let payload = Timeline(project: timeline.project, sessions: timeline.sessions, activities: timeline.activities, knowledge: knowledge)
        let sections = TimelineSectioning.sections(from: payload)
        let s1 = sections[1]
        let ids = s1.rows.map(\.id)
        // k3 (10:30) before k1 (10:05), both after a1.
        #expect(ids == ["Activity/a4", "Activity/a2", "Knowledge/k2", "Activity/a1", "Knowledge/k3-late", "Knowledge/k1"])
    }

    @Test func emptyTimelineYieldsNoSections() throws {
        let payload = Timeline(
            project: timeline.project,
            sessions: [],
            activities: [],
            knowledge: []
        )
        #expect(TimelineSectioning.sections(from: payload).isEmpty)
    }

    // MARK: - FR-9 histogram

    @Test func fixtureHistogramBinsAllFourActivitiesIntoOneUTCDay() throws {
        let bins = ActivityHistogram.dailyCounts(activities: timeline.activities)
        #expect(bins.count == 1)
        let bin = try #require(bins.first)
        #expect(bin.count == 4)
        let calendar = UTCalendar()
        #expect(calendar.dateComponents([.year, .month, .day], from: bin.day)
            == DateComponents(year: 2026, month: 11, day: 29))
    }

    @Test func histogramBinsMultiDayAndSkipsUnparseableAt() throws {
        let activities = [
            try makeActivity(id: "Activity/x1", session: "Session/s", at: "2026-11-28T23:59:00Z"),
            try makeActivity(id: "Activity/x2", session: "Session/s", at: "2026-11-29T00:01:00Z"),
            try makeActivity(id: "Activity/x3", session: "Session/s", at: "2026-11-29T09:00:00Z"),
            try makeActivity(id: "Activity/bad", session: "Session/s", at: nil),
            try makeActivity(id: "Activity/worse", session: "Session/s", at: "garbage"),
        ]
        let bins = ActivityHistogram.dailyCounts(activities: activities)
        #expect(bins.map(\.count) == [1, 2])
        #expect(bins[0].day < bins[1].day, "bins sort ascending by day")
        let calendar = UTCalendar()
        #expect(calendar.dateComponents([.day], from: bins[0].day).day == 28)
        #expect(calendar.dateComponents([.day], from: bins[1].day).day == 29)
    }

    // MARK: - Id helpers

    @Test func shortIdsAndActorNames() {
        #expect(AglogID.short("Concept/sacct") == "sacct")
        #expect(AglogID.short("Actor/jamie") == "jamie")
        #expect(AglogID.short("bare") == "bare")
        #expect(AglogID.shortNames(["Actor/hermes", "Actor/jamie"]) == "hermes, jamie")
    }
}

/// UTC calendar for deterministic date-component assertions.
func UTCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// Builds a raw wire activity JSON and decodes it (tests build fixtures through
/// the typed wire models, never poking model internals).
func makeActivity(id: String, session: String, at: String?) throws -> AglogDocument {
    var object: [String: Any] = [
        "@id": id,
        "@type": "Activity",
        "kind": "fix",
        "summary": "synthetic",
        "at": at ?? "",
        "session": session,
        "mentions": [] as [String],
        "produced": [] as [String],
        "actors": ["Actor/hermes"] as [String],
    ]
    if at == nil { object.removeValue(forKey: "at") }
    return try decodeDocument(object)
}

func makeKnowledge(id: String, discoveredIn: String, at: String? = nil) throws -> AglogDocument {
    var object: [String: Any] = [
        "@id": id,
        "@type": "Knowledge",
        "statement": "synthetic lesson",
        "at": at ?? "2026-11-29T10:06:00Z",
        "about": [] as [String],
    ]
    if discoveredIn.isEmpty {
        object.removeValue(forKey: "discovered_in")
    } else {
        object["discovered_in"] = discoveredIn
    }
    return try decodeDocument(object)
}

func decodeDocument(_ object: [String: Any]) throws -> AglogDocument {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(AglogDocument.self, from: data)
}
