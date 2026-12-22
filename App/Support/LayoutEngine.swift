import CoreGraphics
import Foundation

/// Pluggable layout engine seam (redesign spec §Architecture 1).
///
/// An engine is a pure function: nodes + edges in → canvas-normalized
/// positions out. Engines MUST be deterministic for identical inputs
/// (including iteration order effects); the `seed` parameter exists for
/// engines that need one (the FR grid engine) — deterministic engines ignore
/// it. Output canvas: positions in `[0, 1000] × [0, 1000]`, with `LayoutEdge`
/// endpoints not present in `ids` skipped silently (spec §3.2 tolerance).
///
/// `canvasAspect` (width/height, ≥ 0) shapes the normalization target — the
/// layout FITS inside an aspect-adjusted rectangle (no distortion); 1.0 is
/// the square canvas.
public protocol LayoutEngine: Sendable {
    /// Stable engine identifier used by the registry and persisted settings
    /// ("atlas", "frGrid", ...).
    static var id: String { get }

    /// User-facing name (menu surface, P4).
    var displayName: String { get }

    /// Layout entry point. `parameters` is engine-specific (e.g.
    /// `AtlasParameters`); engines fall back to their defaults on `nil` or an
    /// unrecognized type.
    func layout(
        ids: [String],
        edges: [LayoutEdge],
        canvasAspect: Double,
        seed: UInt64,
        parameters: (any LayoutParameters)?
    ) -> [String: CGPoint]
}

/// Instance accessor for the static `id` requirement (usable on existentials).
public extension LayoutEngine {
    var id: String { Self.id }
}

/// Marker protocol for engine-specific parameter values (Codable on the
/// concrete types; the app's persistence layer stores them per engine id).
public protocol LayoutParameters: Sendable {}

/// One undirected layout edge. `kind` is the raw link rel ("" = untyped —
/// always contributes under the ForceFeature default); `weight` scales
/// attraction by `pow(weight, edgeWeightExponent)` (FA2 Eq 6).
public struct LayoutEdge: Hashable, Sendable {
    public let source: String
    public let target: String
    public let kind: String
    public let weight: Double

    public init(source: String, target: String, kind: String = "", weight: Double = 1) {
        self.source = source
        self.target = target
        self.kind = kind
        self.weight = weight
    }
}

/// Engine lookup by id (redesign spec §Architecture 1). Value semantics:
/// registering returns a new registry (Sendable, no shared mutable state).
/// Id collisions keep the FIRST engine registered.
public struct LayoutEngineRegistry: Sendable {
    private let engines: [String: any LayoutEngine]

    public init() {
        engines = [:]
    }

    private init(engines: [String: any LayoutEngine]) {
        self.engines = engines
    }

    /// The app's default registry (P2): **atlas** — the deterministic
    /// ForceAtlas2-model engine — is the default ungrouped engine; the
    /// legacy **frGrid** (the ForceLayout adapter) remains selectable.
    public static let standard = LayoutEngineRegistry()
        .registering(AtlasLayout())
        .registering(ForceGridEngine())

    public func registering(_ engine: any LayoutEngine) -> LayoutEngineRegistry {
        guard engines[engine.id] == nil else { return self } // first-wins
        var updated = engines
        updated[engine.id] = engine
        return LayoutEngineRegistry(engines: updated)
    }

    public func engine(withID id: String) -> (any LayoutEngine)? {
        engines[id]
    }

    /// Registered ids, sorted (stable menu/persistence order).
    public var registeredIDs: [String] {
        engines.keys.sorted()
    }
}

/// The persisted engine-choice seam (redesign spec §Architecture 1: the
/// AppConfig coercion discipline — unknown → default, forward-compat, the
/// same pattern as DistributionMethod/UpdateInterval). P4's menu surface
/// reads/writes through this; P2 wires the GraphModel init + AppConfig.
public enum LayoutEngineSelection {
    /// The app's default ungrouped layout engine.
    public static let defaultID = AtlasLayout.id

    /// Unknown/absent ids coerce to the default; registered ids pass.
    public static func coerce(_ id: String?) -> String {
        guard let id, LayoutEngineRegistry.standard.engine(withID: id) != nil else {
            return defaultID
        }
        return id
    }
}

/// The legacy FR grid engine behind the pluggable seam (id "frGrid") —
/// P2: selectable, no longer the ungrouped default. A thin adapter: the
/// app's `ForceLayout` (seeded, deterministic) mapped onto the
/// `LayoutEngine` protocol; its ungrouped live-update behavior keeps the
/// pre-P2 semantics (additions-only placement, full relayout on
/// removals) — the anchored refinement is an Atlas feature.
public struct ForceGridEngine: Sendable, LayoutEngine {
    public static let id = "frGrid"
    public let displayName = "Force (Fruchterman–Reingold grid)"

    public init() {}

    public func layout(
        ids: [String],
        edges: [LayoutEdge],
        canvasAspect: Double,
        seed: UInt64,
        parameters: (any LayoutParameters)?
    ) -> [String: CGPoint] {
        // The FR engine is seeded (deterministic for a fixed seed, unlike
        // Atlas); the seam's seed rides through. LayoutEdge kinds/weights
        // have no FR equivalent — untyped links, weight 1.
        ForceLayout(
            nodes: ids.map { ForceLayout.LayoutNode(id: $0) },
            links: edges.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: seed
        )
        .compute(aspect: canvasAspect)
        .positions
    }
}
