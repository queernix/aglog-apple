import Foundation
import Observation
import CoreGraphics

// MARK: - Pure filter/search logic (unit-tested without a view or server)

/// FR-6: time-window + per-type visibility filters.
struct GraphFilters: Equatable, Sendable {
    /// The API `days` window (spec §3.2): All / 7 / 30 / 90.
    enum DaysWindow: Int, CaseIterable, Hashable, Sendable {
        case all = 0
        case week = 7
        case month = 30
        case quarter = 90

        var title: String {
            switch self {
            case .all: "All"
            case .week: "7d"
            case .month: "30d"
            case .quarter: "90d"
            }
        }
    }

    var daysWindow: DaysWindow = .all
    var hiddenTypes: Set<NodeType> = []

    /// `nil` = omit the parameter (server default: all time).
    var daysParameter: Int? { daysWindow == .all ? nil : daysWindow.rawValue }

    func isVisible(_ type: NodeType) -> Bool { !hiddenTypes.contains(type) }
}

/// FR-7: search matches node label/id, case-insensitive substring; the scope is
/// the current filtered graph and it never re-queries.
enum GraphSearch {
    static func matches(_ rawQuery: String, node: GraphNode) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return true }
        return node.label.lowercased().contains(query)
            || node.id.lowercased().contains(query)
    }

    /// The set of matching node ids, or `nil` when the query is empty (no dimming).
    static func matchedIDs(in nodes: [GraphNode], query: String) -> Set<String>? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Set(nodes.filter { matches(query, node: $0) }.map(\.id))
    }
}

// MARK: - Graph view model

/// State matrix (loading / empty / populated / failed) + filters + layout for the
/// graph view. All state is main-actor; the heavy layout computation runs off the
/// main actor (`ForceLayout` is a pure `Sendable` value type).
@MainActor
@Observable
final class GraphModel {
    enum Phase: Equatable {
        case loading
        case empty
        case populated
        case failed(String)
    }

    /// Views build models with a provider (not a captured client) so config-driven
    /// client rebuilds stay visible; tests inject a stub service.
    typealias ServiceProvider = @MainActor () -> any AglogServicing

    private let service: ServiceProvider

    private(set) var phase: Phase = .loading
    /// The last full `/graph` payload (FR-5: view state survives filter errors).
    private(set) var payload: GraphPayload?

    private(set) var layoutPositions: [String: CGPoint] = [:]
    private(set) var layoutConverged = false
    private(set) var layoutIterationsRun = 0
    /// Bumped once per completed layout — a stable change signal for view effects.
    private(set) var layoutEpoch = 0

    var filters = GraphFilters()
    /// FR-7 search text; matching is client-side (never re-queries).
    var searchText = ""
    /// FR-5: session-scoped node repositions from pointer drags.
    private(set) var dragPositions: [String: CGPoint] = [:]

    private var fetchGeneration = 0

    init(service: @escaping ServiceProvider) {
        self.service = service
    }

    // MARK: Fetching (FR-6 re-query)

    func load() async { await fetch() }
    func retry() async { await fetch() }

    /// FR-6: the time window re-queries `/api/v1/graph` (API `days` parameter).
    func setTimeWindow(_ window: GraphFilters.DaysWindow) async {
        guard filters.daysWindow != window else { return }
        filters.daysWindow = window
        await fetch()
    }

    // MARK: Type filters (client-side — the API has no type parameter)

    func setTypeVisible(_ type: NodeType, _ visible: Bool) {
        if visible {
            filters.hiddenTypes.remove(type)
        } else {
            filters.hiddenTypes.insert(type)
        }
    }

    // MARK: Node drag (FR-5)

    func moveNode(_ id: String, to position: CGPoint) {
        dragPositions[id] = position
    }

    func position(of id: String) -> CGPoint? {
        dragPositions[id] ?? layoutPositions[id]
    }

    // MARK: Derived view state

    /// Nodes visible under the current type filters (draw order = server order).
    var visibleNodes: [GraphNode] {
        guard let payload else { return [] }
        return payload.nodes.filter { filters.isVisible($0.type) }
    }

    /// Links with BOTH endpoints visible. Links whose endpoints are missing from
    /// the node set at all (spec §3.2 dangling tolerance) drop out here too.
    var visibleLinks: [GraphLink] {
        guard let payload else { return [] }
        let visibleIDs = Set(visibleNodes.map(\.id))
        return payload.links.filter { visibleIDs.contains($0.source) && visibleIDs.contains($0.target) }
    }

    /// The search-matched id set over the currently visible graph (`nil` = no query).
    var matchedNodeIDs: Set<String>? {
        GraphSearch.matchedIDs(in: visibleNodes, query: searchText)
    }

    // MARK: - Internals

    private func fetch() async {
        fetchGeneration += 1
        let generation = fetchGeneration
        phase = .loading
        do {
            let graph = try await service().graph(days: filters.daysParameter, project: nil)
            guard generation == fetchGeneration else { return } // superseded by a newer filter change
            payload = graph
            if graph.isEmpty {
                layoutPositions = [:]
                layoutConverged = false
                layoutIterationsRun = 0
                phase = .empty
                return
            }

            // Layout off the main actor (NFR-1: the UI stays responsive while
            // stabilizing; ForceLayout is Sendable so this is data-race-free).
            let layout = ForceLayout(
                nodes: graph.nodes.map { ForceLayout.LayoutNode(id: $0.id) },
                links: graph.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
                seed: 0
            )
            let result = await Task.detached(priority: .userInitiated) {
                layout.compute()
            }.value

            guard generation == fetchGeneration else { return }
            layoutPositions = result.positions
            layoutConverged = result.converged
            layoutIterationsRun = result.iterationsRun
            layoutEpoch += 1
            phase = .populated
        } catch {
            guard generation == fetchGeneration else { return }
            phase = .failed(AglogErrorDescription.describe(error))
        }
    }
}
