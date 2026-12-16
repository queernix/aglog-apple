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

        // Everything else stays an individual node — the migration-008 corpus
        // adds the Provider/Model/ModelUsage/AgentHarness nodes, which never
        // group by session (only activities and knowledge ride the chain).
        #expect(Set(agg.individualIDs) == [
            "Actor/jamie/hermes", "Actor/jamie", "Actor/maria", "Actor/maria/hermes",
            "Project/xdmod", "Project/model-eval",
            "Session/s1", "Session/s2", "Session/s3",
            "Concept/sacct", "Artifact/report-csv", "Repository/aglog",
            "Provider/openai", "Provider/azure", "Provider/together",
            "Model/openai/gpt-4", "Model/azure/gpt-4", "Model/together/llama-4",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f1971be22c",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f294709993",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f395ec991",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f401581e80",
            "ModelUsage/01a25c62-23c1-760b-b791-c4f57335f1e0",
            "ModelUsage/cd05000697b285d3",
            "AgentHarness/hermes", "AgentHarness/claude-code",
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
        // Only Project/xdmod has sessions with activities in scope;
        // Project/model-eval's lone session (s3) carries no activities, so it
        // forms no group.
        #expect(agg.groups.count == 1)
        let group = try #require(agg.groups.first { $0.id == "group:project:Project/xdmod" })
        #expect(group.memberIDs == ["Activity/a1", "Activity/a2", "Activity/a3", "Activity/a4", "Knowledge/k1", "Knowledge/k2"])
        #expect(group.label == "xdmod — 4 activities · 2 knowledge")
        #expect(agg.individualIDs.count == 27)
        #expect(agg.groupOf["Activity/a3"] == "group:project:Project/xdmod")
    }

    @Test func projectGroupingWithHiddenSessionOmitsMiddleClassAndArranges() throws {
        let payload = try JSONDecoder().decode(GraphPayload.self, from: Data(#"""
        {"nodes":[
          {"id":"Activity/a1","type":"Activity","label":"a1"},
          {"id":"Session/s1","type":"Session","label":"s1"},
          {"id":"Project/p1","type":"Project","label":"p1"},
          {"id":"Concept/unrelated","type":"Concept","label":"unrelated"}
        ],"links":[
          {"source":"Activity/a1","target":"Session/s1","rel":"session"},
          {"source":"Session/s1","target":"Project/p1","rel":"project"}
        ]}
        """#.utf8))
        let visible = payload.nodes.filter { $0.type != .session }
        let agg = GraphAggregation.build(
            nodes: visible,
            links: payload.links,
            state: AggregationState(mode: .project)
        )
        #expect(agg.groups.map(\.id) == ["group:project:Project/p1"])

        let classes = GroupedArrangement.classes(
            groups: agg.groups,
            individualIDs: agg.individualIDs,
            links: agg.links,
            mode: .project
        )
        #expect(classes["group:project:Project/p1"] == 0)
        #expect(classes["Project/p1"] == 0)
        #expect(classes["Concept/unrelated"] == 2)
        #expect(!classes.values.contains(1), "the hidden session leaves no direct satellites")

        let ids = agg.individualIDs + agg.groups.map(\.id)
        let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            (id, CGPoint(x: 200 + Double(index) * 200, y: 300 + Double(index) * 200))
        })
        let arranged = GroupedArrangement.arrange(
            positions: positions,
            classes: classes,
            links: GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups),
            seed: 0
        )
        for id in ids {
            let point = try #require(arranged[id], "\\(id) must be positioned")
            #expect(point.x.isFinite && point.y.isFinite, "\\(id) must have finite coordinates")
        }
    }

    // MARK: - Kind grouping (every node by type)

    @Test func kindGroupsEveryNodeByType() throws {
        let agg = build(.kind)
        #expect(agg.groups.count == 12, "one super-node per node type")
        #expect(agg.individualIDs.isEmpty)
        let activities = try #require(agg.groups.first { $0.id == "group:kind:Activity" })
        #expect(activities.memberIDs.count == 4)
        #expect(activities.label == "Activities — 4")
        #expect(activities.dominantType == .activity)
        let concepts = try #require(agg.groups.first { $0.id == "group:kind:Concept" })
        #expect(concepts.label == "Concepts — 1")
        let usages = try #require(agg.groups.first { $0.id == "group:kind:ModelUsage" })
        #expect(usages.memberIDs.count == 7)
        #expect(usages.label == "Model Usages — 7")
        #expect(usages.dominantType == .modelUsage)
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
        // edge (plus one for s2); the 7 ModelUsage→Session edges render
        // individually — usages never group by session, so their session
        // edges reach the individual session nodes as-is.
        #expect(agg.links.filter { $0.rel == .session }.count == 9)
        // 50 wire links → 42 rendered (5 dropped as intra-group — a2→a1
        // part_of/related_to, k1/k2 discovered_in, k2 supersedes k1; 3
        // deduped — the grouped session/mentions edges; the migration-008
        // structural edges all render: usages, models, providers and
        // harnesses never group by session, so both endpoints stay
        // individuals — as does the migration-006 operated_by tenancy).
        #expect(agg.links.count == 42)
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

        // M2.6: semantic is a REAL mode now — it carries its freshly fetched
        // cluster assignments and resets explosions like every mode change.
        state.explode("g3")
        state.setMode(.semantic, assignments: ["n1": "C1", "n2": "C1"])
        #expect(state.mode == .semantic)
        #expect(state.explodedGroupIDs.isEmpty)
        #expect(state.clusterAssignments == ["n1": "C1", "n2": "C1"])

        // A non-semantic mode clears the assignments (they describe a
        // grouping that no longer exists)…
        state.setMode(.session)
        #expect(state.clusterAssignments.isEmpty)

        // …while an in-mode refresh keeps explosions (a graph re-fetch).
        state.setMode(.semantic, assignments: ["n1": "C1", "n2": "C1", "n3": "C2"])
        state.explode("g4")
        state.updateClusterAssignments(["n1": "C9"])
        #expect(state.clusterAssignments == ["n1": "C9"])
        #expect(state.isExploded("g4"), "an in-mode refresh preserves explosions")
        // The refresh is a no-op outside semantic mode.
        var other = AggregationState(mode: .kind)
        other.updateClusterAssignments(["x": "C1"])
        #expect(other.clusterAssignments.isEmpty)
    }

    @Test func everyGroupByModeIsClientImplementable() {
        let available = GroupByMode.allCases.map(\.isAvailable)
        #expect(available.allSatisfy { $0 })
    }

    // MARK: - Semantic grouping (server /cluster assignments — M2.6)

    /// The vendored cluster.json pins the fixture corpus's assignments:
    /// C1 = {a1, sacct, k1, k2}, C2 = {a2, a3, a4, both projects}, every
    /// other node a singleton.
    private func semanticState(assignments: [String: String]? = nil) -> AggregationState {
        let cluster = assignments ?? (try! Fixtures.decode(ClusterResponse.self, from: "cluster.json")).assignments
        var state = AggregationState(mode: .semantic)
        state.setMode(.semantic, assignments: cluster)
        return state
    }

    @Test func semanticGroupsFollowTheClusterAssignments() throws {
        let agg = build(.semantic, state: semanticState())
        #expect(agg.groups.count == 2, "only C1 and C2 have ≥ 2 members")

        let c1 = try #require(agg.groups.first { $0.id == "group:semantic:C1" })
        #expect(c1.memberIDs == ["Activity/a1", "Concept/sacct", "Knowledge/k1", "Knowledge/k2"])
        #expect(c1.label == "semantic cluster C1 — 1 activity · 2 knowledge")
        // Dominant member type: 2 knowledge beat 1 activity and 1 concept.
        #expect(c1.dominantType == .knowledge)

        let c2 = try #require(agg.groups.first { $0.id == "group:semantic:C2" })
        #expect(c2.memberIDs == ["Activity/a2", "Activity/a3", "Activity/a4", "Project/model-eval", "Project/xdmod"])
        #expect(c2.label == "semantic cluster C2 — 3 activities")
        #expect(c2.dominantType == .activity)

        // Singletons (and unassigned nodes) stay individual: 33 − 9 folded.
        #expect(agg.individualIDs.count == 24)
        #expect(Set(["Actor/jamie/hermes", "Actor/jamie", "Artifact/report-csv",
                     "Repository/aglog", "Session/s1",
                     "Session/s2", "Model/openai/gpt-4"]).isSubset(of: Set(agg.individualIDs)))
        #expect(agg.groupOf["Activity/a1"] == "group:semantic:C1")
        #expect(agg.groupOf["Concept/sacct"] == "group:semantic:C1")
    }

    @Test func semanticSingletonClustersAndUnassignedNodesStayIndividual() {
        // Single-member clusters render as themselves — a one-node super-node
        // communicates no grouping; ditto a node the server never assigned.
        let state = semanticState(assignments: [
            "Activity/a1": "C1", "Activity/a2": "C1", // a real cluster
            "Activity/a3": "C2",                      // singleton cluster
            "Knowledge/k1": "C3", "Knowledge/k2": "C3",
            // Activity/a4 deliberately unassigned.
        ])
        let agg = build(.semantic, state: state)
        #expect(agg.groups.map(\.id) == ["group:semantic:C1", "group:semantic:C3"])
        #expect(agg.individualIDs.contains("Activity/a3"))
        #expect(agg.individualIDs.contains("Activity/a4"))
    }

    @Test func semanticGroupsWithoutActivitiesOrKnowledgeLabelByCount() throws {
        let state = semanticState(assignments: ["Actor/jamie/hermes": "C1", "Actor/maria/hermes": "C1"])
        let agg = build(.semantic, state: state)
        let group = try #require(agg.groups.first)
        #expect(group.label == "semantic cluster C1 — 2 nodes")
    }

    @Test func semanticGroupingSurvivesTypeFilters() {
        // Hide knowledge AND concepts (both embed post-migration-003): C1
        // drops to one member (a1) → no super-node; C2 keeps its three
        // activities (+ the project). Group membership derives from the
        // VISIBLE graph.
        let visible = payload.nodes.filter { $0.type != .knowledge && $0.type != .concept }
        let agg = build(.semantic, state: semanticState(), visible: visible)
        #expect(agg.groups.map(\.id) == ["group:semantic:C2"])
        #expect(agg.individualIDs.contains("Activity/a1"), "C1 collapsed to a singleton")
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
