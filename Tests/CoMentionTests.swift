import Testing
import Foundation
import SwiftUI
@testable import Aglog

/// `co_mention` — the 15th normative `link.rel` (migration 004, spec §3.2):
/// Project↔Project affinity derived at write time when ONE write (an
/// Activity's `mentions` or a Knowledge's `about`) references 2+ existing
/// projects. Clients SHOULD render it as undirected affinity — the canonical
/// smaller-id→larger-id direction is a storage detail, not a flow direction.
///
/// The regression this suite gates: before `LinkRel` carried the case, ANY
/// /graph payload containing a co_mention link failed the whole fetch
/// (`DecodingError.dataCorrupted` → the "Couldn't load the graph" banner).
@Suite("Co-mention edges (migration 004)")
struct CoMentionTests {
    /// Live-shaped /graph payload: two projects co-mentioned in one write
    /// (canonical direction: the lexicographically smaller project id is the
    /// source), plus an ordinary session→project edge alongside it.
    private static let payload = #"{"nodes":[{"id":"Project/beta","type":"Project","label":"beta"},{"id":"Project/xdmod","type":"Project","label":"xdmod"},{"id":"Session/s1","type":"Session","label":"s1"}],"links":[{"source":"Session/s1","target":"Project/beta","rel":"project"},{"source":"Project/beta","target":"Project/xdmod","rel":"co_mention"}]}"#

    @Test func graphPayloadWithCoMentionLinkDecodes() throws {
        // RED gate: against the pre-migration-004 enum this exact payload threw
        // DecodingError.dataCorrupted ("Cannot initialize LinkRel from invalid
        // String value co_mention"), failing the entire graph fetch.
        let graph = try JSONDecoder().decode(GraphPayload.self, from: Data(Self.payload.utf8))
        #expect(graph.nodes.count == 3)
        #expect(graph.links.count == 2)

        let coMention = try #require(graph.links.last)
        #expect(coMention.rel == .coMention)
        // The canonical storage direction (smaller id → larger id) decodes
        // verbatim; rendering treats the edge as undirected (spec §3.2).
        #expect(coMention.source == "Project/beta")
        #expect(coMention.target == "Project/xdmod")

        // The rest of the payload decodes alongside the new rel.
        let project = try #require(graph.links.first)
        #expect(project.rel == .project)
        #expect(project.source == "Session/s1")
        #expect(project.target == "Project/beta")

        // The normative set is 21 rels (spec §3.2: + co_mention at migration
        // 004, + operated_by at migration 006, + the four structural 008 rels).
        #expect(LinkRel.allCases.count == 21)
        #expect(LinkRel(rawValue: "co_mention") == .coMention)
    }

    @Test func coMentionRendersAsUndirectedAffinity() {
        // Spec §3.2 co-mention edge rule: undirected Project↔Project affinity —
        // the undirected-affinity family grouping (blue, with related_to and
        // part_of), and NOT dashed (dashed is lineage only: supersedes/parent).
        #expect(EdgeColor.color(for: .coMention) == Color.blue)
        #expect(EdgeColor.color(for: .coMention) == EdgeColor.color(for: .relatedTo))
        #expect(EdgeColor.color(for: .coMention) == EdgeColor.color(for: .partOf))
        #expect(!EdgeColor.isDashed(.coMention))
    }
}
