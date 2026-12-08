import Foundation

/// URLSession-based client for the aglog Desktop API v1 (spec §3).
///
/// - Bearer auth: sends `Authorization: Bearer <token>` whenever a token is configured;
///   401 is surfaced as `AglogAPIError(code: .unauthorized)` (a configuration error per §3.1).
/// - Errors: non-2xx bodies are decoded as the JSON error envelope and re-thrown as
///   `AglogAPIError` (message verbatim). Bodies that are *not* the envelope (unmatched
///   paths / unsupported methods return plain-text mux defaults, §3.1) become
///   `AglogHTTPError` — the client never relies on those bodies.
/// - No third-party dependencies; `URLSession` + stdlib only (M1 constraint).
public final class ApiClient: AglogServicing {
    public let baseURL: URL
    public let token: String?
    private let session: URLSession
    private let decoder: JSONDecoder

    public init(baseURL: URL, token: String? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
        self.decoder = JSONDecoder()
    }

    // MARK: AglogServicing

    public func meta() async throws -> Meta {
        try await get("meta")
    }

    public func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
        try await get("graph", query: [
            ("days", days.map(String.init)),
            ("project", project),
            ("ref", ref),
        ])
    }

    public func document(id: String, ref: String?) async throws -> AglogDocument {
        try await get("doc", query: [("id", id), ("ref", ref)])
    }

    public func rawDocument(id: String, ref: String?) async throws -> Data {
        try await getData("doc", query: [("id", id), ("ref", ref)])
    }

    public func projects(ref: String?) async throws -> [ProjectSummary] {
        try await get("projects", query: [("ref", ref)])
    }

    public func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
        try await get("timeline", query: [
            ("days", days.map(String.init)),
            ("project", project),
            ("ref", ref),
        ])
    }

    public func fetchKnowledge(
        project: String?,
        concept: String?,
        actor: String?,
        days: Int?,
        q: String?,
        ref: String?
    ) async throws -> [KnowledgeEntry] {
        try await get("knowledge", query: [
            ("project", project),
            ("concept", concept),
            ("actor", actor),
            ("days", days.map(String.init)),
            ("q", q),
            ("ref", ref),
        ])
    }

    public func workstream(project: String, days: Int?, ref: String?) async throws -> Data {
        try await getData("workstream", query: [
            ("days", days.map(String.init)),
            ("project", project),
            ("ref", ref),
        ])
    }

    public func review(days: Int?, ref: String?) async throws -> ReviewReport {
        try await get("review", query: [("days", days.map(String.init)), ("ref", ref)])
    }

    public func revisions(limit: Int?) async throws -> [RevisionInfo] {
        try await get("revisions", query: [("limit", limit.map(String.init))])
    }

    public func cluster(k: Int?) async throws -> ClusterResponse {
        try await get("cluster", query: [("k", k.map(String.init))])
    }

    public func link(_ request: LinkRequest) async throws -> LinkResponse {
        let body = try JSONEncoder().encode(request)
        let (data, http) = try await perform(method: "POST", path: "link", body: body)
        try Self.throwIfError(data: data, status: http.statusCode)
        return try decoder.decode(LinkResponse.self, from: data)
    }

    // MARK: - Internals

    private func get<T: Decodable>(_ path: String, query: [(String, String?)] = []) async throws -> T {
        let (data, http) = try await perform(method: "GET", path: path, query: query)
        try Self.throwIfError(data: data, status: http.statusCode)
        return try decoder.decode(T.self, from: data)
    }

    private func getData(_ path: String, query: [(String, String?)]) async throws -> Data {
        let (data, http) = try await perform(method: "GET", path: path, query: query)
        try Self.throwIfError(data: data, status: http.statusCode)
        return data
    }

    private func perform(
        method: String,
        path: String,
        query: [(String, String?)] = [],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard var components = URLComponents(
            url: baseURL.appending(path: "api/v1/\(path)"),
            resolvingAgainstBaseURL: false
        ) else {
            throw URLError(.badURL)
        }
        // M2.12: empty values drop alongside nil — the spec's "omitted (or
        // empty) = head" for `ref` (an empty ref must never become
        // `?ref=%20`-style noise), and no other parameter ever legitimately
        // sends an empty string.
        let queryItems = query.compactMap { name, value -> URLQueryItem? in
            guard let value, !value.isEmpty else { return nil }
            return URLQueryItem(name: name, value: value)
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }

        guard let url = components.url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token {
            // Defensive trim (the config setter is the real normalization point):
            // protects any caller that constructs a client with a raw pasted token.
            request.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    /// Maps a non-2xx response to `AglogAPIError` (decoded envelope) or `AglogHTTPError`
    /// (no envelope — §3.1 mux defaults). No-op for 2xx.
    static func throwIfError(data: Data, status: Int) throws {
        guard !(200...299).contains(status) else { return }
        if let envelope = try? JSONDecoder().decode(APIErrorEnvelope.self, from: data) {
            throw AglogAPIError(
                code: envelope.code,
                message: envelope.message,
                httpStatusCode: status
            )
        }
        throw AglogHTTPError(httpStatusCode: status)
    }
}
