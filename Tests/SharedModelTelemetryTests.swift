import Testing
import Foundation
import SwiftUI
@testable import Aglog

/// Migration 008 — shared Provider/Model/AgentHarness + per-use ModelUsage
/// (spec §3.2 "Migration 008" normative section).
///
/// The on-record production lesson (co_mention, then operated_by, then this
/// bump's baseline smoke): the client decodes `/graph` STRICTLY — ONE unknown
/// `node.type` or `link.rel` string rejects the ENTIRE payload and every
/// surface shows the load-failure banner. The enum extension therefore MUST
/// land in the same change as any contract re-vendor. These tests pin that:
/// a payload carrying the new node types + rels decodes, while a genuinely
/// unknown FUTURE type still fails loudly (a spec violation, not a banner).
@Suite("Migration 008 — shared model telemetry")
struct SharedModelTelemetryTests {
    // MARK: - Normative set gates (spec §3.2)

    @Test func nodeTypeSetMatchesSpec() {
        // "node.type ∈ {Actor, Project, Session, Activity, Knowledge, Concept,
        //  Artifact, Repository, Provider, Model, ModelUsage, AgentHarness}
        //  (normative set — 12 types)."
        #expect(NodeType.allCases.count == 12)
        for raw in ["Actor", "Project", "Session", "Activity", "Knowledge", "Concept",
                    "Artifact", "Repository", "Provider", "Model", "ModelUsage", "AgentHarness"] {
            #expect(NodeType(rawValue: raw) != nil, "missing NodeType \(raw)")
        }
    }

    @Test func linkRelSetMatchesSpec() {
        // 21 rels: "the existing session rel also renders ModelUsage→Session;
        //  provider, model, activity and instance_of are new in migration 008."
        #expect(LinkRel.allCases.count == 21)
        for raw in ["actor", "project", "session", "part_of", "mentions", "produced",
                    "related_to", "discovered_in", "about", "supersedes", "repository",
                    "repositories", "parent", "actors", "co_mention", "operated_by",
                    "references", "provider", "model", "activity", "instance_of"] {
            #expect(LinkRel(rawValue: raw) != nil, "missing LinkRel \(raw)")
        }
    }

    // MARK: - The pinned lesson: strict decode of the new types + rels

    /// The regression the lesson demands: a payload carrying every migration-008
    /// node type and rel decodes through the typed models — no banner.
    @Test func payloadCarryingMigration008TypesAndRelsDecodes() throws {
        let json = #"""
        {
          "nodes": [
            {"id": "Actor/kim/agent", "type": "Actor", "label": "agent", "instance_of": "AgentHarness/hermes"},
            {"id": "Session/s9", "type": "Session", "label": "session 2026-12-10"},
            {"id": "Activity/a9", "type": "Activity", "label": "run: eval pass"},
            {"id": "Provider/acme", "type": "Provider", "label": "Acme", "kind": "acme", "endpoint": "https://acme.example.com/v1"},
            {"id": "Model/acme/ultra", "type": "Model", "label": "ultra", "provider": "Provider/acme"},
            {"id": "ModelUsage/018447e9-a999-7d4c-b3f4-4a9c0e111111", "type": "ModelUsage", "label": "ultra", "model": "Model/acme/ultra", "session": "Session/s9", "at": "2026-12-10T10:00:00Z", "activity": "Activity/a9", "reasoning_level": "ultra-high"},
            {"id": "AgentHarness/hermes", "type": "AgentHarness", "label": "hermes"}
          ],
          "links": [
            {"source": "Model/acme/ultra", "target": "Provider/acme", "rel": "provider"},
            {"source": "ModelUsage/018447e9-a999-7d4c-b3f4-4a9c0e111111", "target": "Model/acme/ultra", "rel": "model"},
            {"source": "ModelUsage/018447e9-a999-7d4c-b3f4-4a9c0e111111", "target": "Session/s9", "rel": "session"},
            {"source": "ModelUsage/018447e9-a999-7d4c-b3f4-4a9c0e111111", "target": "Activity/a9", "rel": "activity"},
            {"source": "Actor/kim/agent", "target": "AgentHarness/hermes", "rel": "instance_of"}
          ]
        }
        """#
        let payload = try JSONDecoder().decode(GraphPayload.self, from: Data(json.utf8))
        #expect(payload.nodes.count == 7)
        #expect(payload.links.count == 5)

        // The new node payload fields materialize (spec §3.2 graph projection).
        let provider = try #require(payload.nodes.first { $0.type == .provider })
        #expect(provider.kind == "acme")
        #expect(provider.endpoint == "https://acme.example.com/v1")
        let model = try #require(payload.nodes.first { $0.type == .model })
        #expect(model.provider == "Provider/acme")
        let usage = try #require(payload.nodes.first { $0.type == .modelUsage })
        #expect(usage.model == "Model/acme/ultra")
        #expect(usage.session == "Session/s9")
        #expect(usage.activity == "Activity/a9")
        #expect(usage.at == "2026-12-10T10:00:00Z")
        #expect(usage.reasoningLevel == "ultra-high", "provider-specific free string, never an enum")
        let agent = try #require(payload.nodes.first { $0.type == .agentHarness })
        #expect(agent.label == "hermes")
        let actor = try #require(payload.nodes.first { $0.type == .actor })
        #expect(actor.instanceOf == "AgentHarness/hermes")

        // The new link rels decode with direction preserved.
        let rels = Set(payload.links.map(\.rel))
        #expect(rels == [.provider, .model, .session, .activity, .instanceOf])
    }

    /// The other half of the lesson: strictness itself stays — a FUTURE unknown
    /// node type is a spec violation and must fail loudly, not render blank.
    @Test func unknownFutureNodeTypeStillFailsLoudly() throws {
        let json = #"""
        {"nodes": [{"id": "Widget/w1", "type": "Widget", "label": "w1"}], "links": []}
        """#
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(GraphPayload.self, from: Data(json.utf8))
        }
    }

    @Test func unknownFutureLinkRelStillFailsLoudly() throws {
        let json = #"""
        {"nodes": [{"id": "Concept/c1", "type": "Concept", "label": "c1"}],
         "links": [{"source": "Concept/c1", "target": "Concept/c1", "rel": "hates"}]}
        """#
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(GraphPayload.self, from: Data(json.utf8))
        }
    }

    // MARK: - Fixture evidence: graph.json node payloads (spec §3.2 projection)

    @Test func graphFixtureMaterializesMigration008NodeFields() throws {
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph.json")

        // Provider: label = name plus optional endpoint/kind (never credentials).
        let azure = try #require(graph.nodes.first { $0.id == "Provider/azure" })
        #expect(azure.label == "Azure OpenAI")
        #expect(azure.kind == "azure")
        #expect(azure.endpoint == "https://azure.example.com/openai")
        let bare = try #require(graph.nodes.first { $0.id == "Provider/together" })
        #expect(bare.kind == nil)
        #expect(bare.endpoint == nil)

        // Model: label = name + materialized provider id — the (provider,
        // model) pair is the identity, so identical names don't collide.
        let gpt4openai = try #require(graph.nodes.first { $0.id == "Model/openai/gpt-4" })
        let gpt4azure = try #require(graph.nodes.first { $0.id == "Model/azure/gpt-4" })
        #expect(gpt4openai.label == "GPT-4")
        #expect(gpt4openai.provider == "Provider/openai")
        #expect(gpt4azure.provider == "Provider/azure")
        #expect(gpt4openai.id != gpt4azure.id)

        // ModelUsage: label = the model's name plus materialized model/
        // session/at, optional activity and reasoning_level; telemetry stays
        // OUT of the graph projection.
        let usage = try #require(graph.nodes.first {
            $0.id == "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571"
        })
        #expect(usage.label == "GPT-4")
        #expect(usage.model == "Model/openai/gpt-4")
        #expect(usage.session == "Session/s2")
        #expect(usage.at == "2026-11-29T12:10:00Z")
        #expect(usage.activity == "Activity/a3")
        #expect(usage.reasoningLevel == "high")
        let withoutReasoning = try #require(graph.nodes.first {
            $0.id == "ModelUsage/01a25c62-23c1-760b-b791-c4f294709993"
        })
        #expect(withoutReasoning.reasoningLevel == nil)

        // AgentHarness: label = name; shared across humans, not per-user.
        let harness = try #require(graph.nodes.first { $0.type == .agentHarness && $0.id == "AgentHarness/hermes" })
        #expect(harness.label == "hermes")

        // Actor.instance_of rides as a node field AND as the instance_of link.
        let agent = try #require(graph.nodes.first { $0.id == "Actor/jamie/hermes" })
        #expect(agent.instanceOf == "AgentHarness/hermes")
        let instances = graph.links.filter { $0.rel == .instanceOf }
        #expect(instances.count == 2)
        #expect(instances.allSatisfy { $0.target == "AgentHarness/hermes" })
        // Humans MUST NOT carry an instance_of edge (spec §3.2).
        let humanIDs = Set(graph.nodes.filter { $0.id == "Actor/jamie" || $0.id == "Actor/maria" }.map(\.id))
        #expect(!instances.contains { humanIDs.contains($0.source) })

        // Model relationships render ONLY through ModelUsage nodes: no direct
        // Session/Activity→Model edge exists anywhere in the payload.
        #expect(graph.links.allSatisfy { link in
            guard link.rel == .model else { return true }
            return graph.nodes.first { $0.id == link.source }?.type == .modelUsage
        })
    }

    // MARK: - Fixture evidence: project scoping (M008-AC-3)

    @Test func projectSharedGraphIncludesSharedNodesWithoutCrossProjectLeakage() throws {
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph-project-shared.json")
        let ids = Set(graph.nodes.map(\.id))
        #expect(graph.nodes.count == 24)

        // Shared nodes ride in-scope usages: s2's azure usage reaches the
        // shared Provider/azure and Model/azure/gpt-4 even though maria's
        // project also uses them.
        #expect(ids.contains("Provider/azure"))
        #expect(ids.contains("Model/azure/gpt-4"))

        // Another human's actors/sessions/activities/usages never appear.
        for leaked in ["Actor/maria", "Actor/maria/hermes", "Session/s3",
                      "AgentHarness/claude-code", "Provider/together", "Model/together/llama-4"] {
            #expect(!ids.contains(leaked), "cross-project leak: \(leaked)")
        }
        // Unlinked globals stay excluded until reached.
        #expect(!ids.contains("AgentHarness/claude-code"))

        // No dangling link in the scoped read (the 008 invariant).
        for link in graph.links {
            #expect(ids.contains(link.source), "dangling source \(link.source)")
            #expect(ids.contains(link.target), "dangling target \(link.target)")
        }
        // Only one instance_of edge: jamie's hermes is in scope, maria's is not.
        #expect(graph.links.filter { $0.rel == .instanceOf }.count == 1)
    }

    // MARK: - Fixture evidence: days-window payload scoping

    @Test func daysWindowGraphScopesUsagesBySessionAndActivityPresence() throws {
        let graph = try Fixtures.decode(GraphPayload.self, from: "graph-days-window.json")
        let ids = Set(graph.nodes.map(\.id))
        #expect(graph.nodes.count == 28)

        // The window drops out-of-window activities (a1, a2) and all
        // Knowledge; untyped nodes are not windowed.
        #expect(!ids.contains("Activity/a1"))
        #expect(!ids.contains("Activity/a2"))
        #expect(graph.nodes.allSatisfy { $0.type != .knowledge })

        // `days` is NOT applied to ModelUsage.at: the 2026-11-15 session-level
        // usage follows its IN-WINDOW session (s2 stays in the payload).
        #expect(ids.contains("ModelUsage/01a25c62-23c1-760b-b791-c4f1971be22c"))

        // An activity-linked usage whose activity fell out of the window is
        // EXCLUDED (its activity edge would dangle otherwise).
        #expect(!ids.contains("ModelUsage/01a25c62-23c1-760b-b791-c4f395ec991"))

        // No dangling link in the windowed read.
        for link in graph.links {
            #expect(ids.contains(link.source), "dangling source \(link.source)")
            #expect(ids.contains(link.target), "dangling target \(link.target)")
        }
        // Both usage activity edges render only when the activity is present:
        // a3 is in window, a1 is not, so exactly one activity edge remains.
        #expect(graph.links.filter { $0.rel == .activity }.count == 1)
    }

    // MARK: - Rendering families (FR-4: edges MAY vary by rel)

    @Test func structuralRelsRenderInFamiliesAndNeverDashed() {
        // instance_of is harness identity — an Actor-subject identity edge in
        // the ACTOR family, like operated_by (migration 006's precedent: the
        // family groups actor/actors/operated_by, orange, solid).
        #expect(EdgeColor.color(for: .instanceOf) == Color.orange)
        #expect(EdgeColor.color(for: .instanceOf) == EdgeColor.color(for: .actor))
        #expect(EdgeColor.color(for: .instanceOf) == EdgeColor.color(for: .operatedBy))
        #expect(!EdgeColor.isDashed(.instanceOf))

        // The three model-telemetry rels form one family (mint), solid —
        // structural usage edges, never lineage.
        for rel in [LinkRel.provider, .model, .activity] {
            #expect(EdgeColor.color(for: rel) == Color.mint, "\(rel.rawValue) must render mint")
            #expect(!EdgeColor.isDashed(rel), "\(rel.rawValue) must render solid")
        }
    }

    // MARK: - Kind grouping titles (group-by Kind, spec FR-4)

    @Test func migration008TypesCarryKindGroupTitles() {
        #expect(NodeType.provider.groupTitle == "Providers")
        #expect(NodeType.model.groupTitle == "Models")
        #expect(NodeType.modelUsage.groupTitle == "Model Usages")
        #expect(NodeType.agentHarness.groupTitle == "Agent Harnesses")
    }
}
