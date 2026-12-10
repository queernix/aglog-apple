import SwiftUI

/// Type-aware, native-Form document sections for Tier 2 (docked inspector)
/// and Tier 3 (pop-out panel). The content model is the pure
/// `DocumentPresentation`; this file is rendering only.
///
/// Layout rules:
/// - standard `Form`/`Section`/system fonts; no custom panel or section
///   backgrounds/materials,
/// - long prose and paths are leading-aligned, full-width, selectable,
///   unbounded (no `lineLimit`), and preserve embedded newlines,
/// - monospaced type is reserved for identifiers/paths,
/// - references drill through the same `InspectorModel.drill(to:)` path as
///   the legacy generic renderer.
struct DocumentTypeDetailView: View {
    let presentation: DocumentPresentation
    let onDrill: (String) -> Void

    var body: some View {
        ForEach(presentation.sections) { section in
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    sectionContent(section)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("inspector.section.\(section.id)")
            } header: {
                sectionHeader(section)
            }
        }
    }

    private func sectionHeader(_ section: DocumentPresentation.Section) -> some View {
        HStack(spacing: 6) {
            Text(section.title)
            if let count = section.count {
                Text("\(count)")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(count) items")
            }
        }
    }

    @ViewBuilder
    private func sectionContent(_ section: DocumentPresentation.Section) -> some View {
        switch section.content {
        case .prose(let prose):
            proseView(prose, sectionID: section.id)
        case .badges(let badges):
            badgesView(badges)
        case .facts(let facts):
            factsView(facts, sectionID: section.id)
        case .references(let groups):
            referencesView(groups)
        case .items(let items):
            itemsView(items, sectionID: section.id)
        case .identities(let identities):
            identitiesView(identities)
        case .names(let names):
            namesView(names)
        case .counts(let counts):
            countsView(counts)
        }
    }

    // MARK: Prose

    private func proseView(_ prose: DocumentPresentation.Prose, sectionID: String) -> some View {
        Text(prose.text)
            .font(proseFont(prose.role))
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("inspector.text.\(sectionID)")
    }

    private func proseFont(_ role: DocumentPresentation.Prose.Role) -> Font {
        switch role {
        case .headline: .headline
        case .prominent: .title3.weight(.semibold)
        case .body: .body
        }
    }

    // MARK: Badges

    private func badgesView(_ badges: [DocumentPresentation.Badge]) -> some View {
        HStack(spacing: 8) {
            ForEach(badges) { badge in
                Text(badge.value)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(badgeColor(badge))
                    .overlay(Capsule().stroke(badgeColor(badge).opacity(0.55), lineWidth: 1))
                    .accessibilityIdentifier("inspector.badge.\(badge.id)")
                    .accessibilityLabel("\(badge.label): \(badge.value)")
            }
            Spacer(minLength: 0)
        }
    }

    private func badgeColor(_ badge: DocumentPresentation.Badge) -> Color {
        switch badge.id {
        case "outcome":
            switch badge.value.lowercased() {
            case "ok", "success", "succeeded", "passed": .green
            case "error", "failed", "failure": .red
            default: .orange
            }
        case "actor_type": NodeTypeColor.color(for: .actor)
        default:
            presentation.nodeType.map(NodeTypeColor.color(for:)) ?? .accentColor
        }
    }

    // MARK: Facts (label above a full-width value)

    private func factsView(_ facts: [DocumentPresentation.Fact], sectionID: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(facts) { fact in
                VStack(alignment: .leading, spacing: 3) {
                    Text(fact.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(fact.value)
                        .font(fact.style == .monospaced ? .system(.body, design: .monospaced) : .body)
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("inspector.fact.\(sectionID).\(fact.key)")
                }
            }
        }
    }

    // MARK: References (grouped by relationship)

    private func referencesView(_ groups: [DocumentPresentation.ReferenceGroup]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 5) {
                    Text(group.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(group.references) { reference in
                        Button {
                            onDrill(reference.targetID)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(reference.label)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("inspector.reference.\(group.id).\(reference.targetID)")
                        .accessibilityLabel("\(group.title) reference, \(reference.targetID)")
                        .help("Open \(reference.targetID)")
                    }
                }
            }
        }
    }

    // MARK: Activity/session rows

    private func itemsView(_ items: [DocumentPresentation.ListItem], sectionID: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                Button {
                    onDrill(item.id)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let badge = item.badge {
                            Text(badge)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(presentation.nodeType.map(NodeTypeColor.color(for:)) ?? .accentColor)
                                .overlay(
                                    Capsule().stroke(
                                        (presentation.nodeType.map(NodeTypeColor.color(for:)) ?? .accentColor).opacity(0.55),
                                        lineWidth: 1
                                    )
                                )
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let subtitle = item.subtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        if let count = item.count {
                            Text("\(count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("\(count) activities")
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("inspector.item.\(sectionID).\(item.id)")
                .accessibilityLabel(itemAccessibilityLabel(item))
                .help("Open \(item.id)")
            }
        }
    }

    private func itemAccessibilityLabel(_ item: DocumentPresentation.ListItem) -> String {
        var parts = [item.title]
        if let badge = item.badge { parts.append(badge) }
        if let count = item.count { parts.append("\(count) activities") }
        return parts.joined(separator: ", ")
    }

    // MARK: Actor identities

    private func identitiesView(_ identities: [DocumentPresentation.IdentityItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(identities) { identity in
                LabeledContent {
                    Text(identity.context ?? "—")
                        .foregroundStyle(identity.context == nil ? .tertiary : .secondary)
                        .textSelection(.enabled)
                } label: {
                    Text(identity.handle)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("inspector.identity.\(identity.handle)")
                }
                .accessibilityIdentifier("inspector.identity.row.\(identity.handle)")
            }
        }
    }

    // MARK: Project name history

    private func namesView(_ names: [DocumentPresentation.NameItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(names) { name in
                VStack(alignment: .leading, spacing: 3) {
                    Text(name.name)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if name.validFrom != nil || name.validTo != nil {
                        Text(validityText(name))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func validityText(_ name: DocumentPresentation.NameItem) -> String {
        switch (name.validFrom, name.validTo) {
        case let (from?, to?): "Valid \(from) – \(to)"
        case let (from?, nil): "Valid from \(from)"
        case let (nil, to?): "Valid until \(to)"
        case (nil, nil): ""
        }
    }

    // MARK: Counts

    private func countsView(_ counts: [DocumentPresentation.CountItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(counts) { count in
                LabeledContent(count.title) {
                    Text("\(count.value)")
                        .textSelection(.enabled)
                        .accessibilityIdentifier("inspector.count.\(count.id)")
                }
            }
        }
    }
}

/// Node-type glyphs for the inspector identity section. Kept beside the
/// renderer so both tiers share exactly the same symbol vocabulary.
enum NodeTypeIcon {
    static func symbol(for type: NodeType) -> String {
        switch type {
        case .actor: "person.crop.circle"
        case .project: "folder"
        case .session: "clock.arrow.circlepath"
        case .activity: "bolt.circle"
        case .knowledge: "lightbulb"
        case .concept: "tag"
        case .artifact: "doc"
        case .repository: "externaldrive"
        case .provider: "server.rack"
        case .model: "cpu"
        case .modelUsage: "gauge"
        case .agentHarness: "terminal"
        }
    }
}