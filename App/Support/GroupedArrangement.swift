import CoreGraphics
import Foundation

/// GroupedArrangement — the topology-aware "particle cloud" pass for GROUPED
/// layouts (USER-DIRECTED 2026-12-02, plan Step 2d — THE binding spec):
///
/// "avoid having all the nodes be inside the perimeter… with group by project
/// all of the nodes with direct edges to the project form a perimeter at the
/// edge of the canvas and then children of those nodes are inside the
/// perimeter, which makes them overlap with edges unnecessarily. Nodes
/// without direct edges to the category we are grouping by should be outside
/// and nodes with direct edges can be contracted inwards to accommodate that.
/// Nodes can also fill in a little more stochastically based on available
/// space rather than trying to do an even, geometric layout. This should be
/// treated more like a cloud of particles."
///
/// The failure being fixed: the force layout centers high-degree hubs with
/// their neighbors ringing them; in grouped graphs the SUPER-NODES are the
/// hubs, so their many satellites ring them at what the cover-scale turns
/// into the canvas perimeter, and second-order nodes sit INSIDE that ring —
/// satellite→interior edges then cross the packed middle.
///
/// The pass (pure value math over the ForceLayout output canvas — same
/// discipline as ForceLayout: no UI, no global state, `Sendable`):
///
/// 1. CLASSIFY by distance from the grouping CATEGORY on the AGGREGATED
///    graph (per mode — see `classes(groups:individualIDs:links:mode:)`):
///    class 0 = the category (super-nodes + the anchor node that stayed
///    individual), class 1 = direct-edge satellites, class 2 = no direct
///    edge to the category.
/// 2. ARRANGE in soft radial bands AROUND the canvas center — class 0
///    contracts inward, class 1 in a middle band, class 2 outward — so
///    satellite→group edges run RADIALLY instead of crossing the interior.
///    Bands are soft, not shells: every node KEEPS its force bearing (±
///    seeded jitter bounded by the class's mean angular spacing — local
///    neighborhoods survive), and within a band the force radius rank order
///    is preserved, plus seeded jitter on both radius and angle — an
///    irregular particle cloud, never an even ring or lattice.
/// 3. RELAX separation with the bands as hard radial clamps (band-clamped
///    Gauss–Seidel, walls at the canvas margin) — the readability floor
///    holds while band ordering is preserved BY CONSTRUCTION (inter-band
///    gaps exceed the relaxation's clamp slack).
///
/// ASPECT-NATIVE OUTPUT (the fill-view bug, user report 2026-12-03: "fitting
/// the graph to the current view isn't working right. in semantic clustering,
/// for instance, there are a few nodes closely grouped in the middle and the
/// rest are outside the viewport"): the band math runs in the NORMALIZED
/// square disc, then the output is mapped ANISOTROPICALLY to the VISIBLE
/// RECT's aspect (`aspect` = canvas width/height — the same ratio at every
/// zoom). The fill transform (`GraphModel.fillVisibleViewport`) scales
/// UNIFORMLY to COVER the visible rect, so a SQUARE arrangement on a
/// non-square view always crops the overflowing axis — on the live semantic
/// universe (one giant cluster folded to a single super-node + 105 singleton
/// individuals) the count-sized class-0 disc pinched the graph's mass to the
/// middle while the singleton band sprawled into the cropped caps: "a few
/// nodes closely grouped in the middle and the rest are outside the
/// viewport". With the aspect carried by the arrangement itself, the mapped
/// cloud's bounding box matches the visible rect — the cover scale maps it
/// on with (nearly) no crop and the WHOLE cloud lands inside the view. Both
/// stretch factors are ≥ 1 (the larger axis stretches, the other stays), so
/// no pairwise separation ever shrinks — the 24pt readability gate holds by
/// construction. `aspect` defaults to 1: the pure gates' square-canvas
/// measurements are byte-identical to before.
///
/// Determinism is NON-NEGOTIABLE (the ForceLayout discipline): a seeded
/// SplitMix64 PRNG (never `Foundation.random`), canonical iteration order
/// (id-sorted arrays only — never unordered Dictionary iteration), fixed
/// sweep counts. Identical input ⇒ byte-identical output.
///
/// Measured on the density-matched fixture (Tests/GroupedArrangementTests):
/// edge-node crossing pressure RED→GREEN — project 293→242, session
/// 378→340, semantic 378→305; kind is a single-class passthrough; and
/// satellite→category spokes running within 60° of radial: 37/75 → 75/75
/// (the user's complaint, quantified). Angular restructuring variants
/// (per-group rings/wedges, packed clusters) were measured WORSE than the
/// rank-preserved bands — the force layout's local adjacency is worth more
/// than spoke shortening; see the test suite's gate comments.
enum GroupedArrangement: Sendable {
    // MARK: - Constants (mirrors ForceLayout's private output-canvas contract)

    private enum Constant {
        static let outputSide: Double = 1000
        static let outputMargin: Double = 40
        /// Separation floor (matches ForceLayout.separationTarget; the
        /// readability gate asserts 24pt, this enforces 32 with margin).
        static let separationTarget: Double = 32
        /// Gauss–Seidel sweeps (ForceLayout's budget).
        static let separationSweeps = 40
        /// Each sweep resolves this fraction of an overlap.
        static let separationRelax: Double = 0.5
        /// Fraction of the inter-band gap a node may relax past its own
        /// band bound. Must stay < 0.5 for band ordering to hold strictly.
        static let bandClampSlackFraction: Double = 0.4
        /// Area per node used to size a band's annulus (square packing —
        /// hexagonal needs less, so this leaves margin).
        static let bandAreaPerNodeScale: Double = 1.15
        /// The visible-rect aspect clamp (see ASPECT-NATIVE OUTPUT): a
        /// degenerate sliver would flatten the cloud — macOS window sizes
        /// stay far inside this range, the clamp only guards the math.
        static let aspectLowerBound: Double = 0.25
        static let aspectUpperBound: Double = 4

        static func separationTarget(nodeCount: Int) -> Double {
            let available = outputSide - 2 * outputMargin
            let hexPacked = (2 * available * available / (3.0.squareRoot() * Double(max(nodeCount, 2)))).squareRoot()
            return min(separationTarget, 0.7 * hexPacked)
        }
    }

    // MARK: - Classification (distance from the grouping category, per mode)

    /// Distance-from-category class per display id, derived from the
    /// aggregation model (GraphAggregation) so "direct edge to the category"
    /// means the right thing per mode:
    ///
    /// - class 0 — the grouping CATEGORY itself: every super-node, PLUS the
    ///   anchor node that stayed individual and whose id IS the group key
    ///   (`.project`: the Project node; `.session`: the Session node — the
    ///   group key is that node's id, see `GraphAggregation.build`). In the
    ///   aggregated graph the category is represented by BOTH the super-node
    ///   (its folded members) and that anchor; grouping by project without
    ///   treating the project node as the category would fling the very
    ///   node the user groups by to the outer band.
    /// - class 1 — DIRECT satellites: any other display node with an edge to
    ///   a class-0 node. Edges through an EXPLODED group's member count as
    ///   edges to that group (members resolve to their group — exploding
    ///   must not re-classify the rest of the graph).
    /// - class 2 — everything else: no direct edge to the category (the
    ///   user's "outside the perimeter" set).
    ///
    /// `.kind` folds every node (no individuals) and `.semantic` clusters
    /// have no anchor nodes — there the category is exactly the super-nodes.
    ///
    /// Group members are reported at class 0 too (they stay with their
    /// group; the layout positions only individuals + super-nodes, so the
    /// extra entries are inert for arrangement but make the semantics
    /// testable and explode-stable).
    static func classes(
        groups: [NodeGroup],
        individualIDs: [String],
        links: [GraphLink],
        mode: GroupByMode
    ) -> [String: Int] {
        // Member → group (ALL groups, exploded or not — classification is a
        // property of the topology, not the current explode state).
        var memberOf: [String: String] = [:]
        memberOf.reserveCapacity(groups.reduce(0) { $0 + $1.memberIDs.count })
        var category: Set<String> = []
        category.reserveCapacity(groups.count * 2)
        for group in groups {
            category.insert(group.id)
            for member in group.memberIDs {
                memberOf[member] = group.id
            }
            if mode == .project || mode == .session,
               let anchor = anchorID(of: group, mode: mode) {
                category.insert(anchor)
            }
        }

        // Direct satellites: an edge touching the category on either side
        // (resolving exploded members to their group first).
        var direct: Set<String> = []
        for link in links {
            let source = memberOf[link.source] ?? link.source
            let target = memberOf[link.target] ?? link.target
            guard source != target else { continue }
            if category.contains(source) && !category.contains(target) {
                direct.insert(target)
            }
            if category.contains(target) && !category.contains(source) {
                direct.insert(source)
            }
        }

        var result: [String: Int] = [:]
        result.reserveCapacity(individualIDs.count + memberOf.count)
        for group in groups {
            result[group.id] = 0
            for member in group.memberIDs {
                result[member] = 0
            }
        }
        for id in individualIDs {
            if category.contains(id) {
                result[id] = 0
            } else if direct.contains(id) {
                result[id] = 1
            } else {
                result[id] = 2
            }
        }
        return result
    }

    /// The group-key anchor node id (the individual node whose id IS the
    /// grouping key), parsed from the super-node's id
    /// ("group:project:Project/p0" → "Project/p0"). `nil` for modes whose
    /// keys are not node ids (kind types, semantic cluster ids).
    private static func anchorID(of group: NodeGroup, mode: GroupByMode) -> String? {
        let prefix = NodeGroup.idPrefix + mode.rawValue.lowercased() + ":"
        guard group.id.hasPrefix(prefix), group.id.count > prefix.count else { return nil }
        return String(group.id.dropFirst(prefix.count))
    }

    // MARK: - Arrangement (contracted clusters + outer band, seeded fill)

    /// Aggregated display links with exploded-group member endpoints
    /// resolved to their super-node: an edge through a member IS an edge
    /// through its group (the same resolution the classification uses, so
    /// arrangement topology is explode-invariant). First-occurrence order.
    static func resolvedLinks(_ links: [GraphLink], groups: [NodeGroup]) -> [(source: String, target: String)] {
        var memberOf: [String: String] = [:]
        for group in groups {
            for member in group.memberIDs {
                memberOf[member] = group.id
            }
        }
        var resolved: [(source: String, target: String)] = []
        resolved.reserveCapacity(links.count)
        for link in links {
            resolved.append((memberOf[link.source] ?? link.source, memberOf[link.target] ?? link.target))
        }
        return resolved
    }

    /// Arrange `positions` (the ForceLayout output, canvas
    /// `[0, 1000]²` with margin) into the topology-aware particle cloud.
    /// Single-class inputs return the positions UNCHANGED — with nothing to
    /// order against (e.g. kind mode: every node folded, only super-nodes
    /// remain) the force result already IS the arrangement.
    ///
    /// `aspect` (canvas width/height, default 1) anisotropically maps the
    /// normalized band disc onto the VISIBLE RECT's aspect — see the type
    /// header (ASPECT-NATIVE OUTPUT). The pure square-canvas gates call
    /// without it and measure byte-identical results to the pre-aspect pass.
    ///
    /// THE STRUCTURE (the user's words: "nodes with direct edges can be
    /// contracted inwards… Nodes without direct edges… should be outside"):
    /// three strictly-ordered radial bands around the canvas center —
    /// class 0 (the category: super-nodes + mode anchors) innermost, class 1
    /// (direct-edge satellites) in the middle, class 2 (no direct edge to
    /// the category) outermost — so satellite→category edges run RADIALLY
    /// instead of crossing the packed interior. Ordering is HARD by
    /// construction: every node is clamped to its band's annulus, and the
    /// inter-band gap exceeds the clamp slack, so max(class c radius) <
    /// min(class c+1 radius) always.
    ///
    /// Within the bands the fill is organic and topology-aware:
    /// - every node KEEPS its force bearing (± bounded seeded jitter) —
    ///   same-bearing neighbors stay neighbors, so the force layout's local
    ///   clustering survives (angular restructuring was measured WORSE on
    ///   the density fixture: it scatters intra-band edges);
    /// - radius maps by rank into the class's band annulus (± seeded
    ///   jitter — irregular radii, a particle cloud, never a lattice);
    /// - class 2 nodes with a class-1 parent rank toward the band's INNER
    ///   edge (their parent sits just across the gap), the rest fill
    ///   outward.
    ///
    /// `links` must be member-resolved (see `resolvedLinks`) so an edge
    /// through an exploded group's member classifies through its group.
    ///
    /// Un-classified ids (not in `classes`) keep their positions as-is.
    static func arrange(
        positions: [String: CGPoint],
        classes: [String: Int],
        links: [(source: String, target: String)] = [],
        seed: UInt64 = 0,
        aspect: Double = 1
    ) -> [String: CGPoint] {
        let center = CGPoint(x: Constant.outputSide / 2, y: Constant.outputSide / 2)
        // Aspect mapping (see ASPECT-NATIVE OUTPUT): stretch the LARGER axis
        // only — both factors ≥ 1, so no pairwise separation shrinks. The
        // clamp keeps degenerate slivers (a 10:1 canvas cannot occur, but a
        // guard costs nothing) from flattening the cloud.
        let clampedAspect = min(max(aspect, Constant.aspectLowerBound), Constant.aspectUpperBound)
        let stretchX = clampedAspect >= 1 ? clampedAspect : 1
        let stretchY = clampedAspect >= 1 ? 1 : 1 / clampedAspect
        func aspectMapped(_ input: [String: CGPoint]) -> [String: CGPoint] {
            guard stretchX != 1 || stretchY != 1 else { return input }
            var mapped = input
            for (id, point) in input {
                mapped[id] = CGPoint(
                    x: center.x + (point.x - center.x) * stretchX,
                    y: center.y + (point.y - center.y) * stretchY
                )
            }
            return mapped
        }
        // Canonical order: id-sorted, positioned AND classified only.
        let ids = positions.keys.filter { classes[$0] != nil }.sorted()
        guard ids.count > 1,
              Set(ids.map { classes[$0]! }).count >= 2 else {
            return aspectMapped(positions)
        }
        let category = ids.filter { classes[$0] == 0 }
        guard !category.isEmpty else { return aspectMapped(positions) } // grouped: super-nodes exist

        // 1. Topology: each class-2 node's class-1 parent — MINIMUM-ID among
        //    candidates (canonical: the server's link order must not
        //    matter, spec §3.2). Class-1 satellites keep their force
        //    bearings (measured better than wedge restructuring).
        var parentOf: [String: String] = [:]
        for link in links {
            let sourceClass = classes[link.source]
            let targetClass = classes[link.target]
            if sourceClass == 1, targetClass == 2 {
                parentOf[link.target] = min(parentOf[link.target] ?? link.source, link.source)
            }
            if targetClass == 1, sourceClass == 2 {
                parentOf[link.source] = min(parentOf[link.source] ?? link.target, link.target)
            }
        }

        // 2. Band bounds: annulus area per class proportional to its node
        //    count at the separation target; inter-band gap = the target
        //    (the clamp slack is strictly smaller, so band ordering survives
        //    the relaxation). All bounds are linear in the target, so a
        //    canvas overshoot is fixed by scaling the target once; an
        //    undershoot STRETCHES the bands to fill the usable disc (the
        //    same canvas the force layout occupies).
        var classOf: [Int: [String]] = [:]
        for id in ids {
            classOf[classes[id]!, default: []].append(id)
        }
        let orderedClasses = classOf.keys.sorted()
        let bandIndex = Dictionary(uniqueKeysWithValues: orderedClasses.enumerated().map { ($1, $0) })
        func bandBounds(_ target: Double) -> [Double] { // per class: [lo, hi] flattened
            var computed: [Double] = []
            var low = 0.0
            for c in orderedClasses {
                let count = Double(classOf[c]!.count)
                let high = (low * low
                    + count * target * target * Constant.bandAreaPerNodeScale / .pi).squareRoot()
                computed.append(low)
                computed.append(high)
                low = high + target
            }
            return computed
        }
        var target = Constant.separationTarget(nodeCount: ids.count)
        var bounds = bandBounds(target)
        let usableRadius = Constant.outputSide / 2 - Constant.outputMargin
        var slack = Constant.bandClampSlackFraction * target
        let outermost = bounds[bounds.count - 1]
        if outermost + slack > usableRadius {
            target *= (usableRadius - slack) / (outermost + slack)
            bounds = bandBounds(target)
            slack = Constant.bandClampSlackFraction * target
        } else if outermost > 0 {
            let stretch = (usableRadius - slack) / outermost
            if stretch > 1 {
                bounds = bounds.map { $0 * stretch }
            }
        }

        // 3. Organic fill (seeded PRNG; canonical draw order: class-0 rank
        //    order, then class-1 by anchor-id and force-bearing order, then
        //    class-2 by rank order).
        var x: [String: Double] = [:]
        var y: [String: Double] = [:]
        x.reserveCapacity(ids.count)
        y.reserveCapacity(ids.count)
        var random = SplitMix64(seed: seed)

        func forceBearing(_ id: String) -> Double {
            atan2(positions[id]!.y - center.y, positions[id]!.x - center.x)
        }
        func forceRadius(_ id: String) -> Double {
            hypot(positions[id]!.x - center.x, positions[id]!.y - center.y)
        }
        func jitteredUnit(_ base: Double) -> Double {
            min(max(base + (random.unit() - 0.5) * 0.3, 0), 1)
        }

        // 3a. Class 0 — the category contracts inward: force bearings,
        //     radius rank-linear into [0, hi0] + jitter.
        do {
            let boundsBase = 2 * bandIndex[0]!
            let high = bounds[boundsBase + 1]
            let ranked = classOf[0]!
                .map { id in (id: id, radius: forceRadius(id)) }
                .sorted { a, b in a.radius != b.radius ? a.radius < b.radius : a.id < b.id }
            let count = ranked.count
            for (rank, entry) in ranked.enumerated() {
                let base = count == 1 ? 0.5 : Double(rank) / Double(count - 1)
                let spacing = 2 * .pi / Double(count)
                let angle = forceBearing(entry.id)
                    + (random.unit() - 0.5) * min(spacing, .pi / 4) * 0.5
                let radius = high * jitteredUnit(base)
                x[entry.id] = center.x + radius * cos(angle)
                y[entry.id] = center.y + radius * sin(angle)
            }
        }

        // 3b. Class 1 — direct satellites in the middle band: force
        //     bearings (± bounded seeded jitter), radius by force-radius
        //     rank + jitter. Rank preserves the force layout's LOCAL
        //     adjacency inside the band (angular restructuring was measured
        //     worse: same-bearing neighbors stay neighbors).
        if let class1 = classOf[1], !class1.isEmpty, let class1Band = bandIndex[1] {
            let boundsBase = 2 * class1Band
            let low = bounds[boundsBase]
            let high = bounds[boundsBase + 1]
            let ranked = class1
                .map { id in (id: id, radius: forceRadius(id)) }
                .sorted { a, b in a.radius != b.radius ? a.radius < b.radius : a.id < b.id }
            let count = ranked.count
            for (rank, entry) in ranked.enumerated() {
                let base = count == 1 ? 0.5 : Double(rank) / Double(count - 1)
                let spacing = 2 * .pi / Double(count)
                let angle = forceBearing(entry.id)
                    + (random.unit() - 0.5) * min(spacing, .pi / 4) * 0.5
                let radius = low + (high - low) * jitteredUnit(base)
                x[entry.id] = center.x + radius * cos(angle)
                y[entry.id] = center.y + radius * sin(angle)
            }
        }

        // 3c. Class 2 — the outer band: force bearings, radius by
        //     (has-class-1-parent, force-radius) rank + jitter — nodes whose
        //     class-1 parent sits just across the gap rank toward the band's
        //     INNER edge, so parent→child edges cross mostly the gap.
        if let class2 = classOf[2], !class2.isEmpty, let class2Band = bandIndex[2] {
            let boundsBase = 2 * class2Band
            let low = bounds[boundsBase]
            let high = bounds[boundsBase + 1]
            let ranked = class2
                .map { id in (id: id, hasParent: parentOf[id] != nil, radius: forceRadius(id)) }
                .sorted { a, b in
                    if a.hasParent != b.hasParent { return a.hasParent }
                    return a.radius != b.radius ? a.radius < b.radius : a.id < b.id
                }
            let count = ranked.count
            for (rank, entry) in ranked.enumerated() {
                let base = count == 1 ? 0.5 : Double(rank) / Double(count - 1)
                let spacing = 2 * .pi / Double(count)
                let angle = forceBearing(entry.id)
                    + (random.unit() - 0.5) * min(spacing, .pi / 4) * 0.5
                let radius = low + (high - low) * jitteredUnit(base)
                x[entry.id] = center.x + radius * cos(angle)
                y[entry.id] = center.y + radius * sin(angle)
            }
        }

        // 4. Separation relaxation with the bands as radial clamps.
        enforceBandedSeparation(
            ids: ids,
            classes: classes,
            bandIndex: bandIndex,
            bounds: bounds,
            target: target,
            slack: slack,
            center: center,
            x: &x,
            y: &y
        )

        // Start from the aspect-mapped input so UN-classified ids (kept
        // as-is) live in the same coordinate space as the arranged ones.
        var arranged = aspectMapped(positions)
        arranged.reserveCapacity(positions.count + ids.count)
        for id in ids {
            // The aspect mapping (ASPECT-NATIVE OUTPUT): the normalized band
            // disc maps onto the visible rect's aspect — the cover-fill then
            // lands the whole cloud inside the view with (nearly) no crop.
            arranged[id] = CGPoint(
                x: center.x + (x[id]! - center.x) * stretchX,
                y: center.y + (y[id]! - center.y) * stretchY
            )
        }
        return arranged
    }

    // MARK: - Band-clamped separation (deterministic, fixed-order sweeps)

    /// Grid-bucketed Gauss–Seidel push-apart (the ForceLayout relaxation),
    /// with every node re-clamped to its own band's radial interval
    /// (`[low − slack, high + slack]`) after each sweep: overlaps resolve
    /// while the class bands stay strictly ordered (inter-band gap = the
    /// separation target, clamp slack strictly smaller than its half).
    private static func enforceBandedSeparation(
        ids: [String],
        classes: [String: Int],
        bandIndex: [Int: Int],
        bounds: [Double],
        target: Double,
        slack: Double,
        center: CGPoint,
        x: inout [String: Double],
        y: inout [String: Double]
    ) {
        let margin = Constant.outputMargin
        let upper = Constant.outputSide - Constant.outputMargin
        let cell = target
        let gridStride: Int64 = 4_194_319

        for _ in 0..<Constant.separationSweeps {
            var grid: [Int64: [Int]] = [:]
            var cellX = [Int64](repeating: 0, count: ids.count)
            var cellY = [Int64](repeating: 0, count: ids.count)
            var violations = 0
            for i in 0..<ids.count {
                let cx = Int64((x[ids[i]]! / cell).rounded(.down))
                let cy = Int64((y[ids[i]]! / cell).rounded(.down))
                cellX[i] = cx
                cellY[i] = cy
                grid[cx &* gridStride &+ cy, default: []].append(i)
            }

            for i in 0..<ids.count {
                let cx = cellX[i]
                let cy = cellY[i]
                for gx in (cx - 1)...(cx + 1) {
                    for gy in (cy - 1)...(cy + 1) {
                        guard let occupants = grid[gx &* gridStride &+ gy] else { continue }
                        for j in occupants where j > i {
                            let a = ids[i]
                            let b = ids[j]
                            var vectorX = x[b]! - x[a]!
                            var vectorY = y[b]! - y[a]!
                            var distance = (vectorX * vectorX + vectorY * vectorY).squareRoot()
                            if distance < 1 {
                                vectorX = ((i & 1) == 0) ? 1 : -1
                                vectorY = ((j & 1) == 0) ? 1 : -1
                                distance = 1
                            }
                            guard distance < target else { continue }
                            violations += 1
                            let push = (target - distance) * Constant.separationRelax / 2
                            let unitX = vectorX / distance
                            let unitY = vectorY / distance
                            x[a]! -= unitX * push
                            y[a]! -= unitY * push
                            x[b]! += unitX * push
                            y[b]! += unitY * push
                        }
                    }
                }
            }

            // Band clamp + canvas walls, id order (canonical).
            for id in ids {
                var px = min(max(x[id]!, margin), upper)
                var py = min(max(y[id]!, margin), upper)
                let band = bandIndex[classes[id]!]!
                let low = max(bounds[2 * band] - slack, 0)
                let high = bounds[2 * band + 1] + slack
                var dx = px - center.x
                var dy = py - center.y
                var radius = (dx * dx + dy * dy).squareRoot()
                if radius < 1 {
                    // Coincident with the center: deterministic nudge, then clamp.
                    dx = 1
                    dy = 0
                    radius = 1
                }
                let clamped = min(max(radius, low), high)
                if clamped != radius {
                    let scale = clamped / radius
                    px = center.x + dx * scale
                    py = center.y + dy * scale
                }
                x[id] = px
                y[id] = py
            }

            if violations == 0 { break }
        }
    }
}


/// SplitMix64 — the same tiny deterministic PRNG ForceLayout uses (private
/// there, duplicated here so both passes stay self-contained; fixed output
/// for a fixed state, no system entropy anywhere in the layout pipeline).
private struct SplitMix64: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }
}
