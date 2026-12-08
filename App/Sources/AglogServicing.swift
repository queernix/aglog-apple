import Foundation

/// One async method per §3.2 endpoint (spec §6.5): views depend on this protocol, so
/// fixture-driven previews and tests need no server.
public protocol AglogServicing: Sendable {
    /// `GET /api/v1/meta` — server status ping; cheap, safe to poll (≥ 5 s intervals).
    /// `revision` (M2.12) is the head commit id — the change signal for
    /// revision-aware live updates.
    func meta() async throws -> Meta

    /// `GET /api/v1/graph?days=N&project=<Project/...>&ref=<commit-id>`
    /// - Parameters:
    ///   - days: `nil` or `0` = all time; `N > 0` limits Activity/Knowledge recency.
    ///   - project: `nil` = all projects; otherwise a `Project/<slug>` id.
    ///   - ref: optional revision pin (spec §3.2 *Revision pinning*): pins
    ///     every read in the response to that commit; `nil`/empty = head;
    ///     unknown → 404 `not_found`. Pinned reads are strictly read-only.
    func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload

    /// `GET /api/v1/doc?id=<id>&ref=<commit-id>` — one raw document (any
    /// type), or 404. `ref` pins the read to a commit (nil/empty = head).
    func document(id: String, ref: String?) async throws -> AglogDocument

    /// `GET /api/v1/doc?id=<id>` — the same endpoint's payload as **unmodified
    /// bytes**. FR-21 requires export/copy of the raw document JSON *verbatim*;
    /// the typed decode above cannot round-trip unknown additive fields (spec
    /// §3.1: clients ignore them), so the verbatim accessor is the export path.
    /// Callers decode `AglogDocument` from these bytes themselves (one HTTP call,
    /// both representations). `ref` pins the read (nil/empty = head).
    func rawDocument(id: String, ref: String?) async throws -> Data

    /// `GET /api/v1/projects?ref=<commit-id>` — id/name array sorted by name
    /// (the only ordering guarantee). `ref` pins the read (nil/empty = head).
    func projects(ref: String?) async throws -> [ProjectSummary]

    /// `GET /api/v1/knowledge?project=<Project/...>&concept=<Concept/...>&actor=<Actor/...>&days=N&q=<text>&ref=<commit-id>`
    /// — the All-Projects knowledge read (spec §3.2 / FR-11). Every parameter
    /// is optional; all filters are pushed into one server-side WOQL query.
    /// The response is the complete raw Knowledge documents plus derived
    /// `project` / `actors` context, newest-first (`at` desc, `@id` asc
    /// tiebreak). `q` is the NORMATIVE text filter — clients send it rather
    /// than re-implementing statement/detail matching. `ref` pins the read
    /// (nil/empty = head).
    func fetchKnowledge(
        project: String?,
        concept: String?,
        actor: String?,
        days: Int?,
        q: String?,
        ref: String?
    ) async throws -> [KnowledgeEntry]

    /// `GET /api/v1/timeline?project=<Project/...>&days=N&ref=<commit-id>` —
    /// structured workstream data. `ref` pins the read (nil/empty = head).
    func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline

    /// `GET /api/v1/workstream?project=<Project/...>&days=N&ref=<commit-id>` —
    /// the canonical markdown export, server-rendered; returned as raw bytes
    /// so clients save it verbatim (FR-10). `ref` pins the read (nil/empty = head).
    func workstream(project: String, days: Int?, ref: String?) async throws -> Data

    /// `GET /api/v1/review?days=N&ref=<commit-id>` — deterministic curation
    /// report; `days` omitted defaults server-side to 7 (spec §3.2 parameter
    /// table). `ref` pins the read (nil/empty = head; pinned reads skip the
    /// reference-query pin server-side — strictly read-only).
    func review(days: Int?, ref: String?) async throws -> ReviewReport

    /// `GET /api/v1/revisions?limit=N` (M2.12, spec §3.2) — recent commits,
    /// newest-first (id/timestamp/author/message); the server side of history
    /// navigation. `id` values are valid `ref`s for the pinned reads above.
    /// - Parameter limit: `nil` = omit the parameter (server default **50**);
    ///   >500 clamps server-side to 500.
    func revisions(limit: Int?) async throws -> [RevisionInfo]

    /// `GET /api/v1/cluster?k=N` — deterministic semantic clustering over the
    /// vector index (spec §3.2), powering the client's "Semantic" grouping mode.
    /// - Parameter k: `nil` = omit the parameter (server default **5**); the
    ///   effective value is echoed in the response. Values >100 clamp
    ///   server-side to 100.
    ///
    /// Errors: a stack without the vector index answers 500 `server_error` —
    /// callers surface that as a friendly inline message (spec §3.2).
    /// **Live-only (M2.12):** the vector index has no historical state, so the
    /// endpoint takes no `ref` — clients MUST NOT attempt semantic grouping
    /// while pinned to a revision (spec §3.2 *Revision pinning*).
    func cluster(k: Int?) async throws -> ClusterResponse

    /// `POST /api/v1/link` — apply one edge; the only write endpoint. Always
    /// live (there is no revision-pinned form of a write).
    func link(_ request: LinkRequest) async throws -> LinkResponse
}
