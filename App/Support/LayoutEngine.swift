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

    /// The app's default registry. P1 carries the new engine; the existing
    /// FR grid engine registers as "frGrid" in P2 (GraphModel integration).
    public static let standard = LayoutEngineRegistry().registering(AtlasLayout())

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
