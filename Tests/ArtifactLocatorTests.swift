import Testing
import Foundation
@testable import Aglog

/// Inspector `locator` fact — the migration-007 adoption-review follow-up.
/// The wire renamed `Artifact.path` → `locator` (spec §3.2: required string;
/// `ArtifactID = sha256(locator)[:16]`, so ARNs are stable ids). Pre-007
/// artifacts carry the legacy `path`; Repository docs keep `path` (spec §3.2
/// field list) and are untouched by the rename.
///
/// Constructed payloads, not fixtures: none of the 23 vendored fixtures
/// carries a locator-bearing Artifact doc yet, so these mirror the §3.2 raw
/// document shape directly (the `doc` endpoint returns aglog-schema field
/// names verbatim).
@Suite("Artifact locator (migration-007 inspector fact)")
struct ArtifactLocatorTests {
    // MARK: - Embedded wire payloads

    /// Post-007 Artifact doc: `locator`, no legacy `path` — the migration is a
    /// `MoveClassProperty`, so the two never coexist on a real wire payload.
    private static let post007ArtifactJSON = #"""
    {
      "@id": "Artifact/9f86d081884c7d65",
      "@type": "Artifact",
      "kind": "aws/ec2-instance",
      "locator": "arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123",
      "label": "build runner",
      "at": "2026-12-01T10:00:00Z"
    }
    """#

    /// Pre-007 Artifact doc: legacy `path`, no `locator`.
    private static let pre007ArtifactJSON = #"""
    {
      "@id": "Artifact/report-csv",
      "@type": "Artifact",
      "kind": "data",
      "path": "/Users/dev/src/aglog/reports/report.csv",
      "at": "2026-11-29T11:05:00Z"
    }
    """#

    /// Repository docs keep the schema's `path` field — unaffected by the
    /// artifact rename.
    private static let repositoryJSON = #"""
    {
      "@id": "Repository/aglog",
      "@type": "Repository",
      "name": "aglog",
      "path": "/Users/dev/src/aglog",
      "remote": "git@github.com:example/aglog.git"
    }
    """#

    // MARK: - Decoding

    private func document(_ json: String) throws -> AglogDocument {
        try JSONDecoder().decode(AglogDocument.self, from: Data(json.utf8))
    }

    @Test func post007ArtifactDecodesLocator() throws {
        let doc = try document(Self.post007ArtifactJSON)
        #expect(doc.locator == "arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123")
        #expect(doc.path == nil, "post-007 artifacts carry no legacy `path`")
    }

    @Test func locatorAbsentDoesNotFailPre007Decoding() throws {
        let artifact = try document(Self.pre007ArtifactJSON)
        #expect(artifact.locator == nil)
        #expect(artifact.path == "/Users/dev/src/aglog/reports/report.csv")

        let repository = try document(Self.repositoryJSON)
        #expect(repository.locator == nil)
        #expect(repository.path == "/Users/dev/src/aglog", "Repository docs keep the `path` field")
    }

    // MARK: - Inspector Path fact (artifact sections)

    private func presentation(_ json: String) throws -> DocumentPresentation {
        DocumentPresentation.make(document: try document(json), graph: nil)
    }

    @Test func artifactPathFactCarriesLocatorForPost007Docs() throws {
        let p = try presentation(Self.post007ArtifactJSON)
        let factsSection = try #require(
            p.section("artifact.facts"),
            "post-007 artifacts must not lose the Artifact facts section"
        )
        guard case .facts(let facts) = factsSection.content else {
            Issue.record("expected facts content")
            return
        }
        let pathFact = try #require(
            facts.first { $0.key == "path" },
            "post-007 artifacts must keep their Path fact (locator)"
        )
        #expect(pathFact.title == "Path")
        #expect(pathFact.value == "arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123")
        #expect(pathFact.style == .monospaced)
    }

    @Test func legacyArtifactPathStillRendersThePathFact() throws {
        let p = try presentation(Self.pre007ArtifactJSON)
        let factsSection = try #require(p.section("artifact.facts"))
        guard case .facts(let facts) = factsSection.content else {
            Issue.record("expected facts content")
            return
        }
        #expect(facts.first { $0.key == "path" }?.value == "/Users/dev/src/aglog/reports/report.csv")
    }

    @Test func artifactLocatorOutranksLegacyPathWhenBothDecode() throws {
        // The wire never carries both (MoveClassProperty), but the render
        // precedence is pinned: locator is the post-007 identity.
        let json = #"""
        {"@id":"Artifact/x","@type":"Artifact","locator":"arn:aws:s3:::bucket/key","path":"/legacy/path"}
        """#
        let p = try presentation(json)
        let factsSection = try #require(p.section("artifact.facts"))
        guard case .facts(let facts) = factsSection.content else {
            Issue.record("expected facts content")
            return
        }
        #expect(facts.first { $0.key == "path" }?.value == "arn:aws:s3:::bucket/key")
    }

    @Test func repositoryRenderingIsUnchangedByTheLocatorFact() throws {
        let p = try presentation(Self.repositoryJSON)
        #expect(p.sections.map(\.id) == ["repository.facts"])
        guard case .facts(let facts) = try #require(p.section("repository.facts")).content else {
            Issue.record("expected facts content")
            return
        }
        // Repository behavior preserved: name/remote facts, no Path fact.
        #expect(facts.map(\.key) == ["name", "remote"])
    }

    // MARK: - FR-21 research telemetry

    @Test func artifactTelemetryPathFieldCarriesLocator() throws {
        let doc = try document(Self.post007ArtifactJSON)
        let telemetry = ResearchTelemetry.fields(for: doc)
        let pathField = try #require(
            telemetry.first { $0.key == "path" },
            "FR-21 lists `locator` for artifacts — the telemetry Path field must survive the rename"
        )
        #expect(pathField.value == "arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123")
        #expect(pathField.referenceTarget == nil)
    }

    @Test func pre007ArtifactTelemetryKeepsLegacyPathValue() throws {
        let doc = try document(Self.pre007ArtifactJSON)
        let telemetry = ResearchTelemetry.fields(for: doc)
        #expect(telemetry.first { $0.key == "path" }?.value == "/Users/dev/src/aglog/reports/report.csv")
    }

    @Test func repositoryTelemetryStaysEmpty() throws {
        let doc = try document(Self.repositoryJSON)
        #expect(ResearchTelemetry.fields(for: doc).isEmpty)
    }

    // MARK: - Display title fallback

    @Test func artifactTitleFallsBackToLocatorWithoutLabelOrGraphNode() throws {
        let json = #"""
        {"@id":"Artifact/9f86d081884c7d65","@type":"Artifact","locator":"arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123"}
        """#
        let p = try presentation(json)
        #expect(p.title == "arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123")
    }
}
