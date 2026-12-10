import SwiftUI

/// Node type colors (spec FR-4/§5): 12 distinguishable app-semantic hues,
/// consistent app-wide, with light/dark variants — sourced from the asset
/// catalog. Asset lookup falls back to system semantic colors when the compiled
/// catalog is absent (SwiftPM test runs, previews in other bundles), so no
/// context ever renders an unresolvable color (and nothing here is hardcoded
/// RGB — fallbacks are system palette entries).
enum NodeTypeColor {
    /// FR-4: one color per node type. The asset name is the stable, consistent
    /// convention: `NodeType<NodeType rawValue>`.
    static func color(for type: NodeType) -> Color {
        if let resolved = assetColor(named: assetName(for: type)) { return resolved }
        return fallback(for: type)
    }

    static func assetName(for type: NodeType) -> String {
        "NodeType" + type.rawValue
    }

    /// System-palette fallbacks (matched in hue to the asset variants).
    /// Migration 008's four types: Provider = cyan (serving infrastructure),
    /// Model = mint, ModelUsage = brown (a runtime event), AgentHarness =
    /// gray (the tooling shell) — each distinguishable from the pre-existing
    /// eight hues (FR-4).
    static func fallback(for type: NodeType) -> Color {
        switch type {
        case .actor: .orange
        case .project: .teal
        case .session: .indigo
        case .activity: .blue
        case .knowledge: .purple
        case .concept: .green
        case .artifact: .pink
        case .repository: .yellow
        case .provider: .cyan
        case .model: .mint
        case .modelUsage: .brown
        case .agentHarness: .gray
        }
    }

    /// Resolves a named color from the compiled asset catalog, or `nil` when
    /// the catalog (or the name) is absent. Guarded per platform so the portable
    /// rendering code stays platform-neutral.
    private static func assetColor(named name: String) -> Color? {
        #if canImport(AppKit)
        if let nsColor = NSColor(named: name, bundle: .main) { return Color(nsColor: nsColor) }
        return nil
        #elseif canImport(UIKit)
        if let uiColor = UIColor(named: name, in: .main, compatibleWith: nil) {
            return Color(uiColor: uiColor)
        }
        return nil
        #else
        return nil
        #endif
    }
}

/// Edge colors (FR-4: "edge color MAY vary by rel") — grouped system colors
/// only. Lineage rels (`supersedes`, `parent`) render dashed. `co_mention`
/// (migration 004) renders with the undirected-affinity family — grouped
/// with `related_to`/`part_of`, solid: the spec calls it undirected
/// Project↔Project affinity (the changelog's "provenance edge" refers to
/// its write-time DERIVATION, not lineage rendering). `operated_by`
/// (migration 006) renders with the ACTOR family — grouped with
/// `actor`/`actors`, orange, solid: the spec calls it "the tenancy edge —
/// the human actor whose context an agent runs in", an Actor→Actor
/// ownership edge (agent = source, owner = target; DIRECTED, the
/// triple-direction rule holds — unlike co_mention's undirected affinity).
/// Solid because it is live tenancy, not history — "tenancy rides the
/// edge, never a re-mint" — so dashed stays lineage-only (`supersedes`,
/// `parent`). Migration 008: `instance_of` joins the actor family the same
/// way — "harness identity, not tenancy" is still Actor-subject identity,
/// orange and solid — while the three model-telemetry rels
/// (`provider`, `model`, `activity`) form one mint family: structural
/// usage edges, live provenance, never lineage. Migration 007's
/// `references` (object-graph attachment to artifacts) groups with
/// `produced` in the artifact-linkage family, pink and solid.
enum EdgeColor {
    static func color(for rel: LinkRel) -> Color {
        switch rel {
        case .actor, .actors, .operatedBy, .instanceOf: .orange
        case .project: .teal
        case .session, .parent: .indigo
        case .mentions, .about: .green
        case .produced, .references: .pink
        case .relatedTo, .partOf, .coMention: .blue
        case .discoveredIn: .purple
        case .supersedes: .red
        case .repository, .repositories: .yellow
        case .provider, .model, .activity: .mint
        }
    }

    /// Lineage edges draw dashed to distinguish them at a glance
    /// (`supersedes`, `parent` only — never `co_mention`, never
    /// `operated_by`: tenancy is live ownership, not history).
    static func isDashed(_ rel: LinkRel) -> Bool {
        rel == .supersedes || rel == .parent
    }
}

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
