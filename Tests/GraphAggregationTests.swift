import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.5a — group-by aggregation: super-nodes derived CLIENT-SIDE from the
/// payload's link structure (activity→session→project chains ride the links;
/// no contract change), the explode/collapse state machine, and the reserved
/// disabled "Semantic" slot (server clustering lands in M2.5b).
@Suite("Graph aggregation (group-by)")
struct GraphAggregationTests {
    private let payload: GraphPayload = try! Fixtures.decode(GraphPayload.self, from: "graph.json")

    private func build(_ mode: GroupByMode, state: AggregationState? = nil, visible: [GraphNode]? = nil) -> GraphAggregation {
        GraphAggregation.build(
            nodes: visible ?? payload.nodes,
            links: payload.links,
            state: state ?? AggregationState(mode: mode)
        )
    }

    // MARK: - Session grouping (activity→session links)

    @Test func sessionGroupsFollowTheSessionLinks() throws {
        let agg = build(.session)
        #expect(agg.groups.count == 2, "the fixture's activities span two sessions")

        let s1 = try #require(agg.groups.first { $0.id == "group:session:Session/s1" })
        #expect(s1.memberIDs == ["Activity/a1", "Activity/a2", "Activity/a4", "Knowledge/k1", "Knowledge/k2"])
        #expect(s1.label == "session 2026-11-29 — 3 activities · 2 knowledge")
        #expect(s1.dominantType == .activity)

        let s2 = try #require(agg.groups.first { $0.id == "group:session:Session/s2" })
        #expect(s2.memberIDs == ["Activity/a3"])
        #expect(s2.label == "session 2026-11-29 — 1 activity")

        // Everything else stays an individual node.
        #expect(Set(agg.individualIDs) == [
            "Actor/hermes", "Actor/jamie", "Project/xdmod", "Session/s1", "Session/s2",
            "Concept/sacct", "Artifact/report-csv", "Repository/aglog",
        ])
        #expect(agg.groupOf["Activity/a1"] == "group:session:Session/s1")
        #expect(agg.groupOf["Knowledge/k2"] == "group:session:Session/s1")
        #expect(agg.groupOf["Concept/sacct"] == nil)
    }

    @Test func sessionGroupingSurvivesHiddenSessionNodes() throws {
        // The session node itself may be type-filtered out; the group still
        // derives from the links, with a fallback title.
        let visible = payload.nodes.filter { $0.type != .session }
        let agg = build(.session, visible: visible)
        #expect(agg.groups.count == 2)
        let s1 = try #require(agg.groups.first { $0.id == "group:session:Session/s1" })
        #expect(s1.label.hasPrefix("Session s1"), "fallback title: \(s1.label)")
        #expect(s1.memberIDs.count == 5)
    }

    // MARK: - Project grouping (activity→session→project chains)

    @Test func projectGroupsRideTheSessionToProjectChain() throws {
        let agg = build(.project)
        #expect(agg.groups.count == 1, "both sessions belong to Project/xdmod")
        let group = try #require(agg.groups.first { $0.id == "group:project:Project/xdmod" })
        #expect(group.memberIDs == ["Activity/a1", "Activity/a2", "Activity/a3", "Activity/a4", "Knowledge/k1", "Knowledge/k2"])
        #expect(group.label == "xdmod — 4 activities · 2 knowledge")
        #expect(agg.individualIDs.count == 8)
        #expect(agg.groupOf["Activity/a3"] == "group:project:Project/xdmod")
    }

    // MARK: - Kind grouping (every node by type)

    @Test func kindGroupsEveryNodeByType() throws {
        let agg = build(.kind)
        #expect(agg.groups.count == 8, "one super-node per node type")
        #expect(agg.individualIDs.isEmpty)
        let activities = try #require(agg.groups.first { $0.id == "group:kind:Activity" })
        #expect(activities.memberIDs.count == 4)
        #expect(activities.label == "Activities — 4")
        #expect(activities.dominantType == .activity)
        let concepts = try #require(agg.groups.first { $0.id == "group:kind:Concept" })
        #expect(concepts.label == "Concepts — 1")
    }

    // MARK: - Link rewiring

    @Test func linksRewireToSuperNodesAndIntraGroupLinksDrop() {
        let agg = build(.session)
        let rendered = Set(agg.individualIDs).union(agg.groups.map(\.id))
        // Every link endpoint is a rendered item (super-node or individual).
        for link in agg.links {
            #expect(rendered.contains(link.source), "unrendered link source \(link.source)")
            #expect(rendered.contains(link.target), "unrendered link target \(link.target)")
        }
        // Intra-group edges are gone: a2→a1 part_of/related_to, k1/k2
        // discovered_in, k2 supersedes k1 — all inside Session/s1's group.
        #expect(agg.links.allSatisfy { $0.source != $0.target })
        // Dedupe: three activities' session edges collapse into one group→s1
        // edge (plus one for s2).
        #expect(agg.links.filter { $0.rel == .session }.count == 2)
        // 23 wire links → 15 rendered (8 dropped as intra-group, 3 deduped).
        #expect(agg.links.count == 15)
        // No duplicates survive.
        let keys = agg.links.map { "\($0.source)→\($0.target):\($0.rel.rawValue)" }
        #expect(keys.count == Set(keys).count)
    }

    @Test func explodedGroupsRenderTheirMembersLinksIndividually() {
        var state = AggregationState(mode: .session)
        state.explode("group:session:Session/s1")
        let agg = build(.session, state: state)
        // The exploded group's member edges render from the members again…
        #expect(agg.links.contains { $0.source == "Activity/a1" && $0.target == "Concept/sacct" && $0.rel == .mentions })
        #expect(agg.links.contains { $0.source == "Activity/a2" && $0.target == "Activity/a1" && $0.rel == .partOf })
        // …while the still-collapsed s2 keeps its edges on the super-node.
        #expect(agg.links.contains { $0.source == "group:session:Session/s2" && $0.rel == .session })
    }

    // MARK: - Explode/collapse state machine

    @Test func explodeCollapseStateMachine() {
        var state = AggregationState()
        #expect(state.mode == .none)

        state.setMode(.session)
        #expect(state.mode == .session)
        #expect(state.explodedGroupIDs.isEmpty, "a mode change resets explosions")

        state.explode("g1")
        #expect(state.isExploded("g1"))
        state.collapse("g1")
        #expect(!state.isExploded("g1"))

        state.explode("g1")
        state.explode("g2")
        state.setMode(.kind)
        #expect(state.mode == .kind)
        #expect(state.explodedGroupIDs.isEmpty)

        // Semantic is the reserved slot: the mode switch is refused.
        state.setMode(.semantic)
        #expect(state.mode == .kind, "semantic grouping is unavailable (M2.5b)")
    }

    @Test func semanticModeIsReservedAndUnavailable() {
        #expect(GroupByMode.semantic.isAvailable == false)
        #expect(GroupByMode.allCases.filter(\.isAvailable).count == 4)
    }

    // MARK: - Explode placement (members laid out locally around the super-node)

    @Test func explodedMembersRingAroundTheAnchor() {
        let group = NodeGroup(
            id: "group:session:Session/s1",
            label: "Session s1 — 3 activities",
            memberIDs: ["a", "b", "c", "d", "e"],
            dominantType: .activity
        )
        let anchor = CGPoint(x: 500, y: 400)
        let positions = GraphAggregation.explodedMemberPositions(group: group, around: anchor)

        #expect(positions.count == 5)
        // Deterministic: same request, same result.
        #expect(positions == GraphAggregation.explodedMemberPositions(group: group, around: anchor))
        // Every member sits on a common ring around the anchor — members are
        // laid out LOCALLY around the super-node position, never flung away.
        let radii = positions.values.map { hypot($0.x - anchor.x, $0.y - anchor.y) }
        #expect(radii.allSatisfy { abs($0 - radii[0]) < 1e-9 })
        // The ring clears the readability separation target.
        #expect(radii[0] >= 32)
    }

    // MARK: - Double-click detection (explode ⇄ collapse)

    @Test func doubleClickDetectionIsDeterministic() {
        var detector = DoubleClickDetector()
        // The #expect macro can't expand mutating calls, so results hoist.
        var result = detector.registerTap(on: "n1", at: CGPoint(x: 10, y: 10), timestamp: 1.0)
        #expect(!result, "first tap is never a double")

        // A different node in between breaks the pair.
        result = detector.registerTap(on: "n2", at: CGPoint(x: 10, y: 10), timestamp: 1.1)
        #expect(!result)

        // Same node, in time, near the first tap: double.
        result = detector.registerTap(on: "n1", at: CGPoint(x: 10, y: 10), timestamp: 2.0)
        #expect(!result)
        result = detector.registerTap(on: "n1", at: CGPoint(x: 14, y: 12), timestamp: 2.2)
        #expect(result, "same node + in time + nearby = double-click")

        // The double is consumed: a tap 0.1s later is a single, not a new double.
        result = detector.registerTap(on: "n1", at: CGPoint(x: 14, y: 12), timestamp: 2.3)
        #expect(!result, "the completed double was consumed")

        // Too slow: not a double.
        result = detector.registerTap(on: "n9", at: CGPoint(x: 10, y: 10), timestamp: 10)
        #expect(!result)
        result = detector.registerTap(on: "n9", at: CGPoint(x: 10, y: 10), timestamp: 10.5)
        #expect(!result, "0.5s apart is too slow")

        // Too far apart: not a double.
        result = detector.registerTap(on: "n7", at: CGPoint(x: 10, y: 10), timestamp: 20)
        #expect(!result)
        result = detector.registerTap(on: "n7", at: CGPoint(x: 500, y: 10), timestamp: 20.1)
        #expect(!result, "490pt apart is too far")
    }
}
