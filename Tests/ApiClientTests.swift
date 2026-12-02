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
            _ = try await client.graph(days: 7, project: "Project/xdmod")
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
            _ = try await client.graph(days: nil, project: nil)
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc123")
    }

    @Test func omittedParametersAreNotSentAndTokenlessClientOmitsTheHeader() async throws {
        let request = try await Self.captureRequest(
            token: nil,
            response: (200, Data(#"{"nodes": [], "links": []}"#.utf8))
        ) { client in
            _ = try await client.graph(days: nil, project: nil)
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
            _ = try await client.document(id: "Concept/missing")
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
            _ = try await client.document(id: "Concept/missing")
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
        let data = try await client.workstream(project: "Project/xdmod", days: nil)
        #expect(data == markdown)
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
