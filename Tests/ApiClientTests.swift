import Testing
import Foundation
@testable import Aglog

/// Offline ApiClient behavior via a stubbed `URLProtocol`: request construction
/// (bearer auth, paths, query encoding) and error mapping — zero network.
/// Serialized: the stub protocol's response is static state shared per-process.
@Suite("ApiClient (offline, URLProtocol stub)", .serialized)
struct ApiClientTests {
    @Test func graphRequestCarriesQueryParametersAndBearerToken() async throws {
        let request = try await Self.captureRequest(
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: 7, project: "Project/xdmod", ref: nil)
        }
        #expect(request.url?.path == "/api/v1/graph")
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = components.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "days", value: "7")))
        #expect(query.contains(URLQueryItem(name: "project", value: "Project/xdmod")))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer s3cret")
    }

    @Test func pastedTokenWithWhitespaceSendsExactlyBearerPlusTrimmedToken() async throws {
        // First-user regression: tokens pasted from chat/terminal carry trailing
        // whitespace/newlines; the header must be exactly `Bearer <trimmed>`, not
        // `Bearer  abc123 \n` (the server's constant-time compare rejects that).
        let request = try await Self.captureRequest(
            token: " abc123 \n",
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil, ref: nil)
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc123")
    }

    @Test func omittedParametersAreNotSentAndTokenlessClientOmitsTheHeader() async throws {
        let request = try await Self.captureRequest(
            token: nil,
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil, ref: nil)
        }
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.isEmpty ?? true)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func non2xxEnvelopeBecomesAPIErrorWithVerbatimMessageAndStatus() async throws {
        let envelope = #"{"error": {"code": "not_found", "message": "Concept/missing not found"}}"#
        let client = Self.client(status: 404, body: envelope)
        do {
            _ = try await client.document(id: "Concept/missing", ref: nil)
            Issue.record("Expected AglogAPIError")
        } catch let error as AglogAPIError {
            #expect(error.code == .notFound)
            #expect(error.message == "Concept/missing not found")
            #expect(error.httpStatusCode == 404)
            #expect(error.errorDescription == "Concept/missing not found")
        }
    }

    @Test func nonEnvelopeBodyBecomesHTTPErrorNotACrash() async throws {
        // Spec §3.1: unmatched paths return plain-text mux defaults clients MUST NOT rely on.
        let client = Self.client(status: 404, body: "404 page not found\n")
        await #expect(throws: AglogHTTPError.self) {
            _ = try await client.document(id: "Concept/missing", ref: nil)
        }
    }

    @Test func linkPostEncodesRequestBodyAndDecodesResult() async throws {
        let request = try await Self.captureRequest { client in
            _ = try await client.link(LinkRequest(
                subject: "Activity/a1", predicate: .mentions,
                object: "Concept/sacct", author: "desktop"
            ))
        }
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(StubURLProtocol.bodyData(of: request))
        let decoded = try JSONDecoder().decode([String: String?].self, from: body)
        #expect(decoded["subject"] == "Activity/a1")
        #expect(decoded["predicate"] == "mentions")
        #expect(decoded["object"] == "Concept/sacct")
        #expect(decoded["author"] == "desktop")
    }

    @Test func linkOmitsAuthorWhenNil() async throws {
        let request = try await Self.captureRequest { client in
            _ = try await client.link(LinkRequest(subject: "Activity/a1", predicate: .mentions, object: "Concept/sacct"))
        }
        let body = try #require(StubURLProtocol.bodyData(of: request))
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("author"))
    }

    @Test func workstreamReturnsRawBytesUnchanged() async throws {
        let markdown = Data("# Workstream: xdmod\n\n_portal_\n".utf8)
        let client = Self.client(status: 200, body: markdown, contentType: "text/markdown; charset=utf-8")
        let data = try await client.workstream(project: "Project/xdmod", days: nil, ref: nil)
        #expect(data == markdown)
    }

    // MARK: - M2.12 revision pinning (ref) + revisions

    @Test func refPinsTheGraphReadAndOmittedOrEmptyMeansHead() async throws {
        // Pinned: the ref rides the query (spec §3.2 *Revision pinning*).
        let pinned = try await Self.captureRequest(
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil, ref: "commit123")
        }
        let pinnedURL = try #require(pinned.url)
        var components = try #require(URLComponents(url: pinnedURL, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.contains(URLQueryItem(name: "ref", value: "commit123")) == true)

        // Omitted: no ref parameter at all (head — no behavior change).
        let live = try await Self.captureRequest(
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil, ref: nil)
        }
        let liveURL = try #require(live.url)
        components = try #require(URLComponents(url: liveURL, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.contains { $0.name == "ref" } != true)

        // EMPTY also means head (spec: "omitted (or empty) = head") — an
        // empty ref must never reach the wire as noise.
        let empty = try await Self.captureRequest(
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil, ref: "")
        }
        let emptyURL = try #require(empty.url)
        components = try #require(URLComponents(url: emptyURL, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.contains { $0.name == "ref" } != true)
    }

    @Test func unknownRefSurfacesTheNotFoundEnvelopeVerbatim() async throws {
        // Spec §3.2: an unknown ref answers 404 not_found — never a
        // silently degraded head read. The client maps the envelope.
        let envelope = #"{"error": {"code": "not_found", "message": "ref nonexistent not found"}}"#
        let client = Self.client(status: 404, body: envelope)
        await #expect(throws: AglogAPIError.self) {
            _ = try await client.graph(days: nil, project: nil, ref: "nonexistent")
        }
    }

    @Test func revisionsRequestCarriesLimitAndDecodesTheList() async throws {
        let payload = #"""
        [ { "id": "q7x2v9m4k8t3w6y1c5r0b9d4f7h2j5ln", "timestamp": "2026-11-30T12:00:00Z",
            "author": "aglog", "message": "review findings over the fixture corpus" } ]
        """#
        let request = try await Self.captureRequest(
            response: (200, Data(payload.utf8))
        ) { client in
            _ = try await client.revisions(limit: 50)
        }
        #expect(request.url?.path == "/api/v1/revisions")
        let revisionsURL = try #require(request.url)
        let components = try #require(URLComponents(url: revisionsURL, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.contains(URLQueryItem(name: "limit", value: "50")) == true)
        // ...and the same request with nil omits the parameter (server default 50).
        let omitted = try await Self.captureRequest(
            response: (200, Data(payload.utf8))
        ) { client in
            _ = try await client.revisions(limit: nil)
        }
        let omittedURL = try #require(omitted.url)
        let omittedComponents = try #require(URLComponents(url: omittedURL, resolvingAgainstBaseURL: false))
        #expect(omittedComponents.queryItems?.contains { $0.name == "limit" } != true)
    }

    // MARK: - FR-11 All-Projects knowledge (GET /knowledge)

    @Test func knowledgeRequestMapsEveryFilterToOneQueryParameter() async throws {
        var decoded: [KnowledgeEntry] = []
        let fixture = try Fixtures.data("knowledge.json")
        let request = try await Self.captureRequest(response: (200, fixture)) { client in
            decoded = try await client.fetchKnowledge(
                project: "Project/xdmod",
                concept: "Concept/sacct",
                actor: "Actor/hermes",
                days: 7,
                q: "wall-clock",
                ref: "commit123"
            )
        }
        #expect(request.url?.path == "/api/v1/knowledge")
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = components.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "project", value: "Project/xdmod")))
        #expect(query.contains(URLQueryItem(name: "concept", value: "Concept/sacct")))
        #expect(query.contains(URLQueryItem(name: "actor", value: "Actor/hermes")))
        #expect(query.contains(URLQueryItem(name: "days", value: "7")))
        #expect(query.contains(URLQueryItem(name: "q", value: "wall-clock")))
        #expect(query.contains(URLQueryItem(name: "ref", value: "commit123")))
        // The response is the complete raw documents + derived context.
        #expect(decoded.map(\.id) == ["Knowledge/k2", "Knowledge/k1"])
        #expect(decoded[0].project == "Project/xdmod")
        #expect(decoded[0].actors == ["Actor/jamie/hermes"])
    }

    @Test func knowledgeRequestOmitsNilAndEmptyParameters() async throws {
        let request = try await Self.captureRequest(
            response: (200, Data("[]".utf8))
        ) { client in
            _ = try await client.fetchKnowledge(
                project: nil, concept: nil, actor: nil, days: nil, q: "", ref: ""
            )
        }
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.isEmpty ?? true)
    }

    // MARK: - Harness

    final class StubURLProtocol: URLProtocol {
        nonisolated(unsafe) static var response: (Int, Data) = (200, Data())
        nonisolated(unsafe) static var capturedRequest: URLRequest?

        /// URLSession turns `httpBody` into `httpBodyStream` before a protocol sees the
        /// request, so tests must read the body through this helper.
        static func bodyData(of request: URLRequest) -> Data? {
            if let httpBody = request.httpBody { return httpBody }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let capacity = 4096
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: capacity)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.capturedRequest = request
            let (status, body) = Self.response
            let url = request.url ?? URL(string: "http://127.0.0.1:8787/")!
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    static func client(status: Int, body: String, token: String? = "s3cret", contentType: String? = nil) -> ApiClient {
        StubURLProtocol.response = (status, Data(body.utf8))
        StubURLProtocol.capturedRequest = nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return ApiClient(baseURL: URL(string: "http://127.0.0.1:8787")!, token: token,
                         session: URLSession(configuration: configuration))
    }

    static func client(status: Int, body: Data, token: String? = "s3cret", contentType: String? = nil) -> ApiClient {
        StubURLProtocol.response = (status, body)
        StubURLProtocol.capturedRequest = nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return ApiClient(baseURL: URL(string: "http://127.0.0.1:8787")!, token: token,
                         session: URLSession(configuration: configuration))
    }

    static func captureRequest(
        token: String? = "s3cret",
        response: (Int, Data) = (200, Data(#"{"result": "linked"}"#.utf8)),
        perform: (ApiClient) async throws -> Void
    ) async throws -> URLRequest {
        StubURLProtocol.response = response
        StubURLProtocol.capturedRequest = nil
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let client = ApiClient(baseURL: URL(string: "http://127.0.0.1:8787")!, token: token,
                               session: URLSession(configuration: configuration))
        try await perform(client)
        return try #require(StubURLProtocol.capturedRequest)
    }
}
