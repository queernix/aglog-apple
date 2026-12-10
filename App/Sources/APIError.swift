import Foundation

// Error envelopes (spec §3.1) and the client error surface.
//
// Non-2xx responses from matched /api/v1/ endpoints carry:
//   { "error": { "code": "...", "message": "..." } }
// Clients MUST render `message` verbatim in error states — `AglogAPIError` makes its
// `errorDescription` the verbatim wire message.

/// Normative error code set (spec §3.1). `server_error` has no fixture (not
/// deterministically emittable); clients exercise it with locally stubbed payloads.
/// Migration 008 adds `invalid_subject` (a ModelUsage `/link` subject — 400).
public enum APIErrorCode: String, Decodable, Hashable, Sendable, CaseIterable {
    case badRequest = "bad_request"
    case unauthorized
    case notFound = "not_found"
    case predicateNotAllowed = "predicate_not_allowed"
    case serverError = "server_error"
    case invalidSubject = "invalid_subject"
}

public struct APIErrorEnvelope: Decodable, Hashable, Sendable {
    private let _error: Body

    public var code: APIErrorCode { _error.code }
    /// Verbatim wire message; render as-is (spec §3.1).
    public var message: String { _error.message }

    public struct Body: Decodable, Hashable, Sendable {
        private let _code: APIErrorCode
        private let _message: String

        public var code: APIErrorCode { _code }
        public var message: String { _message }

        private enum CodingKeys: String, CodingKey {
            case _code = "code"
            case _message = "message"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case _error = "error"
    }
}

/// A matched-endpoint API error: decoded envelope + HTTP status.
/// `errorDescription` is the verbatim server message (spec §3.1: clients MUST render it verbatim).
public struct AglogAPIError: Error, LocalizedError, Hashable, Sendable {
    public let code: APIErrorCode
    public let message: String
    public let httpStatusCode: Int

    public init(code: APIErrorCode, message: String, httpStatusCode: Int) {
        self.code = code
        self.message = message
        self.httpStatusCode = httpStatusCode
    }

    public var errorDescription: String? { message }
}

/// Non-envelope HTTP failure (e.g. an unmatched path or unsupported method, which per
/// spec §3.1 return plain-text mux defaults clients MUST NOT rely on). Surfaced as a
/// transport-level error with the status code for diagnostics.
public struct AglogHTTPError: Error, Hashable, Sendable {
    public let httpStatusCode: Int

    public init(httpStatusCode: Int) {
        self.httpStatusCode = httpStatusCode
    }
}

/// Shared user-facing error text (spec §3.1: the envelope `message` renders
/// verbatim; every state view uses this formatting).
enum AglogErrorDescription {
    static func describe(_ error: Error) -> String {
        switch error {
        case let apiError as AglogAPIError:
            "\(apiError.code.rawValue): \(apiError.message)"
        case let httpError as AglogHTTPError:
            "HTTP \(httpError.httpStatusCode)"
        case let urlError as URLError:
            urlError.localizedDescription
        default:
            String(describing: error)
        }
    }
}
