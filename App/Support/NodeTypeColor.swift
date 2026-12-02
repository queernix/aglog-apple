import SwiftUI

/// Node type colors (spec FR-4/§5): 8 distinguishable app-semantic hues,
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
/// only. Provenance/lineage rels render dashed.
enum EdgeColor {
    static func color(for rel: LinkRel) -> Color {
        switch rel {
        case .actor, .actors: .orange
        case .project: .teal
        case .session, .parent: .indigo
        case .mentions, .about: .green
        case .produced: .pink
        case .relatedTo, .partOf: .blue
        case .discoveredIn: .purple
        case .supersedes: .red
        case .repository, .repositories: .yellow
        }
    }

    /// Lineage/provenance edges draw dashed to distinguish them at a glance.
    static func isDashed(_ rel: LinkRel) -> Bool {
        rel == .supersedes || rel == .parent
    }
}

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
