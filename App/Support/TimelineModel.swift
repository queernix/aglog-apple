import Foundation

// MARK: - RFC 3339 timestamps (first consumers: M3 cadence chart + ordering)

/// RFC 3339 parsing for wire timestamps (spec §3.2: `2026-11-29T10:00:00Z`).
/// The wire keeps strings; this is the single parse point for display/ordering.
/// Unparseable/absent values return `nil` — callers tolerate (skip), never crash.
enum AglogTimestamp {
    /// `Date.ISO8601FormatStyle` is a Sendable value type (unlike
    /// `ISO8601DateFormatter`), safe as a static.
    private static let parser = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return try? Date(raw, strategy: parser)
    }
}

// MARK: - Id display helpers

/// Short display form of aglog ids: `Concept/sacct` → `sacct`,
/// `Actor/jamie` → `jamie`. Ids without a separator render as-is.
enum AglogID {
    static func short(_ id: String) -> String {
        guard let separator = id.lastIndex(of: "/") else { return id }
        return String(id[id.index(after: separator)...])
    }

    /// Comma-joined short names for an id set (e.g. activity `actors`).
    static func shortNames(_ ids: [String]) -> String {
        ids.map(short).joined(separator: ", ")
    }
}

/// Slug normalization for filename suggestions — the SAME semantics as the
/// CLI's `Slugify` (plan Task 4): lowercase, spaces/underscores/hyphens
/// collapse to single hyphens, anything outside `[a-z0-9-]` drops.
enum AglogSlug {
    static func slugify(_ raw: String) -> String {
        var result = ""
        var lastHyphen = false
        for scalar in raw.lowercased().unicodeScalars where scalar != "\u{0}" {
            switch scalar {
            case "a"..."z", "0"..."9":
                result.unicodeScalars.append(scalar)
                lastHyphen = false
            case " ", "_", "-":
                if !result.isEmpty && !lastHyphen {
                    result.append("-")
                    lastHyphen = true
                }
            default:
                break
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result
    }
}

// MARK: - FR-8 sectioning (pure, unit-tested)

/// One timeline row: an activity, or a knowledge callout anchored to the
/// activity it was `discovered_in`.
struct TimelineRow: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case activity
        case knowledge
    }

    let kind: Kind
    let document: AglogDocument

    var id: String { document.id }
}

/// A session section: the session header plus its rows — activities sorted
/// newest-first (`at` desc, id asc tie-break), each immediately followed by
/// any knowledge discovered in it (callouts, newest-first per anchor).
struct TimelineSection: Identifiable, Hashable, Sendable {
    let session: AglogDocument
    let rows: [TimelineRow]

    var id: String { session.id }
    var activityCount: Int { rows.filter { $0.kind == .activity }.count }
    var knowledgeCount: Int { rows.count - activityCount }

    /// FR-8 header: session summary + actor, with per-section counts.
    var title: String {
        let summary = session.summary?.isEmpty == false ? session.summary! : session.id
        return summary
    }
}

/// Newest-first comparison over optional dates: dated > undated, newer >
/// older, id ascending as the deterministic tie-break.
private func newestFirst(_ a: Date?, _ idA: String, _ b: Date?, _ idB: String) -> Bool {
    switch (a, b) {
    case let (aDate?, bDate?):
        if aDate != bDate { return aDate > bDate }
        return idA < idB
    case (nil, nil):
        return idA < idB
    case (.some, nil):
        return true // dated beats undated
    case (nil, .some):
        return false
    }
}

/// FR-8 sectioning over a `/timeline` payload.
///
/// - Sections = sessions, NEWEST first (`started_at` desc; sessions without a
///   parseable `started_at` sort last, id asc).
/// - Within a section: activities of that session, NEWEST first (`at` desc,
///   id asc tie-break — the binding M3 spec).
/// - Knowledge callouts: a knowledge entry whose `discovered_in` matches an
///   activity row renders as a DISTINCT row immediately after that activity
///   (design call: a table keeps one sortable/accessible/lazy structure; an
///   in-cell annotation would break the at/kind/summary/actor column contract).
///   Multiple callouts on one anchor order newest-first.
/// - Tolerance (spec §3.2 days-window rule): knowledge whose `discovered_in`
///   is absent from the activity set, and activities whose session is absent,
///   are SKIPPED — no error, no crash.
enum TimelineSectioning {
    static func sections(from timeline: Timeline) -> [TimelineSection] {
        // Index sessions by id; activities by their session.
        var sessionsByID: [String: AglogDocument] = [:]
        for session in timeline.sessions {
            sessionsByID[session.id] = session
        }

        var activitiesBySession: [String: [AglogDocument]] = [:]
        for activity in timeline.activities {
            guard let sessionID = activity.session, sessionsByID[sessionID] != nil else { continue }
            activitiesBySession[sessionID, default: []].append(activity)
        }

        // Knowledge callouts grouped by their discovered_in anchor; dangling
        // anchors (out-of-window tolerance, spec §3.2) drop out here.
        let activityIDs = Set(timeline.activities.map(\.id))
        var knowledgeByAnchor: [String: [AglogDocument]] = [:]
        for knowledge in timeline.knowledge {
            guard let anchor = knowledge.discoveredIn, activityIDs.contains(anchor) else { continue }
            knowledgeByAnchor[anchor, default: []].append(knowledge)
        }

        // Newest-first session order (missing started_at last, id asc).
        let sessionOrder: [AglogDocument] = timeline.sessions.sorted { a, b in
            newestFirst(
                AglogTimestamp.date(a.startedAt), a.id,
                AglogTimestamp.date(b.startedAt), b.id
            )
        }

        return sessionOrder.map { session in
            let activities = (activitiesBySession[session.id] ?? []).sorted { a, b in
                newestFirst(AglogTimestamp.date(a.at), a.id, AglogTimestamp.date(b.at), b.id)
            }
            var rows: [TimelineRow] = []
            rows.reserveCapacity(activities.count)
            for activity in activities {
                rows.append(TimelineRow(kind: .activity, document: activity))
                let callouts = (knowledgeByAnchor[activity.id] ?? []).sorted { a, b in
                    newestFirst(AglogTimestamp.date(a.at), a.id, AglogTimestamp.date(b.at), b.id)
                }
                for callout in callouts {
                    rows.append(TimelineRow(kind: .knowledge, document: callout))
                }
            }
            return TimelineSection(session: session, rows: rows)
        }
    }
}

// MARK: - FR-9 histogram binning (pure, unit-tested)

/// One day-bucket of activity counts (FR-9 cadence chart).
struct DailyCount: Identifiable, Hashable, Sendable {
    /// Start of the UTC day (the wire timestamps are UTC; binning in UTC keeps
    /// the chart deterministic regardless of the reader's timezone, per NFR-5's
    /// ISO-date discipline).
    let day: Date
    let count: Int

    var id: Date { day }
}

enum ActivityHistogram {
    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Bin activities by UTC calendar day of `at`, ascending. Activities with a
    /// missing/unparseable `at` are skipped (tolerated, never fatal).
    static func dailyCounts(activities: [AglogDocument]) -> [DailyCount] {
        let calendar = utcCalendar
        var counts: [Date: Int] = [:]
        for activity in activities {
            guard let date = AglogTimestamp.date(activity.at) else { continue }
            let day = calendar.startOfDay(for: date)
            counts[day, default: 0] += 1
        }
        return counts
            .map { DailyCount(day: $0.key, count: $0.value) }
            .sorted { $0.day < $1.day }
    }
}

// MARK: - FR-11 knowledge list (pure, unit-tested)

/// One knowledge entry for the list view — the raw document plus the display
/// conveniences (newest-first ordering key, chip ids).
public struct KnowledgeEntry: Identifiable, Hashable, Sendable, Decodable {
    public let document: AglogDocument

    /// FR-11 All-Projects derived context (spec §3.2 `GET /knowledge`): the
    /// `discovered_in` → Activity → `session` → `project` id (`""` when the
    /// chain is absent or the session has no project) and the discovering
    /// Activity's sorted `actors` set (`[]`). Both are ADDITIVE: per-project
    /// `/timeline` knowledge documents carry neither, so they decode as nil
    /// and the per-project path stays byte-for-byte unchanged.
    public let project: String?
    public let actors: [String]?

    init(document: AglogDocument) {
        self.document = document
        self.project = document.project
        self.actors = document.actors
    }

    /// Test/preview construction with explicit derived context (the wire
    /// decode fills the same fields from the response's additive keys).
    init(document: AglogDocument, project: String?, actors: [String]?) {
        self.document = document
        self.project = project
        self.actors = actors
    }

    /// Decode the complete raw Knowledge document plus the two derived keys
    /// from the same JSON object. `AglogDocument` already tolerates every
    /// absent schema field; `decodeIfPresent` keeps the derived context
    /// additive for timeline-shaped payloads.
    public init(from decoder: Decoder) throws {
        let document = try AglogDocument(from: decoder)
        let container = try decoder.container(keyedBy: DerivedContextKeys.self)
        self.document = document
        self.project = try container.decodeIfPresent(String.self, forKey: .project)
            ?? document.project
        self.actors = try container.decodeIfPresent([String].self, forKey: .actors)
            ?? document.actors
    }

    private enum DerivedContextKeys: String, CodingKey {
        case project
        case actors
    }

    public var id: String { document.id }
    var statement: String { document.statement ?? "" }
    var detail: String { document.detail ?? "" }
    /// `about` concept ids, verbatim (chips render the short label).
    var about: [String] { document.about ?? [] }
    var supersedes: String? { document.supersedes }
    var discoveredIn: String? { document.discoveredIn }
    var at: String? { document.at }
    var date: Date? { AglogTimestamp.date(document.at) }
}

/// FR-11/FR-12: knowledge list construction + client-side term search.
///
/// Ordering: newest first (`at` desc; missing/unparseable `at` last, id asc
/// tie-break). Search (FR-12's term-containment model): every whitespace-
/// separated term must occur case-insensitively in the statement, the
/// detail, or an `about` chip (full id or short label).
enum KnowledgeList {
    static func entries(from timeline: Timeline) -> [KnowledgeEntry] {
        timeline.knowledge
            .sorted { a, b in
                newestFirst(AglogTimestamp.date(a.at), a.id, AglogTimestamp.date(b.at), b.id)
            }
            .map(KnowledgeEntry.init)
    }

    static func haystacks(_ entry: KnowledgeEntry) -> [String] {
        var haystacks = [entry.statement, entry.detail]
        for chip in entry.about {
            haystacks.append(chip)
            haystacks.append(AglogID.short(chip))
        }
        return haystacks
    }

    static func matches(_ rawQuery: String, entry: KnowledgeEntry) -> Bool {
        let terms = rawQuery.lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !terms.isEmpty else { return true }
        let haystack = haystacks(entry).joined(separator: "\n").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }

    static func filter(_ entries: [KnowledgeEntry], query: String) -> [KnowledgeEntry] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return entries }
        return entries.filter { matches(query, entry: $0) }
    }
}
