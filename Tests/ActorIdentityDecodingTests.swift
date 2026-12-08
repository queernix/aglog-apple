import Testing
import Foundation
@testable import Aglog

/// Live inspector regression: `/doc` returns Actor identities as raw
/// `IdentityEntry/...` reference strings while `/graph` materializes the
/// `{handle, context}` objects. The raw document must decode, and the
/// inspector must render the graph node's materialized handle.
@Suite("Actor identity raw-reference decoding")
struct ActorIdentityDecodingTests {
    private static let rawJamieDocumentJSON = #"""
    {
      "@id":"Actor/jamie-schnaitter","@type":"Actor",
      "identities":["IdentityEntry/3b121d7d924e23af"]
    }
    """#

    private static let materializedJamieGraphJSON = #"""
    {
      "nodes":[
        {"id":"Actor/jamie-schnaitter","type":"Actor","label":"jamie-schnaitter",
         "identities":[{"handle":"kj4tbt","context":"PennKey"}]}
      ],
      "links":[]
    }
    """#

    @Test func actorIdentityDecodesObjectAndRawReferenceForms() throws {
        let object = try JSONDecoder().decode(
            ActorIdentity.self,
            from: Data(#"{"handle":"kj4tbt","context":"PennKey"}"#.utf8)
        )
        #expect(object.handle == "kj4tbt")
        #expect(object.context == "PennKey")
        #expect(object.reference == nil)

        let reference = try JSONDecoder().decode(
            ActorIdentity.self,
            from: Data("\"IdentityEntry/3b121d7d924e23af\"".utf8)
        )
        #expect(reference.handle == "")
        #expect(reference.context == nil)
        #expect(reference.reference == "IdentityEntry/3b121d7d924e23af")
    }

    @Test func rawJamieActorDocumentDecodesWithoutThrowing() throws {
        let document = try JSONDecoder().decode(
            AglogDocument.self,
            from: Data(Self.rawJamieDocumentJSON.utf8)
        )
        let identity = try #require(document.identities?.first)
        #expect(identity.reference == "IdentityEntry/3b121d7d924e23af")
        #expect(identity.handle.isEmpty)
    }

    @Test func inspectorPrefersMaterializedGraphIdentitiesAndHidesRawReferences() throws {
        let document = try JSONDecoder().decode(
            AglogDocument.self,
            from: Data(Self.rawJamieDocumentJSON.utf8)
        )
        let graph = try JSONDecoder().decode(
            GraphPayload.self,
            from: Data(Self.materializedJamieGraphJSON.utf8)
        )
        let presentation = DocumentPresentation.make(document: document, graph: graph)
        let section = try #require(presentation.section("actor.identities"))
        guard case .identities(let identities) = section.content else {
            Issue.record("expected identities content")
            return
        }
        #expect(identities.map(\.handle) == ["kj4tbt"])
        #expect(identities.map(\.context) == ["PennKey"])
        #expect(!identities.contains { $0.handle.contains("IdentityEntry/") })

        // Without the graph node, the raw reference-only document must not
        // render an identity section (no `IdentityEntry/...` handle).
        let rawOnly = DocumentPresentation.make(document: document, graph: nil)
        #expect(rawOnly.section("actor.identities") == nil)
    }

    @Test func documentIdentitiesRenderWhenGraphNodeHasOnlyRawReferences() throws {
        let documentJSON = #"""
        {
          "@id":"Actor/jamie-schnaitter","@type":"Actor",
          "identities":[{"handle":"kj4tbt","context":"PennKey"}]
        }
        """#
        let graphJSON = #"""
        {
          "nodes":[
            {"id":"Actor/jamie-schnaitter","type":"Actor","label":"jamie-schnaitter",
             "identities":["IdentityEntry/3b121d7d924e23af"]}
          ],
          "links":[]
        }
        """#
        let document = try JSONDecoder().decode(
            AglogDocument.self,
            from: Data(documentJSON.utf8)
        )
        let graph = try JSONDecoder().decode(
            GraphPayload.self,
            from: Data(graphJSON.utf8)
        )
        let presentation = DocumentPresentation.make(document: document, graph: graph)
        let section = try #require(presentation.section("actor.identities"))
        guard case .identities(let identities) = section.content else {
            Issue.record("expected identities content")
            return
        }
        #expect(identities.map(\.handle) == ["kj4tbt"])
        #expect(identities.map(\.context) == ["PennKey"])
        #expect(!identities.contains { $0.handle.contains("IdentityEntry/") })
    }

    @Test func documentIdentitiesStillRenderWhenGraphNodeHasNone() throws {
        let json = #"""
        {
          "@id":"Actor/jamie-schnaitter","@type":"Actor",
          "identities":[{"handle":"kj4tbt","context":"PennKey"},{"handle":"jamie"}]
        }
        """#
        let document = try JSONDecoder().decode(AglogDocument.self, from: Data(json.utf8))
        let presentation = DocumentPresentation.make(document: document, graph: nil)
        let section = try #require(presentation.section("actor.identities"))
        guard case .identities(let identities) = section.content else {
            Issue.record("expected identities content")
            return
        }
        #expect(identities.map(\.handle) == ["kj4tbt", "jamie"])
        #expect(identities.map(\.context) == ["PennKey", nil])
    }
}