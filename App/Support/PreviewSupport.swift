import Foundation

/// Fixture-shaped service for SwiftUI previews (spec §6.5: views depend on the
/// protocol, so previews need no server). The payloads mirror the vendored
/// `timeline.json` corpus (spec §3.3) as literal wire maps — previews don't
/// read the repo's fixture files (the test target owns that job).
struct PreviewFixtureService: AglogServicing {
    private let timeline: Timeline = {
        func doc(_ object: [String: Any]) -> AglogDocument {
            (try? JSONDecoder().decode(AglogDocument.self, from: JSONSerialization.data(withJSONObject: object)))!
        }
        return Timeline(
            project: doc([
                "@id": "Project/xdmod", "@type": "Project", "name": "xdmod",
                "description": "portal", "repositories": ["Repository/aglog"],
            ]),
            sessions: [
                doc([
                    "@id": "Session/s1", "@type": "Session", "actor": "Actor/hermes",
                    "project": "Project/xdmod", "started_at": "2026-11-29T09:00:00Z",
                    "summary": "debugging",
                ]),
                doc([
                    "@id": "Session/s2", "@type": "Session", "actor": "Actor/hermes",
                    "project": "Project/xdmod", "started_at": "2026-11-29T12:00:00Z",
                    "summary": "serve tour subagent",
                ]),
            ],
            activities: [
                doc([
                    "@id": "Activity/a1", "@type": "Activity", "kind": "fix",
                    "summary": "fixed parser regex", "at": "2026-11-29T10:00:00Z",
                    "session": "Session/s1", "mentions": ["Concept/sacct"], "produced": [],
                    "actors": ["Actor/hermes"], "outcome": "ok",
                ]),
                doc([
                    "@id": "Activity/a2", "@type": "Activity", "kind": "implement",
                    "summary": "built csv export of usage", "at": "2026-11-29T11:00:00Z",
                    "session": "Session/s1", "mentions": [], "produced": ["Artifact/report-csv"],
                    "actors": ["Actor/hermes"], "outcome": "ok",
                ]),
                doc([
                    "@id": "Activity/a3", "@type": "Activity", "kind": "verify",
                    "summary": "acceptance smoke", "at": "2026-11-29T12:30:00Z",
                    "session": "Session/s2", "mentions": ["Concept/sacct"], "produced": [],
                    "actors": ["Actor/hermes"],
                ]),
                doc([
                    "@id": "Activity/a4", "@type": "Activity", "kind": "decide",
                    "summary": "pair review of csv export with jamie", "at": "2026-11-29T13:00:00Z",
                    "session": "Session/s1", "mentions": ["Concept/sacct"], "produced": [],
                    "actors": ["Actor/jamie"], "outcome": "ok",
                ]),
            ],
            knowledge: [
                doc([
                    "@id": "Knowledge/k1", "@type": "Knowledge",
                    "statement": "ElapsedRaw is seconds", "at": "2026-11-29T10:05:00Z",
                    "discovered_in": "Activity/a1", "about": [],
                ]),
                doc([
                    "@id": "Knowledge/k2", "@type": "Knowledge",
                    "statement": "sacct Elapsed counts wall-clock seconds", "at": "2026-11-29T11:30:00Z",
                    "discovered_in": "Activity/a2", "about": ["Concept/sacct"],
                    "supersedes": "Knowledge/k1",
                ]),
            ]
        )
    }()

    func meta() async throws -> Meta {
        Meta(
            product: "aglog", version: "0.1.0", api: 1,
            database: "admin/agentlog", up: true,
            revision: "q7x2v9m4k8t3w6y1c5r0b9d4f7h2j5ln"
        )
    }

    func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
        GraphPayload(nodes: [], links: [])
    }

    func document(id: String, ref: String?) async throws -> AglogDocument {
        timeline.knowledge.first { $0.id == id } ?? timeline.activities[0]
    }

    func rawDocument(id: String, ref: String?) async throws -> Data {
        let doc = timeline.knowledge.first { $0.id == id } ?? timeline.activities[0]
        return Data("{\"@id\": \"\(doc.id)\", \"@type\": \"\(doc.type)\"}".utf8)
    }

    func projects(ref: String?) async throws -> [ProjectSummary] {
        [ProjectSummary(id: "Project/xdmod", name: "xdmod")]
    }

    func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
        timeline
    }

    func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
        // Preview corpus: derive context from the fixture timeline so the
        // All-Projects scope renders project/actor chips without a server.
        timeline.knowledge.map { document in
            let activity = timeline.activities.first { $0.id == document.discoveredIn }
            let session = timeline.sessions.first { $0.id == activity?.session }
            return KnowledgeEntry(
                document: document,
                project: session?.project,
                actors: activity?.actors
            )
        }
    }

    func workstream(project: String, days: Int?, ref: String?) async throws -> Data {
        Data("# Workstream: xdmod\n".utf8)
    }

    func review(days: Int?, ref: String?) async throws -> ReviewReport {
        // Previews never reach the Review destination (M4); a stub error is
        // more honest than fake findings.
        throw AglogAPIError(code: .serverError, message: "review is unavailable in previews", httpStatusCode: 500)
    }

    func revisions(limit: Int?) async throws -> [RevisionInfo] {
        [
            RevisionInfo(
                id: "q7x2v9m4k8t3w6y1c5r0b9d4f7h2j5ln",
                timestamp: "2026-11-30T12:00:00Z",
                author: "aglog",
                message: "review findings over the fixture corpus"
            ),
            RevisionInfo(
                id: "n4c8b2v6x9q3t7w5y1r0d4f8h2j6l5zn",
                timestamp: "2026-11-30T11:58:00Z",
                author: "hermes",
                message: "log fixture corpus (activities, knowledge, artifacts)"
            ),
            RevisionInfo(
                id: "a1d5g9j3m7p1s4v8x2z6c0e4i8k2m6yn",
                timestamp: "2026-11-30T11:55:00Z",
                author: "aglog",
                message: "apply agentlog schema"
            ),
        ]
    }

    func cluster(k: Int?) async throws -> ClusterResponse {
        ClusterResponse(assignments: [:], k: k ?? 5, generatedAt: "2026-11-30T12:00:00Z")
    }

    func link(_ request: LinkRequest) async throws -> LinkResponse {
        LinkResponse(result: .linked)
    }
}
