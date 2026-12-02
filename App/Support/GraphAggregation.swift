import CoreGraphics
import Foundation

/// M2.5a toolbar "Group by" mode. `.semantic` stays in the menu but disabled —
/// it requires the server-side `/api/v1/cluster` endpoint (M2.5b); this
/// milestone just reserves the slot.
enum GroupByMode: String, CaseIterable, Hashable, Sendable {
    case none = "None"
    case project = "Project"
    case session = "Session"
    case kind = "Kind"
    case semantic = "Semantic"

    var isAvailable: Bool { self != .semantic }
}

extension NodeType {
    /// Plural title for kind-grouping labels ("Activity" → "Activities").
    var groupTitle: String {
        switch self {
        case .actor: "Actors"
        case .project: "Projects"
        case .session: "Sessions"
        case .activity: "Activities"
        case .knowledge: "Knowledge"
        case .concept: "Concepts"
        case .artifact: "Artifacts"
        case .repository: "Repositories"
        }
    }
}

/// One aggregated super-node: the members folded into it, a counted label
/// ("session 2026-11-29 — 3 activities · 2 knowledge"), and the node type the
/// group renders as (its dominant member type).
struct NodeGroup: Hashable, Sendable {
    static let idPrefix = "group:"

    let id: String
    let label: String
    /// Sorted member ids (deterministic: the first is the group's
    /// representative selection).
    let memberIDs: [String]
    let dominantType: NodeType
}

/// Group explode/collapse state machine (double-click a super-node ⇄ members).
struct AggregationState: Hashable, Sendable {
    var mode: GroupByMode = .none
    private(set) var explodedGroupIDs: Set<String> = []

    init(mode: GroupByMode = .none) {
        self.mode = mode
    }

    /// Switch grouping mode; refuses the reserved `.semantic` slot and resets
    /// explosions (the new grouping derives fresh super-nodes).
    mutating func setMode(_ mode: GroupByMode) {
        guard mode.isAvailable else { return }
        self.mode = mode
        explodedGroupIDs = []
    }

    mutating func explode(_ groupID: String) {
        explodedGroupIDs.insert(groupID)
    }

    mutating func collapse(_ groupID: String) {
        explodedGroupIDs.remove(groupID)
    }

    func isExploded(_ groupID: String) -> Bool {
        explodedGroupIDs.contains(groupID)
    }
}

/// Pure aggregation result: the super-nodes, the nodes that stay individual,
/// member→group mapping, and the links rewired to super-nodes (intra-group
/// edges dropped, duplicates deduped). Derived CLIENT-SIDE from the payload's
/// link structure — activity→session→project chains ride the links; no
/// contract change.
struct GraphAggregation: Hashable, Sendable {
    let groups: [NodeGroup]
    let individualIDs: [String]
    let links: [GraphLink]
    /// Member node id → super-node id.
    let groupOf: [String: String]

    /// Build the aggregation for the (type-filtered) visible nodes and the
    /// full wire link set. Deterministic: individuals keep payload order,
    /// groups are id-sorted, links keep first-occurrence order.
    ///
    /// Grouping keys:
    /// - `.session`: activities group by their `session` link; knowledge by
    ///   the session of the activity it was `discovered_in`. Shared resources
    ///   (concepts, artifacts, actors, projects, repositories, the session
    ///   nodes themselves) stay individual.
    /// - `.project`: the same membership via the session→`project` chain.
    /// - `.kind`: every node groups by its type.
    ///
    /// Exploded groups keep their members as individual render items (their
    /// edges render from the members again); collapsed groups rewire.
    static func build(nodes: [GraphNode], links: [GraphLink], state: AggregationState) -> GraphAggregation {
        let visible = Set(nodes.map(\.id))
        guard state.mode.isAvailable, state.mode != .none, !nodes.isEmpty else {
            // No grouping: identity (the model short-circuits this path).
            return GraphAggregation(
                groups: [],
                individualIDs: nodes.map(\.id),
                links: links.filter { visible.contains($0.source) && visible.contains($0.target) },
                groupOf: [:]
            )
        }

        // 1. Group key per node, derived from the LINK STRUCTURE (chain walks
        //    do not require the intermediate nodes to be visible — only the
        //    grouped node itself must be).
        var groupKey: [String: String] = [:]
        switch state.mode {
        case .session, .project:
            var sessionOfActivity: [String: String] = [:]
            var projectOfSession: [String: String] = [:]
            var activityOfKnowledge: [String: String] = [:]
            for link in links {
                switch link.rel {
                case .session:
                    // No visibility guard: the chain (knowledge → activity →
                    // session → project) must survive a type-filtered
                    // intermediate — only the GROUPED node must be visible.
                    sessionOfActivity[link.source] = link.target
                case .project:
                    projectOfSession[link.source] = link.target
                case .discoveredIn where visible.contains(link.source):
                    activityOfKnowledge[link.source] = link.target
                default:
                    break
                }
            }
            for node in nodes {
                switch node.type {
                case .activity:
                    if let session = sessionOfActivity[node.id] {
                        groupKey[node.id] = state.mode == .session
                            ? session
                            : projectOfSession[session]
                    }
                case .knowledge:
                    if let activity = activityOfKnowledge[node.id],
                        let session = sessionOfActivity[activity] {
                        groupKey[node.id] = state.mode == .session
                            ? session
                            : projectOfSession[session]
                    }
                default:
                    break
                }
            }
        case .kind:
            for node in nodes { groupKey[node.id] = node.type.rawValue }
        case .none, .semantic:
            break
        }

        // 2. Super-nodes (id-sorted, member ids sorted — deterministic).
        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var members: [String: [String]] = [:]
        for node in nodes {
            guard let key = groupKey[node.id] else { continue }
            members[key, default: []].append(node.id)
        }
        let groups: [NodeGroup] = members.keys.sorted().map { key in
            let sorted = members[key]!.sorted()
            return NodeGroup(
                id: "\(NodeGroup.idPrefix)\(state.mode.rawValue.lowercased()):\(key)",
                label: label(key: key, mode: state.mode, memberIDs: sorted, nodesByID: nodesByID),
                memberIDs: sorted,
                dominantType: state.mode == .kind
                    ? (NodeType(rawValue: key) ?? .concept)
                    : .activity
            )
        }

        // 3. Individuals: ungrouped nodes, payload order.
        let individualIDs = nodes.filter { groupKey[$0.id] == nil }.map(\.id)

        // 4. Link rewiring: member endpoints map to their super-node (unless
        //    the group is exploded — then the member renders individually);
        //    hidden/dangling endpoints drop; intra-group edges drop;
        //    duplicates dedupe (first occurrence wins).
        let groupOf = Dictionary(
            uniqueKeysWithValues: groups.flatMap { group in group.memberIDs.map { ($0, group.id) } }
        )
        var rewired: [GraphLink] = []
        var seen = Set<GraphLink>()
        for link in links {
            guard let source = endpoint(link.source, visible: visible, groupOf: groupOf, state: state),
                  let target = endpoint(link.target, visible: visible, groupOf: groupOf, state: state),
                  source != target
            else { continue }
            let mapped = GraphLink(source: source, target: target, rel: link.rel)
            if seen.insert(mapped).inserted {
                rewired.append(mapped)
            }
        }

        return GraphAggregation(groups: groups, individualIDs: individualIDs, links: rewired, groupOf: groupOf)
    }

    /// Map a wire endpoint to its rendered item id (`nil` = not rendered).
    private static func endpoint(
        _ id: String,
        visible: Set<String>,
        groupOf: [String: String],
        state: AggregationState
    ) -> String? {
        guard visible.contains(id) else { return nil }
        if let group = groupOf[id], !state.isExploded(group) {
            return group
        }
        return id
    }

    /// "session 2026-11-29 — 3 activities · 2 knowledge" style labels; the
    /// title falls back to a short id when the anchor node is filtered out.
    private static func label(
        key: String,
        mode: GroupByMode,
        memberIDs: [String],
        nodesByID: [String: GraphNode]
    ) -> String {
        let title: String
        switch mode {
        case .session:
            title = nodesByID[key]?.label ?? "Session \(shortID(key))"
        case .project:
            title = nodesByID[key]?.label ?? "Project \(shortID(key))"
        case .kind:
            title = (NodeType(rawValue: key) ?? .concept).groupTitle
        case .none, .semantic:
            title = shortID(key)
        }
        // Kind groups name their members' type already — just the count.
        if mode == .kind {
            return "\(title) — \(memberIDs.count)"
        }
        let activities = memberIDs.filter { nodesByID[$0]?.type == .activity }.count
        let knowledge = memberIDs.filter { nodesByID[$0]?.type == .knowledge }.count
        var summary: [String] = []
        if activities > 0 {
            summary.append("\(activities) \(activities == 1 ? "activity" : "activities")")
        }
        if knowledge > 0 {
            summary.append("\(knowledge) knowledge")
        }
        return "\(title) — \(summary.joined(separator: " · "))"
    }

    private static func shortID(_ id: String) -> String {
        id.split(separator: "/").last.map(String.init) ?? id
    }

    /// Exploded member positions: a deterministic ring around the super-node's
    /// current position — members are laid out LOCALLY, never flung away.
    /// The ring radius clears the layout separation target (32pt) and grows
    /// with the member count so members stay readable.
    static func explodedMemberPositions(group: NodeGroup, around anchor: CGPoint) -> [String: CGPoint] {
        guard !group.memberIDs.isEmpty else { return [:] }
        let count = Double(group.memberIDs.count)
        let radius = max(60, 24 * count.squareRoot())
        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(group.memberIDs.count)
        for (index, member) in group.memberIDs.enumerated() {
            // Sorted-member order, starting at 12 o'clock, clockwise.
            let angle = -(.pi / 2) + 2 * .pi * Double(index) / count
            positions[member] = CGPoint(
                x: anchor.x + radius * cos(angle),
                y: anchor.y + radius * sin(angle)
            )
        }
        return positions
    }
}

/// Portable manual double-click detection (super-node explode ⇄ collapse):
/// same target within `maxInterval` seconds and `maxDistance` points.
struct DoubleClickDetector: Sendable {
    var maxInterval: TimeInterval = 0.4
    var maxDistance: CGFloat = 24

    private var lastTap: (id: String, location: CGPoint, at: TimeInterval)?

    /// Register a tap; true when it completes a double-click on the same target
    /// (the pair is then consumed — the very next tap starts a fresh pair, so a
    /// rapid triple is a double + a single, matching platform behavior).
    mutating func registerTap(on id: String, at location: CGPoint, timestamp: TimeInterval) -> Bool {
        if let last = lastTap,
           last.id == id,
           timestamp > last.at,
           timestamp - last.at <= maxInterval,
           hypot(location.x - last.location.x, location.y - last.location.y) <= maxDistance {
            lastTap = nil // consumed
            return true
        }
        lastTap = (id, location, timestamp)
        return false
    }
}
