import Testing
import Foundation
import SwiftUI
@testable import Aglog

/// `operated_by` — the 16th normative `link.rel` (migration 006, spec §3.2):
/// tenancy — the human actor whose context an agent runs in. DIRECTED
/// Actor→Actor: the agent is the source, the human owner the target, so the
/// triple-direction rule holds (unlike co_mention's undirected affinity).
///
/// The regression this suite gates: before `LinkRel` carried the case, ANY
/// /graph payload containing an operated_by link failed the whole fetch
/// (`DecodingError.dataCorrupted` → the "Couldn't load the graph" banner) —
/// the co_mention bug class (aa4bf49), one migration later.
@Suite("Operated-by tenancy edges (migration 006)")
struct OperatedByTests {
    /// Live-shaped /graph payload: an agent actor operated by its human
    /// owner (directed: agent = source, owner = target), plus an ordinary
    /// session→project edge alongside it. The Actor nodes also carry the
    /// migration-006 NODE fields (`identities`, `operated_by`) — unknown keys
    /// to `GraphNode` by design (spec §3.1 additive tolerance; the inspector
    /// display of identities/operated_by is a queued feature).
    private static let payload = #"{"nodes":[{"id":"Actor/hermes","type":"Actor","label":"hermes","identities":[{"handle":"glm","context":"model"}],"operated_by":"Actor/jamie"},{"id":"Actor/jamie","type":"Actor","label":"jamie"},{"id":"Project/xdmod","type":"Project","label":"xdmod"},{"id":"Session/s1","type":"Session","label":"s1"}],"links":[{"source":"Actor/hermes","target":"Actor/jamie","rel":"operated_by"},{"source":"Session/s1","target":"Project/xdmod","rel":"project"}]}"#

    @Test func graphPayloadWithOperatedByLinkDecodes() throws {
        // RED gate: against the pre-migration-006 enum this exact payload
        // threw DecodingError.dataCorrupted ("Cannot initialize LinkRel from
        // invalid String value operated_by", path links[0].rel), failing the
        // entire graph fetch — the user's fresh build against the live
        // daemon, dead graph screen.
        let graph = try JSONDecoder().decode(GraphPayload.self, from: Data(Self.payload.utf8))
        #expect(graph.nodes.count == 4)
        #expect(graph.links.count == 2)

        let tenancy = try #require(graph.links.first)
        #expect(tenancy.rel == .operatedBy)
        // Directed tenancy (spec §3.2): the agent is the source, the human
        // owner the target — the triple-direction rule holds; the wire
        // direction decodes verbatim.
        #expect(tenancy.source == "Actor/hermes")
        #expect(tenancy.target == "Actor/jamie")

        // The rest of the payload decodes alongside the new rel.
        let project = try #require(graph.links.last)
        #expect(project.rel == .project)
        #expect(project.source == "Session/s1")
        #expect(project.target == "Project/xdmod")

        // The migration-006 node fields ride as unknown keys: the Actor
        // node itself still decodes through the frozen id/type/label shape.
        let agent = try #require(graph.nodes.first { $0.id == "Actor/hermes" })
        #expect(agent.type == .actor)
        #expect(agent.label == "hermes")

        // The normative set is 21 rels (spec §3.2, + operated_by, + the four
        // structural migration-008 rels).
        #expect(LinkRel.allCases.count == 21)
        #expect(LinkRel(rawValue: "operated_by") == .operatedBy)
    }

    @Test func operatedByRendersWithTheActorFamilySolid() {
        // Spec §3.2 tenancy wording: "the tenancy edge — the human actor
        // whose context an agent runs in" — an Actor→Actor ownership edge,
        // so it groups with the actor family (.actor/.actors, orange: the
        // "who is the human behind this" edges). Solid, NOT dashed: live
        // tenancy, not history — "tenancy rides the edge, never a re-mint"
        // — and dashed stays lineage-only (supersedes/parent).
        #expect(EdgeColor.color(for: .operatedBy) == Color.orange)
        #expect(EdgeColor.color(for: .operatedBy) == EdgeColor.color(for: .actor))
        #expect(EdgeColor.color(for: .operatedBy) == EdgeColor.color(for: .actors))
        #expect(!EdgeColor.isDashed(.operatedBy))
    }
}
