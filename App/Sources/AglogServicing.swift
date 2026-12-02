import Foundation

/// One async method per §3.2 endpoint (spec §6.5): views depend on this protocol, so
/// fixture-driven previews and tests need no server.
public protocol AglogServicing: Sendable {
    /// `GET /api/v1/meta` — server status ping; cheap, safe to poll (≥ 5 s intervals).
    func meta() async throws -> Meta

    /// `GET /api/v1/graph?days=N&project=<Project/...>`
    /// - Parameters:
    ///   - days: `nil` or `0` = all time; `N > 0` limits Activity/Knowledge recency.
    ///   - project: `nil` = all projects; otherwise a `Project/<slug>` id.
    func graph(days: Int?, project: String?) async throws -> GraphPayload

    /// `GET /api/v1/doc?id=<id>` — one raw document (any type), or 404.
    func document(id: String) async throws -> AglogDocument

    /// `GET /api/v1/doc?id=<id>` — the same endpoint's payload as **unmodified
    /// bytes**. FR-21 requires export/copy of the raw document JSON *verbatim*;
    /// the typed decode above cannot round-trip unknown additive fields (spec
    /// §3.1: clients ignore them), so the verbatim accessor is the export path.
    /// Callers decode `AglogDocument` from these bytes themselves (one HTTP call,
    /// both representations).
    func rawDocument(id: String) async throws -> Data

    /// `GET /api/v1/projects` — id/name array sorted by name (the only ordering guarantee).
    func projects() async throws -> [ProjectSummary]

    /// `GET /api/v1/timeline?project=<Project/...>&days=N` — structured workstream data.
    func timeline(project: String, days: Int?) async throws -> Timeline

    /// `GET /api/v1/workstream?project=<Project/...>&days=N` — the canonical markdown
    /// export, server-rendered; returned as raw bytes so clients save it verbatim (FR-10).
    func workstream(project: String, days: Int?) async throws -> Data

    /// `GET /api/v1/review?days=N` — deterministic curation report; `days` omitted
    /// defaults server-side to 7 (spec §3.2 parameter table).
    func review(days: Int?) async throws -> ReviewReport

    /// `GET /api/v1/cluster?k=N` — deterministic semantic clustering over the
    /// vector index (spec §3.2), powering the client's Semantic grouping mode.
    /// - Parameter k: `nil` = omit the parameter (server default **5**); the
    ///   effective value is echoed in the response. Values >100 clamp
    ///   server-side to 100.
    ///
    /// Errors: a stack without the vector index answers 500 `server_error` —
    /// callers surface that as a friendly inline message (spec §3.2).
    func cluster(k: Int?) async throws -> ClusterResponse

    /// `POST /api/v1/link` — apply one edge; the only write endpoint.
    func link(_ request: LinkRequest) async throws -> LinkResponse
}
