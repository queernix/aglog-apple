import Foundation
import Observation

// MARK: - Pure document-field extraction (unit-tested)

/// A clickable reference inside a document (FR-2): display field name + the
/// referenced aglog id.
struct DocumentReference: Identifiable, Hashable, Sendable {
    /// Human-facing field title (e.g. "Session", "Mentions").
    let field: String
    /// The referenced aglog document id.
    let target: String

    var id: String { "\(field)|\(target)" }
}

/// FR-2 reference extraction: every schema reference field on a raw document,
/// in a fixed display order. FR-21 placement: the telemetry-owned keys
/// (Session.parent, Artifact.repository) are deliberately NOT emitted here —
/// they render only in the inspector's Research telemetry section.
enum DocumentReferences {
    static func references(in doc: AglogDocument) -> [DocumentReference] {
        var refs: [DocumentReference] = []

        // Single-valued references, in display order.
        let single: [(field: String, value: String?)] = [
            ("Actor", doc.actor),
            ("Project", doc.project),
            ("Session", doc.session),
            ("Parent", doc.parent == nil || doc.type == "Session" ? nil : doc.parent),
            ("Repository", doc.repository == nil || doc.type == "Artifact" ? nil : doc.repository),
            ("Part of", doc.partOf),
            ("Discovered in", doc.discoveredIn),
            ("Supersedes", doc.supersedes),
        ]
        for entry in single {
            if let value = entry.value { refs.append(DocumentReference(field: entry.field, target: value)) }
        }

        // Set-valued references, in display order (array order is normative).
        let sets: [(field: String, values: [String]?)] = [
            ("Mentions", doc.mentions),
            ("Produced", doc.produced),
            ("Related to", doc.relatedTo),
            ("About", doc.about),
            ("Repositories", doc.repositories),
            ("Actors", doc.actors),
        ]
        for entry in sets {
            for value in entry.values ?? [] {
                refs.append(DocumentReference(field: entry.field, target: value))
            }
        }
        return refs
    }
}

/// FR-21: research/provenance telemetry — inspector-only. These fields are
/// deliberately NOT rendered in the default Graph/Timeline/Knowledge views (v1);
/// the only entry point is the inspector via `/doc`.
enum ResearchTelemetry {
    struct Field: Identifiable, Hashable, Sendable {
        /// Aglog schema field name (also the exclusion key for generic sections).
        let key: String
        let title: String
        let value: String
        /// Non-nil when the value is itself a clickable reference (drills down).
        let referenceTarget: String?
        var id: String { key }
    }

    /// Telemetry fields for this document type (empty for other types).
    static func fields(for doc: AglogDocument) -> [Field] {
        switch doc.type {
        case "Session":
            [
                scalar("model", "Model", doc.model),
                scalar("provider", "Provider", doc.provider),
                reference("parent", "Parent", doc.parent),
            ].compactMap { $0 }
        case "Activity":
            [scalar("outcome", "Outcome", doc.outcome)].compactMap { $0 }
        case "Artifact":
            [
                scalar("commit", "Commit", doc.commit),
                // FR-21 names `locator` (migration 007 renamed Artifact.path);
                // the Path field renders the locator first, legacy `path`
                // second — the field never disappears for either doc age.
                scalar("path", "Path", doc.locator ?? doc.path),
                reference("repository", "Repository", doc.repository),
            ].compactMap { $0 }
        default:
            []
        }
    }

    /// Telemetry keys owned as SCALARS — generic field sections exclude these so
    /// FR-21 fields render only in the telemetry section.
    static let scalarKeys: Set<String> = ["model", "provider", "outcome", "commit", "path"]

    private static func scalar(_ key: String, _ title: String, _ value: String?) -> Field? {
        guard let value, !value.isEmpty else { return nil }
        return Field(key: key, title: title, value: value, referenceTarget: nil)
    }

    private static func reference(_ key: String, _ title: String, _ value: String?) -> Field? {
        guard let value, !value.isEmpty else { return nil }
        return Field(key: key, title: title, value: value, referenceTarget: value)
    }
}

/// Human-presentable scalar document fields (FR-2 full document), in display
/// order. Reference fields and FR-21 telemetry keys are excluded — they render
/// in their own sections.
enum DocumentFields {
    struct Field: Identifiable, Hashable, Sendable {
        let key: String
        let title: String
        let value: String
        var id: String { key }
    }

    static func fields(in doc: AglogDocument) -> [Field] {
        let candidates: [(key: String, title: String, value: String?)] = [
            ("label", "Label", doc.label),
            ("name", "Name", doc.name),
            ("summary", "Summary", doc.summary),
            ("statement", "Statement", doc.statement),
            ("kind", "Kind", doc.kind),
            ("status", "Status", doc.status),
            ("at", "At", doc.at),
            ("started_at", "Started", doc.startedAt),
            ("ended_at", "Ended", doc.endedAt),
            ("description", "Description", doc.description),
            ("detail", "Detail", doc.detail),
            ("cwd", "Working directory", doc.cwd),
            ("remote", "Remote", doc.remote),
            ("actor_type", "Actor type", doc.actorType),
        ]
        return candidates.compactMap { entry in
            guard !ResearchTelemetry.scalarKeys.contains(entry.key),
                  let value = entry.value,
                  !value.isEmpty
            else { return nil }
            return Field(key: entry.key, title: entry.title, value: value)
        }
    }
}

// MARK: - Inspector model

/// FR-2 drill-down state: an unbounded navigation stack of documents. Selecting
/// a new root resets the stack; clicking a reference pushes (fetch + push);
/// back/breadcrumb pops. Each entry keeps the **verbatim** `/doc` payload bytes
/// (FR-21 export).
@MainActor
@Observable
final class InspectorModel {
    enum Phase: Equatable {
        case nothingSelected
        case loading
        case populated
        case failed(String)
    }

    struct Entry: Equatable, Sendable {
        let document: AglogDocument
        /// The raw `/doc` payload, verbatim (FR-21: export/copy ships these bytes).
        let rawJSON: Data

        var id: String { document.id }
    }

    typealias ServiceProvider = @MainActor () -> any AglogServicing

    private let service: ServiceProvider
    /// M2.12: the revision pin every `/doc` read carries (`nil` = live) —
    /// wired to `HistoryModel.pinnedRef` so drill-downs read at the commit
    /// the user is viewing.
    private let revisionRef: () -> String?
    private(set) var stack: [Entry] = []
    private(set) var phase: Phase = .nothingSelected
    /// The root selection currently driving the stack; `open(_:)` resets only on
    /// CHANGE, so re-presenting the pane (remount → task re-run with the same
    /// root) preserves the drill-down state (FR-17).
    private(set) var rootID: String?
    private var lastAttemptedID: String?

    init(
        service: @escaping ServiceProvider,
        revisionRef: @escaping () -> String? = { nil }
    ) {
        self.service = service
        self.revisionRef = revisionRef
    }

    var current: Entry? { stack.last }
    var breadcrumb: [String] { stack.map(\.id) }
    var canGoBack: Bool { stack.count > 1 }

    /// A new root selection (graph node click) replaces the drill-down stack.
    /// Same-root calls are no-ops (state preserved).
    func open(_ id: String) async {
        guard id != rootID else { return }
        rootID = id
        stack = []
        await fetchAndPush(id)
    }

    /// FR-2: unbounded drill-down — click a reference, push the referenced doc.
    func drill(to id: String) async {
        await fetchAndPush(id)
    }

    func pop() {
        guard stack.count > 1 else { return }
        stack.removeLast()
        phase = .populated
    }

    /// Breadcrumb navigation: truncate the stack to `index + 1` entries.
    func pop(to index: Int) {
        guard index >= 0, index < stack.count - 1 else { return }
        stack.removeLast(stack.count - 1 - index)
        phase = .populated
    }

    func retry() async {
        guard let id = lastAttemptedID else { return }
        await fetchAndPush(id)
    }

    private func fetchAndPush(_ id: String) async {
        lastAttemptedID = id
        phase = .loading
        do {
            // One HTTP call, both representations: verbatim bytes + typed decode.
            // M2.12: the read carries the current revision pin.
            let raw = try await service().rawDocument(id: id, ref: revisionRef())
            let document = try JSONDecoder().decode(AglogDocument.self, from: raw)
            stack.append(Entry(document: document, rawJSON: raw))
            phase = .populated
        } catch {
            // Keep the existing stack so in-progress navigation isn't lost
            // (FR-17: view state preserved on failure; Retry refetches).
            phase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// M2.12 — history pin/unpin: re-resolve the drill-down STACK at the
    /// CURRENT revision pin, in place. The stack's SHAPE survives (FR-17
    /// view-state preservation); its CONTENT re-reads at the commit the
    /// user is now viewing, and entries that do not exist at that commit
    /// (created later than it) drop out — the honest historical answer.
    /// No-op on an empty stack.
    func refreshStack() async {
        guard !stack.isEmpty else { return }
        var refreshed: [Entry] = []
        for entry in stack {
            guard let raw = try? await service().rawDocument(id: entry.id, ref: revisionRef()),
                  let document = try? JSONDecoder().decode(AglogDocument.self, from: raw)
            else { continue } // absent at this commit — dropped
            refreshed.append(Entry(document: document, rawJSON: raw))
        }
        guard !refreshed.isEmpty else { return } // every doc vanished: keep the old stack rather than blanking
        stack = refreshed
        if phase != .nothingSelected {
            phase = .populated
        }
    }
}
