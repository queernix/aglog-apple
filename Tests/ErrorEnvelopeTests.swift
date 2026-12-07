import Testing
import Foundation
@testable import Aglog

/// Error envelopes (spec §3.1): the four fixture envelopes decode with exact verbatim
/// codes/messages; `server_error` — which has no fixture because it is not
/// deterministically emittable (§3.3) — is exercised with a locally stubbed payload.
/// `AglogAPIError` must surface the wire message verbatim (§3.1: clients MUST render
/// `message` verbatim in error states).
@Suite("Error envelopes (spec §3.1)")
struct ErrorEnvelopeTests {
    @Test func notFoundFixtureDecodes() throws {
        let envelope = try Fixtures.decode(APIErrorEnvelope.self, from: "error-not-found.json")
        #expect(envelope.code == .notFound)
        #expect(envelope.message == "Concept/missing not found")
    }

    @Test func badRequestFixtureDecodes() throws {
        let envelope = try Fixtures.decode(APIErrorEnvelope.self, from: "error-bad-request.json")
        #expect(envelope.code == .badRequest)
        #expect(envelope.message == "id parameter required")
    }

    @Test func unauthorizedFixtureDecodes() throws {
        let envelope = try Fixtures.decode(APIErrorEnvelope.self, from: "error-unauthorized.json")
        #expect(envelope.code == .unauthorized)
        #expect(envelope.message == "missing or invalid bearer token")
    }

    @Test func predicateNotAllowedFixtureDecodesAndCarriesTheFullAllowedList() throws {
        let envelope = try Fixtures.decode(APIErrorEnvelope.self, from: "error-predicate-not-allowed.json")
        #expect(envelope.code == .predicateNotAllowed)
        let expected = "unknown predicate \"hates\" (allowed: about, actor, actors, co_mention, discovered_in, "
            + "mentions, parent, part_of, produced, project, related_to, repositories, "
            + "repository, session, supersedes)"
        #expect(envelope.message == expected)
        // The wire message enumerates exactly the 15 user-linkable rels (spec
        // §3.2, + co_mention at d225d05). operated_by (migration 006) is
        // DELIBERATELY absent: "/link's whitelist is deliberately unchanged:
        // tenancy is structural provenance, not curatable" (spec §8,
        // migration 006) — set by adoption, never `aglog link`, so the
        // fixture's allowed-list message is unchanged at cfa0cce.
        for rel in LinkRel.allCases where rel != .operatedBy {
            #expect(envelope.message.contains(rel.rawValue))
        }
        #expect(!envelope.message.contains("operated_by"))
    }

    @Test func serverErrorIsExercisedWithAStubbedPayload() throws {
        // §3.3: no fixture exists for server_error; stub it locally.
        let stub = #"{"error": {"code": "server_error", "message": "boom"}}"#
        let envelope = try JSONDecoder().decode(APIErrorEnvelope.self, from: Data(stub.utf8))
        #expect(envelope.code == .serverError)
        #expect(envelope.message == "boom")
        // The full normative code set is representable (spec §3.1).
        #expect(APIErrorCode.allCases.map(\.rawValue).sorted() ==
            ["bad_request", "not_found", "predicate_not_allowed", "server_error", "unauthorized"])
    }

    @Test func apiErrorSurfacesTheWireMessageVerbatim() {
        let error = AglogAPIError(code: .notFound, message: "Concept/missing not found", httpStatusCode: 404)
        #expect((error as LocalizedError).errorDescription == "Concept/missing not found")
        #expect(error.errorDescription == "Concept/missing not found")
        #expect(error.httpStatusCode == 404)
    }
}
