import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// Plan Step 2d — GROUPED LAYOUTS ARE TOPOLOGY-AWARE PARTICLE CLOUDS
/// (USER-DIRECTED 2026-12-02, the binding spec): groups contract inward,
/// direct-edge satellites occupy a middle band, nodes with no direct edge to
/// the grouping category go outward — satellite→group edges run RADIALLY
/// instead of crossing the packed interior — and the fill is organic
/// (seeded-stochastic by available space, never an even lattice).
///
/// Gates here:
/// - classification semantics per grouping mode (project/session/kind/
///   semantic), derived from the GraphAggregation model;
/// - band ordering: every inner-class radius < every outer-class radius
///   (measured around the arrangement center), middle band between;
/// - CROSSING PRESSURE (the measurable goal): edges passing within
///   `GraphViewport.baseNodeRadius` of a non-endpoint node, RED (force-only)
///   vs GREEN (arranged) on the density-matched fixture grouped by EACH
///   mode — thresholds picked from the measured RED values;
/// - minimum separation ≥ the 24pt readability gate after arrangement;
/// - determinism: identical input ⇒ byte-identical output;
/// - fill-view invariants through GraphModel (viewport untouched, visible
///   rect covered at the current zoom) and exploded groups keeping their
///   members on the ring (members stay with their group's band).
@MainActor
@Suite("Grouped arrangement (topology-aware particle clouds)")
struct GroupedArrangementTests {
    /// The drawn node radius at scale 1 — the crossing-pressure stick.
    static let crossingRadius: Double = GraphViewport.baseNodeRadius

    private let payload: GraphPayload = try! Fixtures.decode(GraphPayload.self, from: "graph.json")

    // MARK: - Fixtures / helpers

    /// The density-matched graph grouped by `mode`: the aggregation, the
    /// force-only positions (RED), the classification, and the arranged
    /// positions (GREEN).
    private func densityGrouped(
        _ mode: GroupByMode,
        assignments: [String: String] = [:]
    ) throws -> (agg: GraphAggregation, before: [String: CGPoint], after: [String: CGPoint], classes: [String: Int]) {
        let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
        var state = AggregationState(mode: .none)
        state.setMode(mode, assignments: assignments)
        let agg = GraphAggregation.build(nodes: nodes, links: links, state: state)
        let ids = agg.individualIDs + agg.groups.map(\.id)
        let layout = ForceLayout(
            nodes: ids.map(ForceLayout.LayoutNode.init(id:)),
            links: agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        )
        let before = layout.compute().positions
        let classes = GroupedArrangement.classes(
            groups: agg.groups,
            individualIDs: agg.individualIDs,
            links: agg.links,
            mode: mode
        )
        let after = GroupedArrangement.arrange(
            positions: before,
            classes: classes,
            links: GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups),
            seed: 0
        )
        return (agg, before, after, classes)
    }

    private func pressure(_ positions: [String: CGPoint], _ agg: GraphAggregation) -> Int {
        ReadabilityMetrics.edgeNodeCrossings(
            positions: positions,
            links: agg.links.map { (source: $0.source, target: $0.target) },
            nodeRadius: Self.crossingRadius
        )
    }

    /// The ForceLayout output canvas center — the arrangement's band center.
    private let bandCenter = CGPoint(x: 500, y: 500)

    private func radius(_ p: CGPoint) -> Double { hypot(p.x - bandCenter.x, p.y - bandCenter.y) }

    /// Per-class radii around the band center, ascending class order,
    /// only classes with positioned members.
    private func radiiByClass(_ positions: [String: CGPoint], _ classes: [String: Int]) -> [(cls: Int, radii: [Double])] {
        var byClass: [Int: [Double]] = [:]
        for (id, cls) in classes {
            guard let p = positions[id] else { continue }
            byClass[cls, default: []].append(radius(p))
        }
        return byClass.keys.sorted().map { ($0, byClass[$0]!.sorted()) }
    }

    private func requirePositionedAndFinite(_ positions: [String: CGPoint], ids: [String]) throws {
        for id in ids.sorted() {
            let point = try #require(positions[id], "\\(id) must be positioned")
            #expect(point.x.isFinite && point.y.isFinite, "\\(id) must have finite coordinates")
        }
    }

    // MARK: - Classification semantics (per grouping mode)

    @Test func projectModeClassification() throws {
        let agg = GraphAggregation.build(
            nodes: payload.nodes, links: payload.links, state: AggregationState(mode: .project)
        )
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .project
        )
        // Class 0 — the category: the super-node, its members, AND the
        // Project anchor node that stayed individual (the group key IS the
        // project's id; grouping by project must not fling the project node
        // to the outer band).
        #expect(classes["group:project:Project/xdmod"] == 0)
        #expect(classes["Project/xdmod"] == 0, "the project anchor node is the category")
        for member in ["Activity/a1", "Activity/a2", "Activity/a3", "Activity/a4", "Knowledge/k1", "Knowledge/k2"] {
            #expect(classes[member] == 0, "\(member) stays with its group")
        }
        // Class 1 — direct satellites: sessions (group→session edges), plus
        // everything with an edge to the project anchor or the group. The
        // 008 corpus adds the shared-model satellites: the other project
        // (co_mention to the anchor) and the two activity-linked usages.
        for id in ["Session/s1", "Session/s2", "Concept/sacct", "Artifact/report-csv", "Actor/jamie", "Repository/aglog", "Project/model-eval",
                    "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571", "ModelUsage/01a25c62-23c1-760b-b791-c4f395ec991"] {
            #expect(classes[id] == 1, "\(id) has a direct edge to the category")
        }
        // Class 2 — no direct edge to the category: the session actors and
        // the global model infrastructure are reachable only through
        // class-1 nodes (sessions, usages).
        #expect(classes["Actor/jamie/hermes"] == 2)
        #expect(classes["Model/openai/gpt-4"] == 2)
        #expect(classes["AgentHarness/hermes"] == 2)
    }

    @Test func sessionModeClassification() throws {
        let agg = GraphAggregation.build(
            nodes: payload.nodes, links: payload.links, state: AggregationState(mode: .session)
        )
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .session
        )
        // Class 0 — super-nodes + the session anchor nodes (the group keys).
        #expect(classes["group:session:Session/s1"] == 0)
        #expect(classes["group:session:Session/s2"] == 0)
        #expect(classes["Session/s1"] == 0, "the session anchor node is the category")
        #expect(classes["Session/s2"] == 0)
        for member in ["Activity/a1", "Activity/a2", "Activity/a3", "Activity/a4", "Knowledge/k1", "Knowledge/k2"] {
            #expect(classes[member] == 0)
        }
        // Class 1 — direct satellites of the sessions/groups: the project,
        // the session actors (s1→actor edges), and the usages whose session
        // edges reach the session anchors.
        for id in ["Project/xdmod", "Actor/jamie/hermes", "Actor/jamie", "Concept/sacct", "Artifact/report-csv", "Repository/aglog",
                    "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571", "ModelUsage/cd05000697b285d3"] {
            #expect(classes[id] == 1, "\(id) has a direct edge to a session/group")
        }
        // The 008 corpus has genuine class-2 stragglers now: Session/s3 has
        // no group (model-eval's sessions carry no activities), so maria's
        // whole project subgraph and the global model infrastructure hang
        // off class-1 nodes only.
        #expect(classes["Session/s3"] == 2)
        #expect(classes["Actor/maria/hermes"] == 2)
        #expect(classes["Model/openai/gpt-4"] == 2)
    }

    @Test func kindModeClassification() throws {
        let agg = GraphAggregation.build(
            nodes: payload.nodes, links: payload.links, state: AggregationState(mode: .kind)
        )
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .kind
        )
        // Kind mode folds EVERY node — only super-nodes exist, all class 0;
        // there is no periphery to order.
        #expect(agg.individualIDs.isEmpty)
        #expect(agg.groups.count == 12)
        #expect(classes.values.allSatisfy { $0 == 0 })
    }

    @Test func semanticModeClassification() throws {
        var state = AggregationState(mode: .none)
        let assignments = try Fixtures.decode(ClusterResponse.self, from: "cluster.json").assignments
        state.setMode(.semantic, assignments: assignments)
        let agg = GraphAggregation.build(nodes: payload.nodes, links: payload.links, state: state)
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .semantic
        )
        // Class 0 — the cluster super-nodes and their members (semantic
        // keys are cluster ids, not node ids — no anchors).
        #expect(classes["group:semantic:C1"] == 0)
        #expect(classes["group:semantic:C2"] == 0)
        #expect(classes["Activity/a1"] == 0)
        // Post-migration-003: the embedded concept and project fold INTO
        // their clusters as class-0 members.
        #expect(classes["Concept/sacct"] == 0)
        #expect(classes["Project/xdmod"] == 0)
        // Class 1 — direct satellites: sessions (C-members' session edges),
        // the artifact/actor the members link to, and the 008 additions —
        // the second session's anchor ride (s3→C2 project edge) and the
        // activity-linked usages.
        for id in ["Session/s1", "Session/s2", "Artifact/report-csv", "Actor/jamie", "Repository/aglog", "Session/s3",
                    "ModelUsage/01a25c62-23c1-760b-b791-c4f06562e571"] {
            #expect(classes[id] == 1, "\(id) has a direct edge to a cluster")
        }
        // Class 2 — reachable only through class-1 nodes: the session actors
        // and the global model infrastructure.
        for id in ["Actor/jamie/hermes"] {
            #expect(classes[id] == 2)
        }
    }

    @Test func classificationIsExplodeInvariant() throws {
        // Edges through an EXPLODED group's members classify through their
        // group — exploding must not re-classify the rest of the graph.
        let collapsedState = AggregationState(mode: .session)
        var explodedState = AggregationState(mode: .session)
        explodedState.explode("group:session:Session/s1")
        let collapsed = GraphAggregation.build(nodes: payload.nodes, links: payload.links, state: collapsedState)
        let exploded = GraphAggregation.build(nodes: payload.nodes, links: payload.links, state: explodedState)
        #expect(exploded.links.contains { $0.source == "Activity/a1" }, "the exploded group renders member edges")
        let a = GroupedArrangement.classes(
            groups: collapsed.groups, individualIDs: collapsed.individualIDs, links: collapsed.links, mode: .session
        )
        let b = GroupedArrangement.classes(
            groups: exploded.groups, individualIDs: exploded.individualIDs, links: exploded.links, mode: .session
        )
        #expect(a == b, "explode state must not change classification")
        #expect(b["Concept/sacct"] == 1, "a member's edge classifies as its group's edge")
    }

    // MARK: - Arrangement mechanics (pure value, synthetic positions)

    @Test func singleClassInputKeepsTheForceLayout() {
        // One class = nothing to order against (kind mode): the force
        // result IS the arrangement — untouched.
        let positions: [String: CGPoint] = [
            "a": CGPoint(x: 100, y: 100), "b": CGPoint(x: 400, y: 300), "c": CGPoint(x: 800, y: 700),
        ]
        let classes = ["a": 0, "b": 0, "c": 0]
        #expect(GroupedArrangement.arrange(positions: positions, classes: classes) == positions)
        // Trivial inputs pass through too.
        #expect(GroupedArrangement.arrange(positions: positions, classes: [:]) == positions)
        #expect(GroupedArrangement.arrange(positions: [:], classes: classes).isEmpty)
    }

    @Test func missingMiddleClassWithOneOuterNodeDoesNotTrap() throws {
        let positions = [
            "category": CGPoint(x: 500, y: 500),
            "outer": CGPoint(x: 800, y: 500),
        ]
        let classes = ["category": 0, "outer": 2]
        let arranged = GroupedArrangement.arrange(positions: positions, classes: classes)
        try requirePositionedAndFinite(arranged, ids: Array(positions.keys))
    }

    @Test func missingMiddleClassWithSeveralOuterNodesDoesNotTrap() throws {
        let positions = [
            "category": CGPoint(x: 500, y: 500),
            "outer-a": CGPoint(x: 100, y: 100),
            "outer-b": CGPoint(x: 900, y: 100),
            "outer-c": CGPoint(x: 100, y: 900),
            "outer-d": CGPoint(x: 900, y: 900),
        ]
        let classes = [
            "category": 0,
            "outer-a": 2, "outer-b": 2, "outer-c": 2, "outer-d": 2,
        ]
        let arranged = GroupedArrangement.arrange(positions: positions, classes: classes)
        try requirePositionedAndFinite(arranged, ids: Array(positions.keys))
    }

    @Test func missingOuterClassDoesNotTrap() throws {
        let positions = [
            "category": CGPoint(x: 500, y: 500),
            "satellite-a": CGPoint(x: 300, y: 500),
            "satellite-b": CGPoint(x: 700, y: 500),
        ]
        let classes = ["category": 0, "satellite-a": 1, "satellite-b": 1]
        let arranged = GroupedArrangement.arrange(positions: positions, classes: classes)
        try requirePositionedAndFinite(arranged, ids: Array(positions.keys))
    }

    @Test func bandOrderingHoldsStrictly() throws {
        let fixture = try densityGrouped(.project)
        let bands = radiiByClass(fixture.after, fixture.classes)
        // All three classes exist on the project-grouped density fixture.
        #expect(bands.map(\.cls) == [0, 1, 2])
        // HARD gate: the cluster zone (groups AND their satellites)
        // contracts strictly inside the class-2 band.
        #expect(bands[0].radii.max()! < bands[2].radii.min()!, "class 0 must contract inside class 2")
        #expect(bands[1].radii.max()! < bands[2].radii.min()!, "the satellite clusters must sit inside class 2")
        // SOFT middle gate (the plan's "softened equivalent if you blend"):
        // satellites ring their category nodes, so their RADII interleave
        // with class 0 — but the ring geometry orders the classes by RMS
        // radius (E[|sat|²] = |anchor|² + ring² ≥ |anchor|²).
        func rms(_ radii: [Double]) -> Double {
            (radii.map { $0 * $0 }.reduce(0, +) / Double(radii.count)).squareRoot()
        }
        #expect(rms(bands[0].radii) < rms(bands[1].radii), "RMS(class 0) < RMS(class 1)")
        #expect(rms(bands[1].radii) < rms(bands[2].radii), "RMS(class 1) < RMS(class 2)")
        print("[arrangement] project RMS radii: c0 \(String(format: "%.0f", rms(bands[0].radii))), c1 \(String(format: "%.0f", rms(bands[1].radii))), c2 \(String(format: "%.0f", rms(bands[2].radii))); zones: cluster ≤ \(String(format: "%.0f", bands[1].radii.max()!)) < outer ≥ \(String(format: "%.0f", bands[2].radii.min()!))")
    }

    @Test func satellitesPointRadiallyAtTheCategory() throws {
        // THE structural gate (the user's complaint, quantified): a
        // satellite→category edge must run RADIALLY — within 60° of the
        // inward radial direction at the satellite — instead of crossing
        // the packed middle. Measured on the project-grouped density
        // fixture: the force-only layout (RED) had 37/75 spokes radial; the
        // arrangement makes it 75/75.
        let fixture = try densityGrouped(.project)
        let runs: [(label: String, positions: [String: CGPoint], minimum: Int)] = [
            ("RED", fixture.before, 30),
            ("GREEN", fixture.after, 75),
        ]
        for run in runs {
            var radial = 0
            var total = 0
            for link in fixture.agg.links {
                guard let a = run.positions[link.source], let b = run.positions[link.target] else { continue }
                let scls = fixture.classes[link.source] ?? -1
                let tcls = fixture.classes[link.target] ?? -1
                guard (scls == 0 && tcls == 1) || (scls == 1 && tcls == 0) else { continue }
                total += 1
                let satellite = scls == 1 ? a : b
                let category = scls == 1 ? b : a
                let edgeX = Double(category.x - satellite.x)
                let edgeY = Double(category.y - satellite.y)
                let radialX = Double(satellite.x) - bandCenter.x
                let radialY = Double(satellite.y) - bandCenter.y
                let dot = (edgeX * radialX + edgeY * radialY)
                    / (hypot(edgeX, edgeY) * hypot(radialX, radialY))
                if dot < -0.5 { radial += 1 } // within 60° of inward-radial
            }
            print("[arrangement] \(run.label) radial spokes: \(radial)/\(total)")
            #expect(radial >= run.minimum, "\(run.label): only \(radial)/\(total) satellite→category spokes run radially")
        }
    }

    @Test func fillIsOrganicNotALattice() throws {
        let fixture = try densityGrouped(.project)
        // Irregular radii in the outer band: not all members on one ring.
        let outerRadii = radiiByClass(fixture.after, fixture.classes).last { $0.cls == 2 }?.radii ?? []
        if outerRadii.count >= 3 {
            let distinct = Set(outerRadii.map { String(format: "%.2f", $0) })
            #expect(distinct.count >= 3, "the outer band must have irregular radii")
        }
        // Irregular bearings: the outer band's angles are NOT evenly spaced
        // (force bearings + bounded jitter, never a perfect fan).
        let outerIDs = fixture.after.keys.filter { fixture.classes[$0] == 2 }.sorted()
        if outerIDs.count >= 3 {
            let angles = outerIDs
                .map { atan2(fixture.after[$0]!.y - bandCenter.y, fixture.after[$0]!.x - bandCenter.x) }
                .sorted()
            var gaps: [Double] = []
            for i in angles.indices {
                var gap = angles[(i + 1) % angles.count] - angles[i]
                if i == angles.count - 1 { gap += 2 * .pi }
                gaps.append(gap)
            }
            #expect(gaps.max()! - gaps.min()! > 1e-6, "bearings must not be evenly spaced (lattice)")
        }
        // Irregular rings: the largest satellite ring's members sit at
        // varying distances from their anchor (seeded ±25% jitter — never
        // a geometric circle).
        let links = GroupedArrangement.resolvedLinks(fixture.agg.links, groups: fixture.agg.groups)
        var anchorOf: [String: String] = [:]
        for link in links {
            let s = fixture.classes[link.source]
            let t = fixture.classes[link.target]
            if s == 0, t == 1 { anchorOf[link.target] = min(anchorOf[link.target] ?? link.source, link.source) }
            if t == 0, s == 1 { anchorOf[link.source] = min(anchorOf[link.source] ?? link.target, link.target) }
        }
        var byAnchor: [String: [String]] = [:]
        for (satellite, anchor) in anchorOf { byAnchor[anchor, default: []].append(satellite) }
        if let biggest = byAnchor.max(by: { $0.value.count < $1.value.count }), biggest.value.count >= 3 {
            let anchor = fixture.after[biggest.key]!
            let distances = Set(biggest.value.map { satellite in
                let p = fixture.after[satellite]!
                return String(format: "%.1f", hypot(p.x - anchor.x, p.y - anchor.y))
            })
            #expect(distances.count >= 3, "a ring of \(biggest.value.count) satellites must have irregular radii")
        }
    }

    @Test func arrangementIsDeterministic() throws {
        let fixture = try densityGrouped(.session)
        let links = GroupedArrangement.resolvedLinks(fixture.agg.links, groups: fixture.agg.groups)
        let again = GroupedArrangement.arrange(
            positions: fixture.before,
            classes: fixture.classes,
            links: links,
            seed: 0
        )
        #expect(fixture.after == again, "identical input ⇒ byte-identical output")
        // A different seed produces a different cloud (the stochasticity is
        // real, just reproducible).
        let reseeded = GroupedArrangement.arrange(
            positions: fixture.before,
            classes: fixture.classes,
            links: links,
            seed: 7
        )
        #expect(reseeded != fixture.after)
        // Canonical-order stability: the same link multiset in a different
        // order produces the SAME cloud (server link order must not matter).
        let shuffled = GroupedArrangement.arrange(
            positions: fixture.before,
            classes: fixture.classes,
            links: links.reversed(),
            seed: 0
        )
        #expect(shuffled == fixture.after, "link order must not change the arrangement")
    }

    @Test func minimumSeparationHoldsAfterArrangement() throws {
        for mode in GroupByMode.allCases where mode != .none {
            let fixture = try densityGrouped(mode, assignments: mode == .semantic ? DensityMatchedGraph.semanticAssignments() : [:])
            let separation = ReadabilityMetrics.minimumSeparation(positions: fixture.after)
            print("[arrangement] \(mode.rawValue) min separation = \(String(format: "%.1f", separation))pt (gate 24pt)")
            #expect(separation >= 24, "\(mode.rawValue) arrangement separation \(separation)pt < 24pt gate")
        }
    }

    // MARK: - Crossing pressure (RED → GREEN, per mode, density fixture)
    //
    // Edge-node crossing pressure = edges whose segment passes within
    // `GraphViewport.baseNodeRadius` (8pt) of a non-endpoint node's center,
    // counted per (edge, node) pair. Thresholds picked from the measured
    // RED values on the density-matched fixture (deterministic — the
    // seeded layout reproduces them exactly):
    //   project:  RED 293 → GREEN 242 (−17%)
    //   session:  RED 378 → GREEN 340 (−10%)
    //   semantic: RED 378 → GREEN 305 (−19%)
    //   kind:     single-class passthrough (nothing to order: 8 super-nodes).
    // The structural companion gate (`satellitesPointRadiallyAtTheCategory`)
    // pins the complaint itself: 100% of satellite→category spokes run
    // radially after the pass (49% before).

    @Test func crossingPressureDropsOnProjectGrouping() throws {
        let fixture = try densityGrouped(.project)
        let red = pressure(fixture.before, fixture.agg)
        let green = pressure(fixture.after, fixture.agg)
        print("[crossing] project: RED \(red) → GREEN \(green)")
        #expect(red == 293, "the RED baseline drifted (was measured 293): \(red)")
        #expect(green <= 250, "project GREEN cap: measured 242, gate 250, got \(green)")
        #expect(Double(green) < 0.86 * Double(red), "project must drop ≥14%: RED \(red) GREEN \(green)")
    }

    @Test func crossingPressureDropsOnSessionGrouping() throws {
        let fixture = try densityGrouped(.session)
        let red = pressure(fixture.before, fixture.agg)
        let green = pressure(fixture.after, fixture.agg)
        print("[crossing] session: RED \(red) → GREEN \(green)")
        #expect(red == 378, "the RED baseline drifted (was measured 378): \(red)")
        #expect(green <= 350, "session GREEN cap: measured 340, gate 350, got \(green)")
        #expect(Double(green) < 0.93 * Double(red), "session must drop ≥7%: RED \(red) GREEN \(green)")
    }

    @Test func crossingPressureStaysLowOnKindGrouping() throws {
        // Kind mode folds every node: the aggregated graph is 8 super-nodes
        // — nothing to order (single class), so the force result stands.
        let fixture = try densityGrouped(.kind)
        let red = pressure(fixture.before, fixture.agg)
        let green = pressure(fixture.after, fixture.agg)
        print("[crossing] kind: RED \(red) → GREEN \(green)")
        #expect(fixture.after == fixture.before, "single-class: force result untouched")
        #expect(green <= 4, "8 super-nodes must not tangle: \(green)")
    }

    @Test func crossingPressureDropsOnSemanticGrouping() throws {
        let fixture = try densityGrouped(.semantic, assignments: DensityMatchedGraph.semanticAssignments())
        let red = pressure(fixture.before, fixture.agg)
        let green = pressure(fixture.after, fixture.agg)
        print("[crossing] semantic: RED \(red) → GREEN \(green)")
        #expect(red == 378, "the RED baseline drifted (was measured 378): \(red)")
        #expect(green <= 320, "semantic GREEN cap: measured 305, gate 320, got \(green)")
        #expect(Double(green) < 0.85 * Double(red), "semantic must drop ≥15%: RED \(red) GREEN \(green)")
    }

    @Test func bandOrderingHoldsOnEveryGroupedMode() throws {
        for mode in GroupByMode.allCases where mode != .none {
            let fixture = try densityGrouped(mode, assignments: mode == .semantic ? DensityMatchedGraph.semanticAssignments() : [:])
            let bands = radiiByClass(fixture.after, fixture.classes)
            guard bands.count >= 2 else { continue } // kind mode: single class
            func rms(_ radii: [Double]) -> Double {
                (radii.map { $0 * $0 }.reduce(0, +) / Double(radii.count)).squareRoot()
            }
            // Hard: every inner-class node inside every CLASS-2 node (the
            // plan's hard wording; the 0↔1 middle is the blended part).
            if let outerBand = bands.last(where: { $0.cls == 2 }) {
                for inner in bands where inner.cls < 2 {
                    #expect(
                        inner.radii.max()! < outerBand.radii.min()!,
                        "\(mode.rawValue): class \(inner.cls) must contract inside the class-2 band"
                    )
                }
            }
            // Soft (blended middle): RMS ordering across classes.
            for i in bands.indices.dropLast() {
                #expect(
                    rms(bands[i].radii) < rms(bands[i + 1].radii),
                    "\(mode.rawValue): RMS(class \(bands[i].cls)) must sit inside RMS(class \(bands[i + 1].cls))"
                )
            }
        }
    }

    // MARK: - GraphModel integration (fill-view rule + explode binding)

    @MainActor
    private final class DensityStubService: AglogServicing {
        let graph: GraphPayload
        init(nodes: [GraphNode], links: [GraphLink]) {
            self.graph = GraphPayload(nodes: nodes, links: links)
        }
        func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { graph }
        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }
        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
        }
        func projects(ref: String?) async throws -> [ProjectSummary] { [] }
        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            try Fixtures.decode(Timeline.self, from: "timeline.json")
        }
        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }
        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            ClusterResponse(assignments: DensityMatchedGraph.semanticAssignments(), k: k ?? 5, generatedAt: "test")
        }
        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    @MainActor
    private func densityModel(canvas: CGSize? = nil) async throws -> GraphModel {
        let (nodes, links) = try DensityMatchedGraph.groupedWireGraph()
        let service = DensityStubService(nodes: nodes, links: links)
        let model = GraphModel(service: { service })
        await model.load()
        if let canvas { model.canvasSize = canvas }
        return model
    }

    @Test func modelAppliesTheArrangementAndKeepsTheFillViewRule() async throws {
        // THE fill-view invariants with the arrangement live: the grouped
        // layout fills the visible rect at the CURRENT zoom and the
        // viewport value is never touched.
        let model = try await densityModel(canvas: CGSize(width: 1000, height: 800))
        model.setZoomScale(1.75)
        model.pan(by: CGSize(width: 140, height: -90))
        let viewportBefore = model.viewport

        await model.setGrouping(.project)

        #expect(model.viewport == viewportBefore, "a grouping change must never mutate the viewport")
        let bounds = model.contentBounds
        let onScreen = CGSize(
            width: bounds.width * model.viewport.scale,
            height: bounds.height * model.viewport.scale
        )
        #expect(onScreen.width >= 1000 - 0.5, "content width \(onScreen.width)pt does not fill the 1000pt canvas")
        #expect(onScreen.height >= 800 - 0.5, "content height \(onScreen.height)pt does not fill the 800pt canvas")
    }

    @Test func modelGroupedPositionsAreTheArrangedLayoutNotTheForceBlob() async throws {
        // Without canvas wiring there is no fill transform, so the model's
        // raw grouped positions are observable: they must EQUAL the
        // independent force-layout + arrangement recomputation over the
        // same inputs — and DIFFER from the force-only RED positions (the
        // pass is live in the model, not just in the pure tests).
        let model = try await densityModel(canvas: nil)
        await model.setGrouping(.project)

        let agg = GraphAggregation.build(
            nodes: model.visibleNodes, links: model.payload?.links ?? [], state: model.aggregation
        )
        let ids = agg.individualIDs + agg.groups.map(\.id)
        let layout = ForceLayout(
            nodes: ids.map(ForceLayout.LayoutNode.init(id:)),
            links: agg.links.map { ForceLayout.LayoutLink(source: $0.source, target: $0.target) },
            seed: 0
        )
        let red = layout.compute().positions
        let classes = GroupedArrangement.classes(
            groups: agg.groups, individualIDs: agg.individualIDs, links: agg.links, mode: .project
        )
        let green = GroupedArrangement.arrange(
            positions: red,
            classes: classes,
            links: GroupedArrangement.resolvedLinks(agg.links, groups: agg.groups),
            seed: 0
        )

        for id in ids {
            let position = try #require(model.position(of: id), "\(id) positioned")
            #expect(position == green[id], "\(id) must sit at the ARRANGED position")
            #expect(position != red[id], "\(id) must not sit at the force-only position")
        }
        // The crossing gate at integration level, on the model's own output.
        let modelPressure = ReadabilityMetrics.edgeNodeCrossings(
            positions: Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                model.position(of: id).map { (id, $0) }
            }),
            links: agg.links.map { (source: $0.source, target: $0.target) },
            nodeRadius: Self.crossingRadius
        )
        print("[crossing] model project pressure = \(modelPressure)")
        #expect(modelPressure == pressure(green, agg))
    }

    @MainActor
    private func currentGroups(_ model: GraphModel) -> [NodeGroup] {
        GraphAggregation.build(
            nodes: model.visibleNodes, links: model.payload?.links ?? [], state: model.aggregation
        ).groups
    }

    @MainActor
    private func currentIndividuals(_ model: GraphModel) -> [String] {
        GraphAggregation.build(
            nodes: model.visibleNodes, links: model.payload?.links ?? [], state: model.aggregation
        ).individualIDs
    }

    @Test func modelGroupedLayoutStaysDeterministicWithTheArrangement() async throws {
        let a = try await densityModel(canvas: CGSize(width: 1000, height: 800))
        let b = try await densityModel(canvas: CGSize(width: 1000, height: 800))
        a.setZoomScale(1.3)
        b.setZoomScale(1.3)
        await a.setGrouping(.project)
        await b.setGrouping(.project)
        #expect(a.displayNodes.count == b.displayNodes.count)
        for node in a.displayNodes {
            #expect(a.position(of: node.id) == b.position(of: node.id), "position drift: \(node.id)")
        }
    }

    @Test func groupedSeparationGateHoldsThroughTheModel() async throws {
        // No canvas wiring → no fill transform: the RAW arranged positions
        // are observable and must clear the 24pt readability gate.
        let model = try await densityModel(canvas: nil)
        await model.setGrouping(.project)
        var positions: [String: CGPoint] = [:]
        for node in model.displayNodes {
            if let p = model.position(of: node.id) { positions[node.id] = p }
        }
        let separation = ReadabilityMetrics.minimumSeparation(positions: positions)
        print("[arrangement] model project separation = \(String(format: "%.1f", separation))pt (gate 24pt)")
        #expect(separation >= 24, "grouped model separation \(separation)pt < 24pt gate")
    }

    @Test func explodedGroupsKeepTheirMembersOnTheRingInsideTheBands() async throws {
        // The hull/spokes binding is visual structure: exploded members
        // stay with their group (a ring around the super-node, which sits
        // in the contracted inner band).
        let model = try await densityModel(canvas: nil)
        await model.setGrouping(.project)
        let groups = currentGroups(model)
        let bigGroup = try #require(groups.max { $0.memberIDs.count < $1.memberIDs.count })
        model.toggleGroup(bigGroup.id)

        let anchor = try #require(model.position(of: bigGroup.id))
        var memberRadii: [Double] = []
        for member in bigGroup.memberIDs {
            let p = try #require(model.position(of: member), "\(member) positioned while exploded")
            memberRadii.append(hypot(p.x - anchor.x, p.y - anchor.y))
        }
        let ringRadius = max(60, 24 * Double(bigGroup.memberIDs.count).squareRoot())
        #expect(memberRadii.allSatisfy { abs($0 - ringRadius) < 1e-9 }, "members ring the super-node")
        #expect(model.explodedGroupRegions.count == 1, "the hull/spokes binding renders")

        // The super-node (class 0) stays contracted INSIDE every class-2
        // individual — explode never reorders the bands.
        let classes = GroupedArrangement.classes(
            groups: groups, individualIDs: currentIndividuals(model), links: model.displayLinks, mode: .project
        )
        let center = CGPoint(x: 500, y: 500)
        let anchorRadius = hypot(anchor.x - center.x, anchor.y - center.y)
        for node in model.displayNodes where classes[node.id] == 2 {
            let p = try #require(model.position(of: node.id))
            #expect(
                hypot(p.x - center.x, p.y - center.y) > anchorRadius,
                "\(node.id) (class 2) must stay outside the group's band"
            )
        }
    }
}
