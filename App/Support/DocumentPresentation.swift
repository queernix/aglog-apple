import Foundation

// MARK: - Presentation model (pure, no SwiftUI)

/// The inspector's type-aware document model. Built once per `/doc` +
/// `/graph` pair by `DocumentPresentationBuilder`; rendering lives in
/// `DocumentDetailViews.swift`. Unknown/future `@type` values deliberately
/// produce no typed sections so callers keep the established generic
/// `DocumentFields` / `DocumentReferences` fallback.
struct DocumentPresentation: Equatable, Sendable {
    struct Prose: Equatable, Sendable {
        enum Role: Equatable, Sendable {
            /// Full-width section headline (Activity summary, Concept label).
            case headline
            /// The document's primary claim (Knowledge statement).
            case prominent
            /// Wrapped body copy, newlines preserved.
            case body
        }

        let text: String
        let role: Role
    }

    struct Badge: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let value: String
    }

    struct Fact: Identifiable, Equatable, Sendable {
        enum Style: Equatable, Sendable {
            case text
            case monospaced
        }

        let key: String
        let title: String
        let value: String
        var style: Style = .text

        var id: String { key }
    }

    struct ReferenceItem: Identifiable, Equatable, Sendable {
        let targetID: String
        /// Graph-resolved human label, or the raw id when the payload does
        /// not contain the target (dangling endpoints are legal).
        let label: String

        var id: String { targetID }
    }

    struct ReferenceGroup: Identifiable, Equatable, Sendable {
        let title: String
        let references: [ReferenceItem]

        var id: String { title }
    }

    struct ListItem: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String?
        let badge: String?
        let count: Int?
    }

    struct IdentityItem: Identifiable, Equatable, Sendable {
        let handle: String
        let context: String?

        var id: String { "\(handle)|\(context ?? "")" }
    }

    struct NameItem: Identifiable, Equatable, Sendable {
        let name: String
        let validFrom: String?
        let validTo: String?

        var id: String { "\(name)|\(validFrom ?? "")|\(validTo ?? "")" }
    }

    struct CountItem: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let value: Int
    }

    struct Section: Identifiable, Equatable, Sendable {
        enum Content: Equatable, Sendable {
            case prose(Prose)
            case badges([Badge])
            case facts([Fact])
            case references([ReferenceGroup])
            case items([ListItem])
            case identities([IdentityItem])
            case names([NameItem])
            case counts([CountItem])
        }

        let id: String
        let title: String
        /// Optional collection size, rendered as a secondary count in the
        /// section header (Session activities, Actor sessions).
        let count: Int?
        let content: Content

        init(id: String, title: String, count: Int? = nil, content: Content) {
            self.id = id
            self.title = title
            self.count = count
            self.content = content
        }
    }

    let documentID: String
    let documentType: String
    let nodeType: NodeType?
    let typeTitle: String
    let title: String
    let sections: [Section]

    var isKnownType: Bool { nodeType != nil }

    func section(_ id: String) -> Section? {
        sections.first { $0.id == id }
    }

    static func make(document: AglogDocument, graph: GraphPayload?) -> DocumentPresentation {
        DocumentPresentationBuilder(document: document, graph: graph).build()
    }
}

// MARK: - Builder

private struct DocumentPresentationBuilder {
    let document: AglogDocument
    let graph: GraphPayload?
    let index: GraphIndex
    let nodeType: NodeType?
    let title: String

    init(document: AglogDocument, graph: GraphPayload?) {
        self.document = document
        self.graph = graph
        self.index = GraphIndex(graph)
        self.nodeType = NodeType(rawValue: document.type)
        self.title = Self.displayTitle(for: document, index: index)
    }

    func build() -> DocumentPresentation {
        let sections: [DocumentPresentation.Section]
        if let nodeType {
            switch nodeType {
            case .activity: sections = activitySections()
            case .knowledge: sections = knowledgeSections()
            case .session: sections = sessionSections()
            case .artifact: sections = artifactSections()
            case .concept: sections = conceptSections()
            case .actor: sections = actorSections()
            case .project: sections = projectSections()
            case .repository: sections = repositorySections()
            case .provider: sections = providerSections()
            case .model: sections = modelSections()
            case .modelUsage: sections = modelUsageSections()
            case .agentHarness: sections = agentHarnessSections()
            }
        } else {
            // Unknown/future @type: the view renders its existing generic
            // fields/references sections (no regression on additive schema).
            sections = []
        }
        return DocumentPresentation(
            documentID: document.id,
            documentType: document.type,
            nodeType: nodeType,
            typeTitle: nodeType?.rawValue ?? document.type,
            title: title,
            sections: sections
        )
    }

    // MARK: Per-type sections

    private func activitySections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        if let kind = nonEmpty(document.kind) {
            sections.append(.init(id: "activity.kind", title: "Kind", content: .badges([
                .init(id: "kind", label: "Kind", value: kind),
            ])))
        }
        if let summary = nonEmpty(document.summary) {
            sections.append(.init(id: "activity.summary", title: "Summary", content: .prose(
                .init(text: summary, role: .headline)
            )))
        }
        if let detail = nonEmpty(document.detail) {
            sections.append(.init(id: "activity.detail", title: "Detail", content: .prose(
                .init(text: detail, role: .body)
            )))
        }
        if let outcome = nonEmpty(document.outcome) {
            sections.append(.init(id: "activity.outcome", title: "Outcome", content: .badges([
                .init(id: "outcome", label: "Outcome", value: outcome),
            ])))
        }
        if let at = nonEmpty(document.at) {
            sections.append(.init(id: "activity.details", title: "Details", content: .facts([
                .init(key: "at", title: "At", value: at),
            ])))
        }

        let sessionID = firstNonEmpty([document.session]) ?? firstLinkTarget(from: document.id, rel: .session)
        let actors = nonEmptyArray(document.actors).isEmpty
            ? linkTargets(from: document.id, rel: .actors)
            : nonEmptyArray(document.actors)
        var projectIDs = [document.project].compactMap { nonEmpty($0) }
        if projectIDs.isEmpty, let sessionID {
            projectIDs = linkTargets(from: sessionID, rel: .project)
        }
        let mentions = nonEmptyArray(document.mentions).isEmpty
            ? linkTargets(from: document.id, rel: .mentions)
            : nonEmptyArray(document.mentions)
        let produced = nonEmptyArray(document.produced).isEmpty
            ? linkTargets(from: document.id, rel: .produced)
            : nonEmptyArray(document.produced)
        let parent = firstNonEmpty([document.partOf]) ?? firstLinkTarget(from: document.id, rel: .partOf)
        let related = nonEmptyArray(document.relatedTo).isEmpty
            ? linkTargets(from: document.id, rel: .relatedTo)
            : nonEmptyArray(document.relatedTo)

        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Actors", actors, to: &groups)
        appendGroup("Session", [sessionID].compactMap { $0 }, to: &groups)
        appendGroup("Project", projectIDs, to: &groups)
        groups.append(contentsOf: mentionGroups(mentions))
        appendGroup("Produced artifacts", produced, to: &groups)
        appendGroup("Parent", [parent].compactMap { $0 }, to: &groups)
        appendGroup("Related to", related, to: &groups)
        if let section = referencesSection("activity.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func knowledgeSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        if let statement = nonEmpty(document.statement) {
            sections.append(.init(id: "knowledge.statement", title: "Statement", content: .prose(
                .init(text: statement, role: .prominent)
            )))
        }
        if let detail = nonEmpty(document.detail) {
            sections.append(.init(id: "knowledge.detail", title: "Detail", content: .prose(
                .init(text: detail, role: .body)
            )))
        }
        if let at = nonEmpty(document.at) {
            sections.append(.init(id: "knowledge.details", title: "Details", content: .facts([
                .init(key: "at", title: "At", value: at),
            ])))
        }

        let about = nonEmptyArray(document.about).isEmpty
            ? linkTargets(from: document.id, rel: .about)
            : nonEmptyArray(document.about)
        let discoveredIn = firstNonEmpty([document.discoveredIn])
            ?? firstLinkTarget(from: document.id, rel: .discoveredIn)
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("About", about, to: &groups)
        appendGroup("Discovered in", [discoveredIn].compactMap { $0 }, to: &groups)
        appendGroup("Supersedes", supersedesChain(), to: &groups)
        if let section = referencesSection("knowledge.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func sessionSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        if let summary = nonEmpty(document.summary) {
            sections.append(.init(id: "session.summary", title: "Summary", content: .prose(
                .init(text: summary, role: .headline)
            )))
        }

        var facts: [DocumentPresentation.Fact] = []
        if let started = nonEmpty(document.startedAt) {
            facts.append(.init(key: "started_at", title: "Started", value: started))
        }
        if let ended = nonEmpty(document.endedAt) {
            facts.append(.init(key: "ended_at", title: "Ended", value: ended))
        }
        if let cwd = nonEmpty(document.cwd) {
            facts.append(.init(key: "cwd", title: "Working directory", value: cwd, style: .monospaced))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "session.facts", title: "Session", content: .facts(facts)))
        }

        let activityIDs = activityIDs(forSession: document.id)
        let activities = activityIDs.map { id in
            let node = index.node(id)
            return DocumentPresentation.ListItem(
                id: id,
                title: node?.label ?? id,
                subtitle: node?.at,
                badge: node?.kind ?? kindFromLabel(node?.label),
                count: nil
            )
        }
        if !activities.isEmpty {
            sections.append(.init(
                id: "session.activities",
                title: "Activities",
                count: activities.count,
                content: .items(activities)
            ))
        }

        var groups: [DocumentPresentation.ReferenceGroup] = []
        let actor = firstNonEmpty([document.actor])
            ?? firstLinkTarget(from: document.id, rel: .actor)
        let project = firstNonEmpty([document.project])
            ?? firstLinkTarget(from: document.id, rel: .project)
        let repository = firstNonEmpty([document.repository])
            ?? firstLinkTarget(from: document.id, rel: .repository)
        let parent = firstNonEmpty([document.parent])
            ?? firstLinkTarget(from: document.id, rel: .parent)
        appendGroup("Actor", [actor].compactMap { $0 }, to: &groups)
        appendGroup("Project", [project].compactMap { $0 }, to: &groups)
        appendGroup("Repository", [repository].compactMap { $0 }, to: &groups)
        appendGroup("Parent session", [parent].compactMap { $0 }, to: &groups)
        if let section = referencesSection("session.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func artifactSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        // Migration 007 renamed `Artifact.path` → `locator` (spec §3.2), so
        // the Path fact renders the locator first — the legacy `path` is the
        // pre-007 fallback. Repository docs keep `path` (unchanged below).
        if let path = nonEmpty(document.locator) ?? nonEmpty(document.path) {
            facts.append(.init(key: "path", title: "Path", value: path, style: .monospaced))
        }
        if let commit = nonEmpty(document.commit) {
            facts.append(.init(key: "commit", title: "Commit", value: commit, style: .monospaced))
        }
        if let at = nonEmpty(document.at) {
            facts.append(.init(key: "at", title: "At", value: at))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "artifact.facts", title: "Artifact", content: .facts(facts)))
        }

        let repository = firstNonEmpty([document.repository])
            ?? firstLinkTarget(from: document.id, rel: .repository)
        let producedBy = sortedActivityIDs(index.incoming(to: document.id, rel: .produced).map(\.source))
        let mentionedBy = sortedActivityIDs(index.incoming(to: document.id, rel: .mentions).map(\.source))
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Repository", [repository].compactMap { $0 }, to: &groups)
        appendGroup("Produced by", producedBy, to: &groups)
        appendGroup("Mentioned by", mentionedBy, to: &groups)
        if let section = referencesSection("artifact.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func conceptSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        if let label = nonEmpty(document.label) ?? nonEmpty(document.name) {
            sections.append(.init(id: "concept.label", title: "Label", content: .prose(
                .init(text: label, role: .headline)
            )))
        }
        if let description = nonEmpty(document.description) {
            sections.append(.init(id: "concept.description", title: "Description", content: .prose(
                .init(text: description, role: .body)
            )))
        }

        // Global discovery: deliberately do NOT scope these queries to a
        // project. The loaded graph payload is the universe.
        let mentionedBy = sortedActivityIDs(index.incoming(to: document.id, rel: .mentions).map(\.source))
        let knowledge = sortedKnowledgeIDs(index.incoming(to: document.id, rel: .about).map(\.source))
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Mentioned by", mentionedBy, to: &groups)
        appendGroup("Knowledge", knowledge, to: &groups)
        if let section = referencesSection("concept.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func actorSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        if let actorType = nonEmpty(document.actorType) {
            sections.append(.init(id: "actor.type", title: "Actor type", content: .badges([
                .init(id: "actor_type", label: "Actor type", value: actorType),
            ])))
        }

        // `/graph` materializes `{handle, context}` identity objects, while
        // `/doc` may carry only raw `IdentityEntry/...` references. Prefer the
        // graph node's materialized identities; never render a reference id as
        // a handle (empty handle == reference-only entry).
        let graphIdentities = (index.node(document.id)?.identities ?? [])
            .filter { !$0.handle.isEmpty }
        let documentIdentities = (document.identities ?? [])
            .filter { !$0.handle.isEmpty }
        let sourceIdentities = graphIdentities.isEmpty
            ? documentIdentities
            : graphIdentities
        let identities = sourceIdentities
            .map { DocumentPresentation.IdentityItem(handle: $0.handle, context: $0.context) }
        if !identities.isEmpty {
            sections.append(.init(
                id: "actor.identities",
                title: "Identities",
                count: identities.count,
                content: .identities(identities)
            ))
        }

        // Migration 008: harness identity — "the harness this agent actor runs"
        // (spec §3.2), distinct from tenancy. Humans never carry one.
        let instanceOf = firstNonEmpty([document.instanceOf])
            ?? firstLinkTarget(from: document.id, rel: .instanceOf)
        let operatedBy = firstNonEmpty([document.operatedBy])
            ?? firstLinkTarget(from: document.id, rel: .operatedBy)
        let operates = unique(index.incoming(to: document.id, rel: .operatedBy).map(\.source))
            .filter { isType($0, .actor) || idPrefix($0) == "Actor" }
            .sorted()
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Instance of", [instanceOf].compactMap { $0 }, to: &groups)
        appendGroup("Operated by", [operatedBy].compactMap { $0 }, to: &groups)
        appendGroup("Operates", operates, to: &groups)
        if let section = referencesSection("actor.references", groups) {
            sections.append(section)
        }

        let sessionIDs = actorSessionIDs()
        let sessions = sessionIDs.map { id in
            DocumentPresentation.ListItem(
                id: id,
                title: index.label(for: id) ?? id,
                subtitle: index.node(id)?.at,
                badge: nil,
                count: activityIDs(forSession: id).count
            )
        }
        if !sessions.isEmpty {
            sections.append(.init(
                id: "actor.sessions",
                title: "Sessions",
                count: sessions.count,
                content: .items(sessions)
            ))
        }
        return sections
    }

    private func projectSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        if let name = nonEmpty(document.name) ?? nonEmpty(document.label) {
            facts.append(.init(key: "name", title: "Name", value: name))
        }
        if let started = nonEmpty(document.startedAt) {
            facts.append(.init(key: "started_at", title: "Started", value: started))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "project.facts", title: "Project", content: .facts(facts)))
        }
        if let description = nonEmpty(document.description) {
            sections.append(.init(id: "project.description", title: "Description", content: .prose(
                .init(text: description, role: .body)
            )))
        }

        let names = (document.names ?? []).map {
            DocumentPresentation.NameItem(name: $0.name, validFrom: $0.validFrom, validTo: $0.validTo)
        }
        if !names.isEmpty {
            sections.append(.init(
                id: "project.names",
                title: "Name history",
                count: names.count,
                content: .names(names)
            ))
        }

        let sessionIDs = projectSessionIDs()
        let activityCount = sessionIDs.reduce(0) { $0 + activityIDs(forSession: $1).count }
        sections.append(.init(
            id: "project.counts",
            title: "Activity",
            content: .counts([
                .init(id: "sessions", title: "Sessions", value: sessionIDs.count),
                .init(id: "activities", title: "Activities", value: activityCount),
            ])
        ))

        let repositories = nonEmptyArray(document.repositories).isEmpty
            ? linkTargets(from: document.id, rel: .repositories)
            : nonEmptyArray(document.repositories)
        var actors = nonEmptyArray(document.actors)
        for sessionID in sessionIDs {
            actors.append(contentsOf: linkTargets(from: sessionID, rel: .actor))
        }
        actors.append(contentsOf: linkTargets(from: document.id, rel: .actors))
        actors = unique(actors)
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Repositories", repositories, to: &groups)
        appendGroup("Actors", actors, to: &groups)
        if let section = referencesSection("project.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func repositorySections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        if let name = nonEmpty(document.name) ?? nonEmpty(document.label) {
            facts.append(.init(key: "name", title: "Name", value: name))
        }
        if let remote = nonEmpty(document.remote) {
            facts.append(.init(key: "remote", title: "Remote", value: remote))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "repository.facts", title: "Repository", content: .facts(facts)))
        }

        var projectIDs = [document.project].compactMap { nonEmpty($0) }
        projectIDs.append(contentsOf: nonEmptyArray(document.repositories))
        projectIDs.append(contentsOf: index.incoming(to: document.id, rel: .repositories).map(\.source))
        projectIDs = unique(projectIDs).filter { isType($0, .project) || idPrefix($0) == "Project" }
        var artifactIDs = index.incoming(to: document.id, rel: .repository).map(\.source)
        artifactIDs = unique(artifactIDs).filter { isType($0, .artifact) || idPrefix($0) == "Artifact" }
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Projects", projectIDs, to: &groups)
        appendGroup("Artifacts", artifactIDs, to: &groups)
        if let section = referencesSection("repository.references", groups) {
            sections.append(section)
        }
        return sections
    }

    // MARK: Migration 008 sections (Provider, Model, ModelUsage, AgentHarness)

    private func providerSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        if let name = nonEmpty(document.name) ?? nonEmpty(document.label) {
            facts.append(.init(key: "name", title: "Name", value: name))
        }
        // Non-secret absolute URL (spec §3.2 — credentials are never stored).
        if let endpoint = nonEmpty(document.endpoint) {
            facts.append(.init(key: "endpoint", title: "Endpoint", value: endpoint, style: .monospaced))
        }
        if let kind = nonEmpty(document.kind) {
            facts.append(.init(key: "kind", title: "Kind", value: kind))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "provider.facts", title: "Provider", content: .facts(facts)))
        }

        let servedModels = unique(index.incoming(to: document.id, rel: .provider).map(\.source))
            .filter { isType($0, .model) || idPrefix($0) == "Model" }
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Models", servedModels, to: &groups)
        if let section = referencesSection("provider.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func modelSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        if let name = nonEmpty(document.name) ?? nonEmpty(document.label) {
            facts.append(.init(key: "name", title: "Name", value: name))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "model.facts", title: "Model", content: .facts(facts)))
        }

        let provider = firstNonEmpty([document.provider])
            ?? firstLinkTarget(from: document.id, rel: .provider)
        // A model's sessions derive ONLY through ModelUsage records (spec
        // §3.2): "there is no direct Session → Model binding". Same reasoning
        // as the other graph derivations: ride the materialized node field,
        // fall back to the link.
        let usageIDs = index.incoming(to: document.id, rel: .model).map(\.source)
        let sessionIDs = usageIDs.map { usage in
            index.node(usage)?.session ?? firstLinkTarget(from: usage, rel: .session)
        }
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Provider", [provider].compactMap { $0 }, to: &groups)
        appendGroup("Used in sessions", unique(sessionIDs.compactMap { nonEmpty($0) }).sorted(), to: &groups)
        if let section = referencesSection("model.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func modelUsageSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        // Provider-specific free string (spec §3.2) — rendered verbatim, never
        // normalized; absent when unknown.
        if let reasoningLevel = nonEmpty(document.reasoningLevel) {
            facts.append(.init(key: "reasoning_level", title: "Reasoning level", value: reasoningLevel))
        }
        if let at = nonEmpty(document.at) {
            facts.append(.init(key: "at", title: "At", value: at))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "modelusage.details", title: "Details", content: .facts(facts)))
        }

        let model = firstNonEmpty([document.model])
            ?? firstLinkTarget(from: document.id, rel: .model)
        let session = firstNonEmpty([document.session])
            ?? firstLinkTarget(from: document.id, rel: .session)
        let activity = firstNonEmpty([document.activity])
            ?? firstLinkTarget(from: document.id, rel: .activity)
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Model", [model].compactMap { $0 }, to: &groups)
        appendGroup("Session", [session].compactMap { $0 }, to: &groups)
        appendGroup("Activity", [activity].compactMap { $0 }, to: &groups)
        if let section = referencesSection("modelusage.references", groups) {
            sections.append(section)
        }
        return sections
    }

    private func agentHarnessSections() -> [DocumentPresentation.Section] {
        var sections: [DocumentPresentation.Section] = []
        var facts: [DocumentPresentation.Fact] = []
        if let name = nonEmpty(document.name) ?? nonEmpty(document.label) {
            facts.append(.init(key: "name", title: "Name", value: name))
        }
        if !facts.isEmpty {
            sections.append(.init(id: "agentharness.facts", title: "Agent harness", content: .facts(facts)))
        }

        // Harnesses are shared across humans (spec §3.2) — the instances list
        // is every in-payload actor whose instance_of reaches this harness.
        let instances = unique(index.incoming(to: document.id, rel: .instanceOf).map(\.source))
            .filter { isType($0, .actor) || idPrefix($0) == "Actor" }
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Instances", instances, to: &groups)
        if let section = referencesSection("agentharness.references", groups) {
            sections.append(section)
        }
        return sections
    }

    // MARK: Graph derivations

    /// Activity ids for a session, using both the normative graph `session`
    /// link and the richer additive `node.session` field when present.
    private func activityIDs(forSession sessionID: String) -> [String] {
        var ids = index.incoming(to: sessionID, rel: .session).map(\.source)
        ids.append(contentsOf: index.nodes.filter {
            $0.type == .activity && $0.session == sessionID
        }.map(\.id))
        ids = unique(ids).filter { isType($0, .activity) || idPrefix($0) == "Activity" }
        return sortActivityIDs(ids)
    }

    private func sortedActivityIDs(_ ids: [String]) -> [String] {
        let filtered = unique(ids).filter { isType($0, .activity) || idPrefix($0) == "Activity" }
        return sortActivityIDs(filtered)
    }

    private func sortActivityIDs(_ ids: [String]) -> [String] {
        ids.sorted { lhs, rhs in
            let lhsNode = index.node(lhs)
            let rhsNode = index.node(rhs)
            if let lhsAt = lhsNode?.at, let rhsAt = rhsNode?.at, lhsAt != rhsAt {
                return lhsAt < rhsAt
            }
            if lhsNode?.at != nil, rhsNode?.at == nil { return true }
            if lhsNode?.at == nil, rhsNode?.at != nil { return false }
            return lhs < rhs
        }
    }

    private func sortedKnowledgeIDs(_ ids: [String]) -> [String] {
        unique(ids)
            .filter { isType($0, .knowledge) || idPrefix($0) == "Knowledge" }
            .sorted()
    }

    private func actorSessionIDs() -> [String] {
        var ids = index.incoming(to: document.id, rel: .actor).map(\.source)
        ids.append(contentsOf: index.incoming(to: document.id, rel: .actors).map(\.source))
        return unique(ids)
            .filter { isType($0, .session) || idPrefix($0) == "Session" }
            .sorted()
    }

    private func projectSessionIDs() -> [String] {
        unique(index.incoming(to: document.id, rel: .project).map(\.source))
            .filter { isType($0, .session) || idPrefix($0) == "Session" }
            .sorted()
    }

    private func supersedesChain() -> [String] {
        var chain: [String] = []
        var seen: Set<String> = [document.id]
        var next = firstNonEmpty([document.supersedes])
            ?? firstLinkTarget(from: document.id, rel: .supersedes)
        while let id = next, !seen.contains(id) {
            chain.append(id)
            seen.insert(id)
            next = firstLinkTarget(from: id, rel: .supersedes)
        }
        return chain
    }

    // MARK: Section/reference helpers

    private func referencesSection(
        _ id: String,
        _ groups: [DocumentPresentation.ReferenceGroup]
    ) -> DocumentPresentation.Section? {
        guard !groups.isEmpty else { return nil }
        return .init(id: id, title: "References", content: .references(groups))
    }

    private func appendGroup(
        _ title: String,
        _ ids: [String],
        to groups: inout [DocumentPresentation.ReferenceGroup]
    ) {
        let refs = unique(ids).map { reference($0) }
        guard !refs.isEmpty else { return }
        groups.append(.init(title: title, references: refs))
    }

    private func mentionGroups(_ ids: [String]) -> [DocumentPresentation.ReferenceGroup] {
        var concepts: [String] = []
        var artifacts: [String] = []
        var projects: [String] = []
        var other: [String] = []
        for id in unique(ids) {
            switch index.type(for: id) ?? inferredType(from: id) {
            case .concept?: concepts.append(id)
            case .artifact?: artifacts.append(id)
            case .project?: projects.append(id)
            default: other.append(id)
            }
        }
        var groups: [DocumentPresentation.ReferenceGroup] = []
        appendGroup("Mentions (Concepts)", concepts, to: &groups)
        appendGroup("Mentions (Artifacts)", artifacts, to: &groups)
        appendGroup("Mentions (Projects)", projects, to: &groups)
        appendGroup("Mentions (Other)", other, to: &groups)
        return groups
    }

    private func reference(_ id: String) -> DocumentPresentation.ReferenceItem {
        .init(targetID: id, label: index.label(for: id) ?? (id == document.id ? title : id))
    }

    private func firstLinkTarget(from id: String, rel: LinkRel) -> String? {
        index.outgoing(from: id, rel: rel).first?.target
    }

    private func linkTargets(from id: String, rel: LinkRel) -> [String] {
        unique(index.outgoing(from: id, rel: rel).map(\.target))
    }

    private func isType(_ id: String, _ type: NodeType) -> Bool {
        index.type(for: id) == type
    }

    private func idPrefix(_ id: String) -> String? {
        id.split(separator: "/", maxSplits: 1).first.map(String.init)
    }

    private func inferredType(from id: String) -> NodeType? {
        idPrefix(id).flatMap(NodeType.init(rawValue:))
    }

    private func kindFromLabel(_ label: String?) -> String? {
        guard let label, let colon = label.firstIndex(of: ":") else { return nil }
        let kind = String(label[..<colon])
        return kind.isEmpty ? nil : kind
    }

    private static func displayTitle(for document: AglogDocument, index: GraphIndex) -> String {
        let candidates: [String?]
        switch NodeType(rawValue: document.type) {
        case .activity: candidates = [document.summary, document.label, index.label(for: document.id)]
        case .knowledge: candidates = [document.statement, document.label, index.label(for: document.id)]
        case .concept: candidates = [document.label, document.name, index.label(for: document.id)]
        case .actor: candidates = [document.name, document.label, index.label(for: document.id)]
        case .project: candidates = [document.name, document.label, index.label(for: document.id)]
        case .repository: candidates = [document.name, document.label, index.label(for: document.id)]
        case .artifact: candidates = [document.label, document.name, index.label(for: document.id), document.locator, document.path]
        case .session: candidates = [document.summary, document.label, index.label(for: document.id)]
        case .provider: candidates = [document.name, document.label, index.label(for: document.id)]
        case .model: candidates = [document.name, document.label, index.label(for: document.id)]
        case .agentHarness: candidates = [document.name, document.label, index.label(for: document.id)]
        // A usage is one use of one model — its display name is the used
        // model's graph label (the /graph projection guarantees it).
        case .modelUsage: candidates = [document.model.flatMap { index.label(for: $0) }, document.label, index.label(for: document.id)]
        case nil: candidates = [document.label, document.name, document.summary, document.statement, document.path]
        }
        return candidates.compactMap { value in
            guard let value, !value.isEmpty else { return nil }
            return value
        }.first ?? document.id
    }
}

// MARK: - Graph lookup

private struct GraphIndex {
    let nodes: [GraphNode]
    let links: [GraphLink]
    private let nodesByID: [String: GraphNode]

    init(_ payload: GraphPayload?) {
        self.nodes = payload?.nodes ?? []
        self.links = payload?.links ?? []
        var byID: [String: GraphNode] = [:]
        for node in nodes where byID[node.id] == nil {
            byID[node.id] = node
        }
        self.nodesByID = byID
    }

    func node(_ id: String) -> GraphNode? {
        nodesByID[id]
    }

    func label(for id: String) -> String? {
        guard let label = nodesByID[id]?.label, !label.isEmpty else { return nil }
        return label
    }

    func type(for id: String) -> NodeType? {
        nodesByID[id]?.type
    }

    func outgoing(from id: String, rel: LinkRel) -> [GraphLink] {
        links.filter { $0.source == id && $0.rel == rel }
    }

    func incoming(to id: String, rel: LinkRel) -> [GraphLink] {
        links.filter { $0.target == id && $0.rel == rel }
    }
}

// MARK: - Small pure helpers

private func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

private func nonEmptyArray(_ values: [String]?) -> [String] {
    (values ?? []).filter { !$0.isEmpty }
}

private func firstNonEmpty(_ values: [String?]) -> String? {
    values.compactMap(nonEmpty).first
}

private func unique(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    for value in values where !value.isEmpty && !seen.contains(value) {
        seen.insert(value)
        result.append(value)
    }
    return result
}