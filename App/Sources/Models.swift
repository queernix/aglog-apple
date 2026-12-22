import Foundation

// Typed wire models for the aglog Desktop API v1 (spec §3.2).
//
// Conventions:
// - Wire field names are exactly the aglog schema / API property names (spec §3.2):
//   raw documents use `@id` / `@type`; everything else is verbatim (`part_of`,
//   `discovered_in`, `started_at`, …).
// - Per spec §3.1, servers add fields only additively and clients MUST ignore unknown
//   fields; `JSONDecoder` ignores unknown keys by default. Where a field's *value set*
//   is known to grow additively (review `kind`, `severity`, finding `suggested_predicate`)
//   the model is tolerant of unknown values instead of throwing.
// - Normative frozen enumerations (`node.type` 12 kinds, `link.rel` 21 rels) are strict
//   enums: an out-of-set value from a v1 server is a spec violation and should fail loudly.
// - Timestamps are kept as RFC 3339 strings (spec §3.2); client-side Date parsing is
//   deferred to the M3 cadence chart, which is the first consumer.

// MARK: - Meta (GET /api/v1/meta)

public struct Meta: Decodable, Hashable, Sendable {
    private let _product: String
    private let _version: String
    private let _api: Int
    private let _database: String
    private let _up: Bool
    private let _revision: String

    public var product: String { _product }
    public var version: String { _version }
    /// API major version; this client speaks `1`.
    public var api: Int { _api }
    public var database: String { _database }
    public var isUp: Bool { _up }

    /// The head TerminusDB commit id (M2.12, spec §3.2) — the change signal
    /// for revision-aware live updates: clients compare revisions across
    /// FR-17 polls and refetch the active view on change. Empty string when
    /// the log is unreadable or the database has no commits yet (`up: false`
    /// in the same payload already carries the outage). Tolerates a
    /// pre-M2.12 server that omits the field (decodes as empty — no signal).
    public var revision: String { _revision }

    /// Internal initializer (spec §6.5: internal init, private fields) —
    /// fixture-shaped preview services build values without a server.
    init(product: String, version: String, api: Int, database: String, up: Bool, revision: String = "") {
        self._product = product
        self._version = version
        self._api = api
        self._database = database
        self._up = up
        self._revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case _product = "product"
        case _version = "version"
        case _api = "api"
        case _database = "database"
        case _up = "up"
        case _revision = "revision"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _product = try container.decode(String.self, forKey: ._product)
        _version = try container.decode(String.self, forKey: ._version)
        _api = try container.decode(Int.self, forKey: ._api)
        _database = try container.decode(String.self, forKey: ._database)
        _up = try container.decode(Bool.self, forKey: ._up)
        // Additive M2.12 field: a pre-M2.12 server omits it — "no revision
        // signal", not a decode failure (spec §3.1: servers add additively).
        _revision = try container.decodeIfPresent(String.self, forKey: ._revision) ?? ""
    }
}

// MARK: - Revisions (GET /api/v1/revisions — spec §3.2, M2.12)

/// One entry of `GET /api/v1/revisions?limit=N` — recent commits,
/// newest-first. `id` is a valid `ref` for the revision-pinned reads;
/// `timestamp` is RFC 3339 UTC (kept verbatim as a string, per the module's
/// timestamp convention).
public struct RevisionInfo: Decodable, Hashable, Sendable {
    private let _id: String
    private let _timestamp: String
    private let _author: String
    private let _message: String

    public var id: String { _id }
    /// RFC 3339 UTC timestamp, verbatim from the wire.
    public var timestamp: String { _timestamp }
    public var author: String { _author }
    public var message: String { _message }

    /// Internal initializer (spec §6.5: internal init, private fields).
    init(id: String, timestamp: String, author: String, message: String) {
        self._id = id
        self._timestamp = timestamp
        self._author = author
        self._message = message
    }

    private enum CodingKeys: String, CodingKey {
        case _id = "id"
        case _timestamp = "timestamp"
        case _author = "author"
        case _message = "message"
    }
}

// MARK: - Graph (GET /api/v1/graph)

/// Normative `node.type` set (spec §3.2): 12 node kinds. Migration 008 added
/// the four shared-model-telemetry types: `Provider`, `Model`, `ModelUsage`
/// and `AgentHarness` (graph projection: Provider/Model/AgentHarness are
/// globally discoverable, ModelUsage follows its session/activity).
public enum NodeType: String, Decodable, Encodable, Hashable, Sendable, CaseIterable {
    case actor = "Actor"
    case project = "Project"
    case session = "Session"
    case activity = "Activity"
    case knowledge = "Knowledge"
    case concept = "Concept"
    case artifact = "Artifact"
    case repository = "Repository"
    case provider = "Provider"
    case model = "Model"
    case modelUsage = "ModelUsage"
    case agentHarness = "AgentHarness"
}

/// Normative `link.rel` set (spec §3.2): 21 rels. Edge direction is triple
/// direction: source is the subject, target the object — except `co_mention`
/// (migration 004), whose canonical smaller-id→larger-id direction is a
/// storage detail, not a flow direction: it renders as undirected
/// Project↔Project affinity. `operated_by` (migration 006) is DIRECTED
/// tenancy — the source is the agent actor, the target the human owner
/// whose context it runs in — so the triple-direction rule holds for it
/// (unlike co_mention's undirected affinity). Migration 008 adds four
/// STRUCTURAL rels: `provider` (Model→Provider), `model`
/// (ModelUsage→Model), `activity` (ModelUsage→Activity) and `instance_of`
/// (Actor→AgentHarness); the pre-existing `session` rel also renders
/// ModelUsage→Session. Structural rels are never `/link`-curatable, so the
/// curatable whitelist stays at 16.
public enum LinkRel: String, Decodable, Encodable, Hashable, Sendable, CaseIterable {
    case actor
    case project
    case session
    case partOf = "part_of"
    case mentions
    case produced
    case relatedTo = "related_to"
    case discoveredIn = "discovered_in"
    case about
    case supersedes
    case repository
    case repositories
    case parent
    case actors
    case coMention = "co_mention"
    case operatedBy = "operated_by"
    case references
    case provider
    case model
    case activity
    case instanceOf = "instance_of"
}

/// One Actor identity handle (migration 006). `IdentityEntry` is a value
/// embedded in an Actor node/document, never a node type of its own.
///
/// `/graph` materializes the embedded `{handle, context}` object, but `/doc`
/// returns the raw `IdentityEntry/...` reference ids. The string form decodes
/// as a reference-only entry (empty handle) rather than failing the whole
/// document; callers must not render that reference as a display handle.
public struct ActorIdentity: Decodable, Hashable, Sendable {
    private let _handle: String
    private let _context: String?
    private let _reference: String?

    public var handle: String { _handle }
    public var context: String? { _context }
    /// Raw `IdentityEntry/...` id when the payload carries the unmaterialized
    /// string form; nil for the keyed `{handle, context}` object form.
    public var reference: String? { _reference }

    private enum CodingKeys: String, CodingKey {
        case _handle = "handle"
        case _context = "context"
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let handle = try? container.decode(String.self, forKey: ._handle) {
            _handle = handle
            _context = try? container.decodeIfPresent(String.self, forKey: ._context)
            _reference = nil
            return
        }
        _handle = ""
        _context = nil
        _reference = try decoder.singleValueContainer().decode(String.self)
    }
}

/// One Project name-history entry (migration 005). `/doc` and `/projects`
/// materialize the embedded `{name, valid_from, valid_to}` object; older
/// `/timeline` payloads carry only the entry id, so the string form decodes
/// as a name-only entry rather than failing the whole document.
public struct ProjectNameEntry: Decodable, Hashable, Sendable {
    private let _name: String
    private let _validFrom: String?
    private let _validTo: String?

    public var name: String { _name }
    public var validFrom: String? { _validFrom }
    public var validTo: String? { _validTo }

    private enum CodingKeys: String, CodingKey {
        case _name = "name"
        case _validFrom = "valid_from"
        case _validTo = "valid_to"
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let name = try? container.decode(String.self, forKey: ._name) {
            _name = name
            _validFrom = try? container.decodeIfPresent(String.self, forKey: ._validFrom)
            _validTo = try? container.decodeIfPresent(String.self, forKey: ._validTo)
            return
        }
        _name = try decoder.singleValueContainer().decode(String.self)
        _validFrom = nil
        _validTo = nil
    }
}

public struct GraphNode: Decodable, Hashable, Sendable {
    private let _id: String
    private let _type: NodeType
    private let _label: String
    // Additive display/derivation metadata. The normative /graph payload
    // guarantees only id/type/label; tolerant optionals let the inspector
    // use the richer node shape when a server emits it.
    private let _at: String?
    private let _kind: String?
    private let _summary: String?
    private let _session: String?
    private let _identities: [ActorIdentity]?
    private let _operatedBy: String?
    // Migration-008 node payloads (spec §3.2 graph projection): Provider
    // nodes carry `label = name` plus optional `endpoint`/`kind`; Model
    // nodes carry `label = name` and a materialized `provider` id;
    // ModelUsage nodes carry `label` (the model's name) plus materialized
    // `model`, `session`, `at`, optional `activity` and optional
    // `reasoning_level` (`telemetry` stays out of the graph); AgentHarness
    // nodes carry `label = name`; Actor nodes carry `instance_of` when set.
    private let _provider: String?
    private let _model: String?
    private let _activity: String?
    private let _reasoningLevel: String?
    private let _endpoint: String?
    private let _instanceOf: String?

    public var id: String { _id }
    public var type: NodeType { _type }
    public var label: String { _label }
    public var at: String? { _at }
    public var kind: String? { _kind }
    public var summary: String? { _summary }
    public var session: String? { _session }
    public var identities: [ActorIdentity]? { _identities }
    public var operatedBy: String? { _operatedBy }
    public var provider: String? { _provider }
    public var model: String? { _model }
    public var activity: String? { _activity }
    /// Provider-specific free string (spec §3.2) — NOT an enum, never normalized.
    public var reasoningLevel: String? { _reasoningLevel }
    public var endpoint: String? { _endpoint }
    public var instanceOf: String? { _instanceOf }

    private enum CodingKeys: String, CodingKey {
        case _id = "id"
        case _type = "type"
        case _label = "label"
        case _at = "at"
        case _kind = "kind"
        case _summary = "summary"
        case _session = "session"
        case _identities = "identities"
        case _operatedBy = "operated_by"
        case _provider = "provider"
        case _model = "model"
        case _activity = "activity"
        case _reasoningLevel = "reasoning_level"
        case _endpoint = "endpoint"
        case _instanceOf = "instance_of"
    }
}

public struct GraphLink: Decodable, Hashable, Sendable {
    private let _source: String
    private let _target: String
    private let _rel: LinkRel

    public var source: String { _source }
    public var target: String { _target }
    public var rel: LinkRel { _rel }

    /// Display-layer construction (M2.5a: super-node edge rewiring is
    /// client-side). The wire decoding path is unchanged.
    init(source: String, target: String, rel: LinkRel) {
        self._source = source
        self._target = target
        self._rel = rel
    }

    private enum CodingKeys: String, CodingKey {
        case _source = "source"
        case _target = "target"
        case _rel = "rel"
    }
}

public struct GraphPayload: Decodable, Hashable, Sendable {
    private let _nodes: [GraphNode]
    private let _links: [GraphLink]

    public var nodes: [GraphNode] { _nodes }
    public var links: [GraphLink] { _links }
    public var isEmpty: Bool { _nodes.isEmpty && _links.isEmpty }

    /// Internal initializer (spec §6.5: internal init, private fields).
    init(nodes: [GraphNode], links: [GraphLink]) {
        self._nodes = nodes
        self._links = links
    }

    private enum CodingKeys: String, CodingKey {
        case _nodes = "nodes"
        case _links = "links"
    }
}

// MARK: - Raw documents (GET /api/v1/doc, and nested in /timeline)

/// One raw aglog document, aglog-schema field names verbatim (spec §3.2).
///
/// Every field except `@id` / `@type` is optional on the wire: the payload shape depends
/// on the document class. Required Set-valued fields always appear as arrays (possibly
/// empty); the `actors` set is never empty (spec §3.2).
public struct AglogDocument: Decodable, Hashable, Sendable {
    private let _id: String
    private let _type: String

    // Enumerated aglog schema fields (spec §3.2 field list) — verbatim names.
    private let _kind: String?
    private let _summary: String?
    private let _at: String?
    private let _session: String?
    private let _mentions: [String]?
    private let _produced: [String]?
    private let _relatedTo: [String]?
    private let _partOf: String?
    private let _statement: String?
    private let _detail: String?
    private let _discoveredIn: String?
    private let _about: [String]?
    private let _supersedes: String?
    private let _label: String?
    // Migration 007 renamed `Artifact.path` → `locator` (spec §3.2: required
    // string; `ArtifactID = sha256(locator)[:16]`). Decode-if-present: pre-007
    // artifacts carry the legacy `path`, and Repository docs keep `path` —
    // the field is absent on those documents and must not fail decoding.
    private let _locator: String?
    private let _path: String?
    private let _name: String?
    private let _description: String?
    private let _status: String?
    private let _startedAt: String?
    private let _endedAt: String?
    private let _cwd: String?
    private let _actor: String?
    private let _actors: [String]?
    private let _actorType: String?
    private let _project: String?
    private let _remote: String?
    private let _repository: String?
    private let _repositories: [String]?
    private let _model: String?
    private let _provider: String?
    private let _parent: String?
    private let _outcome: String?
    private let _commit: String?
    private let _identities: [ActorIdentity]?
    private let _operatedBy: String?
    private let _names: [ProjectNameEntry]?
    // Migration-008 raw-document fields (spec §3.2): Provider docs carry
    // `endpoint`/`kind` beside `name`; ModelUsage docs carry `model`,
    // `session`, `at`, optional `activity`, optional `reasoning_level` and
    // optional `sys:JSON` `telemetry` (left unmodeled — the client does not
    // interpret it; FR-21's raw-JSON export carries it verbatim); Actor docs
    // carry `instance_of` (the AgentHarness id).
    private let _endpoint: String?
    private let _activity: String?
    private let _reasoningLevel: String?
    private let _instanceOf: String?

    public var id: String { _id }
    public var type: String { _type }
    public var kind: String? { _kind }
    public var summary: String? { _summary }
    public var at: String? { _at }
    public var session: String? { _session }
    public var mentions: [String]? { _mentions }
    public var produced: [String]? { _produced }
    public var relatedTo: [String]? { _relatedTo }
    public var partOf: String? { _partOf }
    public var statement: String? { _statement }
    public var detail: String? { _detail }
    public var discoveredIn: String? { _discoveredIn }
    public var about: [String]? { _about }
    public var supersedes: String? { _supersedes }
    public var label: String? { _label }
    /// Artifact identity post-migration-007 (spec §3.2) — required on
    /// Artifact docs, absent on pre-007 artifacts and Repository `path` docs.
    public var locator: String? { _locator }
    public var path: String? { _path }
    public var name: String? { _name }
    public var description: String? { _description }
    public var status: String? { _status }
    public var startedAt: String? { _startedAt }
    public var endedAt: String? { _endedAt }
    public var cwd: String? { _cwd }
    public var actor: String? { _actor }
    public var actors: [String]? { _actors }
    public var actorType: String? { _actorType }
    public var project: String? { _project }
    public var remote: String? { _remote }
    public var repository: String? { _repository }
    public var repositories: [String]? { _repositories }
    public var model: String? { _model }
    public var provider: String? { _provider }
    public var parent: String? { _parent }
    public var outcome: String? { _outcome }
    public var commit: String? { _commit }
    /// Actor-only migration-006 fields. `identities` is omitted entirely
    /// when the actor has no handles; `operated_by` is the owner reference.
    public var identities: [ActorIdentity]? { _identities }
    public var operatedBy: String? { _operatedBy }
    /// Project-only migration-005 materialized name history. Tolerates the
    /// older id-only shape so shared timeline fixtures keep decoding.
    public var names: [ProjectNameEntry]? { _names }
    /// Migration-008 fields. `endpoint` is a Provider's non-secret absolute
    /// http/https URL; `activity`/`reasoningLevel` are ModelUsage fields
    /// (reasoning_level is a provider-specific free string); `instanceOf` is
    /// an Actor's AgentHarness reference.
    public var endpoint: String? { _endpoint }
    public var activity: String? { _activity }
    public var reasoningLevel: String? { _reasoningLevel }
    public var instanceOf: String? { _instanceOf }

    private enum CodingKeys: String, CodingKey {
        case _id = "@id"
        case _type = "@type"
        case _kind = "kind"
        case _summary = "summary"
        case _at = "at"
        case _session = "session"
        case _mentions = "mentions"
        case _produced = "produced"
        case _relatedTo = "related_to"
        case _partOf = "part_of"
        case _statement = "statement"
        case _detail = "detail"
        case _discoveredIn = "discovered_in"
        case _about = "about"
        case _supersedes = "supersedes"
        case _label = "label"
        case _locator = "locator"
        case _path = "path"
        case _name = "name"
        case _description = "description"
        case _status = "status"
        case _startedAt = "started_at"
        case _endedAt = "ended_at"
        case _cwd = "cwd"
        case _actor = "actor"
        case _actors = "actors"
        case _actorType = "actor_type"
        case _project = "project"
        case _remote = "remote"
        case _repository = "repository"
        case _repositories = "repositories"
        case _model = "model"
        case _provider = "provider"
        case _parent = "parent"
        case _outcome = "outcome"
        case _commit = "commit"
        case _identities = "identities"
        case _operatedBy = "operated_by"
        case _names = "names"
        case _endpoint = "endpoint"
        case _activity = "activity"
        case _reasoningLevel = "reasoning_level"
        case _instanceOf = "instance_of"
    }
}

// MARK: - Projects (GET /api/v1/projects)

public struct ProjectSummary: Decodable, Hashable, Sendable {
    private let _id: String
    private let _name: String

    public var id: String { _id }
    public var name: String { _name }

    /// Internal initializer (spec §6.5: internal init, private fields).
    init(id: String, name: String) {
        self._id = id
        self._name = name
    }

    private enum CodingKeys: String, CodingKey {
        case _id = "id"
        case _name = "name"
    }
}

// MARK: - Timeline (GET /api/v1/timeline)

/// Structured workstream data; same collection semantics as `/workstream` (spec §3.2).
public struct Timeline: Decodable, Hashable, Sendable {
    private let _project: AglogDocument
    private let _sessions: [AglogDocument]
    private let _activities: [AglogDocument]
    private let _knowledge: [AglogDocument]

    public var project: AglogDocument { _project }
    public var sessions: [AglogDocument] { _sessions }
    public var activities: [AglogDocument] { _activities }
    public var knowledge: [AglogDocument] { _knowledge }

    /// Internal initializer (spec §6.5: internal init, private fields) — tests
    /// and previews build timelines from raw wire documents.
    init(project: AglogDocument, sessions: [AglogDocument], activities: [AglogDocument], knowledge: [AglogDocument]) {
        self._project = project
        self._sessions = sessions
        self._activities = activities
        self._knowledge = knowledge
    }

    private enum CodingKeys: String, CodingKey {
        case _project = "project"
        case _sessions = "sessions"
        case _activities = "activities"
        case _knowledge = "knowledge"
    }
}

// MARK: - Review (GET /api/v1/review)

/// Review finding kind (spec §3.2 — normative 5 kinds). Tolerant of unknown values:
/// the set has grown additively (`activity_without_outcome` was added pre-client-phase),
/// so an unrecognized kind decodes to `.unknown` instead of throwing.
public enum FindingKind: Hashable, Sendable, Decodable {
    case orphanConcept
    case knowledgeWithoutConcepts
    case activityWithoutMentions
    case activityWithoutOutcome
    case staleProject
    case unknown(String)

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FindingKind(rawValue: raw)
    }

    public init(rawValue: String) {
        switch rawValue {
        case "orphan_concept": self = .orphanConcept
        case "knowledge_without_concepts": self = .knowledgeWithoutConcepts
        case "activity_without_mentions": self = .activityWithoutMentions
        case "activity_without_outcome": self = .activityWithoutOutcome
        case "stale_project": self = .staleProject
        default: self = .unknown(rawValue)
        }
    }

    public var rawName: String {
        switch self {
        case .orphanConcept: "orphan_concept"
        case .knowledgeWithoutConcepts: "knowledge_without_concepts"
        case .activityWithoutMentions: "activity_without_mentions"
        case .activityWithoutOutcome: "activity_without_outcome"
        case .staleProject: "stale_project"
        case .unknown(let value): value
        }
    }
}

public struct ReviewFinding: Decodable, Hashable, Sendable {
    private let _kind: FindingKind
    private let _subject: String
    private let _label: String
    private let _hint: String
    private let _suggestedPredicate: String?
    private let _suggestedObject: String?
    private let _severity: String

    public var kind: FindingKind { _kind }
    public var subject: String { _subject }
    public var label: String { _label }
    /// Verbatim per spec §3.2; clients render it as-is.
    public var hint: String { _hint }
    /// Raw predicate string from the wire; pre-fill value, `nil` when the server cannot pre-fill.
    public var suggestedPredicateRaw: String? { _suggestedPredicate }
    /// Typed view of `suggestedPredicateRaw` — `nil` for unknown or absent values.
    public var suggestedPredicate: LinkRel? {
        _suggestedPredicate.flatMap { LinkRel(rawValue: $0) }
    }
    public var suggestedObject: String? { _suggestedObject }
    /// Currently always `"info"`; kept as a raw string (reserved for future triage, spec §3.2).
    public var severity: String { _severity }

    private enum CodingKeys: String, CodingKey {
        case _kind = "kind"
        case _subject = "subject"
        case _label = "label"
        case _hint = "hint"
        case _suggestedPredicate = "suggested_predicate"
        case _suggestedObject = "suggested_object"
        case _severity = "severity"
    }
}

public struct ReviewCounts: Decodable, Hashable, Sendable {
    private let _projects: Int
    private let _sessions: Int
    private let _activities: Int
    private let _knowledge: Int
    private let _concepts: Int

    public var projects: Int { _projects }
    public var sessions: Int { _sessions }
    public var activities: Int { _activities }
    public var knowledge: Int { _knowledge }
    public var concepts: Int { _concepts }

    private enum CodingKeys: String, CodingKey {
        case _projects = "projects"
        case _sessions = "sessions"
        case _activities = "activities"
        case _knowledge = "knowledge"
        case _concepts = "concepts"
    }
}

public struct ReviewReport: Decodable, Hashable, Sendable {
    private let _generatedAt: String
    private let _windowDays: Int
    private let _counts: ReviewCounts
    private let _conceptUsage: [String: Int]
    private let _findings: [ReviewFinding]

    /// RFC 3339 generation timestamp, verbatim.
    public var generatedAt: String { _generatedAt }
    public var windowDays: Int { _windowDays }
    public var counts: ReviewCounts { _counts }
    public var conceptUsage: [String: Int] { _conceptUsage }
    public var findings: [ReviewFinding] { _findings }

    private enum CodingKeys: String, CodingKey {
        case _generatedAt = "generated_at"
        case _windowDays = "window_days"
        case _counts = "counts"
        case _conceptUsage = "concept_usage"
        case _findings = "findings"
    }
}

// MARK: - Cluster (GET /api/v1/cluster — spec §3.2, M2.6)

/// `/cluster` counts: assignments (one per `/graph` node id) + distinct
/// cluster ids.
public struct ClusterCounts: Decodable, Hashable, Sendable {
    private let _nodes: Int
    private let _clusters: Int

    /// Number of assignments (one per `/graph` node id — spec §3.2).
    public var nodes: Int { _nodes }
    /// Distinct cluster ids.
    public var clusters: Int { _clusters }

    init(nodes: Int, clusters: Int) {
        self._nodes = nodes
        self._clusters = clusters
    }

    private enum CodingKeys: String, CodingKey {
        case _nodes = "nodes"
        case _clusters = "clusters"
    }
}

/// `GET /api/v1/cluster?k=N` — deterministic semantic clustering over the
/// vector index (spec §3.2): node id → cluster id (`C1`, `C2`, …), the
/// **effective** `k` echoed, and counts. `assignments` covers every
/// `/graph` node id; nodes without an embedding cluster singly. On a stack
/// where the vector index is unavailable the endpoint answers 500
/// `server_error` (surfaced by the client as a friendly inline error).
public struct ClusterResponse: Decodable, Hashable, Sendable {
    private let _assignments: [String: String]
    private let _k: Int
    private let _generatedAt: String
    private let _counts: ClusterCounts

    public var assignments: [String: String] { _assignments }
    /// The effective neighbor count (server default 5; clamps at 100).
    public var k: Int { _k }
    /// RFC 3339 generation timestamp, verbatim.
    public var generatedAt: String { _generatedAt }
    public var counts: ClusterCounts { _counts }

    /// Internal initializer (spec §6.5: internal init, private fields).
    init(assignments: [String: String], k: Int, generatedAt: String) {
        self._assignments = assignments
        self._k = k
        self._generatedAt = generatedAt
        self._counts = ClusterCounts(nodes: assignments.count, clusters: Set(assignments.values).count)
    }

    private enum CodingKeys: String, CodingKey {
        case _assignments = "assignments"
        case _k = "k"
        case _generatedAt = "generated_at"
        case _counts = "counts"
    }
}

// MARK: - Link (POST /api/v1/link — the only write endpoint)

public struct LinkRequest: Encodable, Hashable, Sendable {
    public let subject: String
    public let predicate: LinkRel
    public let object: String
    /// Optional; defaults server-side when omitted (spec §3.2).
    public let author: String?

    public init(subject: String, predicate: LinkRel, object: String, author: String? = nil) {
        self.subject = subject
        self.predicate = predicate
        self.object = object
        self.author = author
    }

    private enum CodingKeys: String, CodingKey {
        case subject
        case predicate
        case object
        case author
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(subject, forKey: .subject)
        try container.encode(predicate, forKey: .predicate)
        try container.encode(object, forKey: .object)
        try container.encodeIfPresent(author, forKey: .author)
    }
}

public enum LinkOutcome: String, Decodable, Hashable, Sendable {
    case linked
    case alreadyLinked = "already_linked"
}

public struct LinkResponse: Decodable, Hashable, Sendable {
    private let _result: LinkOutcome

    public var result: LinkOutcome { _result }

    /// Internal initializer (spec §6.5: internal init, private fields).
    init(result: LinkOutcome) {
        self._result = result
    }

    private enum CodingKeys: String, CodingKey {
        case _result = "result"
    }
}
