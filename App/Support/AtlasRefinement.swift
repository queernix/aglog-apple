import CoreGraphics
import Foundation

/// **Anchored refinement** (P2 — redesign spec §Live updates; literature
/// report §4's technique list): the incremental update engine for Atlas.
///
/// Techniques, per the report:
/// 1. **Initial-position inheritance + anchored springs** (Lyons 1992 via
///    Mader14 ch. 3; Brandes–Mader GD 2011): every SURVIVOR is held by a
///    spring to its prior working position (`anchors` — the previous run's
///    `AtlasResult.workingPositions`, the P1 anchored-increment contract).
///    Mader's measured trade: a small anchored-stress penalty (α) buys
///    >50% movement reduction at ≤20% stress.
/// 2. **Neighbor-barycenter seeding** for NEW nodes (no anchor): each new
///    id starts at the barycenter of its positioned neighbors (new nodes
///    seed in id order, so a new node attached to another new node still
///    finds it), falling back to the centroid of everything positioned —
///    REPLACING GraphModel's compass/escape-radius search, whose escape
///    radius detached new nodes from their clusters (the dx probe: content
///    bounds 920 → 2146 over 60 adds).
/// 3. **High-energy local refinement** (Crnovrsanin et al. 2017 — the
///    known failure of pure anchoring: a new node bridging distant
///    components freezes them on a long-edge ridge): a new node whose
///    positioned neighbors span more than `bridgeSpanThreshold` spring
///    scales is a BRIDGE; its 1-hop neighborhood forms the disturbance
///    set, which gets reduced anchor stiffness and a higher per-pass
///    displacement cap so the merged region genuinely reorganizes while
///    the rest of the graph holds.
///
/// Movement is bounded by the FA2 discipline itself: the same adaptive
/// speed system as `compute` (swinging-damped local speeds, Eq 10
/// displacement cap, jitter tolerance) with a short fixed budget
/// (10–30 passes) and a geometric cool-down tail — the anchor springs
/// make the system stiff, and the swinging-based local damping is what
/// keeps each pass from overshooting (a plain fixed-step loop was tried
/// first and oscillates at ~k·Δ per pass).
///
/// Determinism discipline (identical to `compute`): id-sorted node order,
/// canonicalized edges, fixed quadrant traversal, sorted class order, no
/// unordered-collection iteration, no Foundation.random — same inputs ⇒
/// byte-identical output.
///
/// Canvas continuity: with a caller-supplied `normalization` (the previous
/// run's fit), refined positions map through it — the picture stays in
/// the frame the user is looking at, no re-fit. Without one, the output
/// re-fits exactly like `compute` (aspect-adjusted [40, 960]²).
public extension AtlasLayout {
    /// One anchored refinement pass over the graph.
    ///
    /// - Parameters:
    ///   - ids: all node ids of the CURRENT graph (survivors + new).
    ///   - edges: the current graph's edges (kinds/weights honored).
    ///   - anchors: the SURVIVORS' working-scale positions from the
    ///     previous Atlas run; ids absent from `anchors` are new nodes.
    ///     Extra anchors (removed ids) are ignored.
    ///   - iterations: refinement passes before the cool-down (spec:
    ///     10–30; default 20).
    ///   - anchorStiffness: the anchor spring weight α (relative to the
    ///     engine's force scales; 1 ≈ one strong neighbor's pull).
    ///   - newAnchorFraction: anchor stiffness fraction applied to a new
    ///     node's SEED (looser — new nodes "move about more freely until
    ///     they find a suitable resting position", Shannon–Quigley §3.1).
    ///   - bridgeSlackFraction: anchor stiffness fraction for the
    ///     disturbance set around a bridge node.
    ///   - normalization: the previous run's working→canvas map — supply
    ///     it to keep the canvas frame; `nil` re-fits.
    func refine(
        ids: [String],
        edges: [LayoutEdge],
        anchors: [String: CGPoint],
        iterations: Int = 20,
        anchorStiffness: Double = 1,
        newAnchorFraction: Double = 0.25,
        bridgeSlackFraction: Double = 0.1,
        normalization: AtlasNormalization? = nil,
        parameters: AtlasParameters? = nil
    ) -> AtlasResult {
        refine(
            ids: ids, edges: edges, anchors: anchors,
            iterations: iterations,
            anchorStiffness: anchorStiffness,
            newAnchorFraction: newAnchorFraction,
            bridgeSlackFraction: bridgeSlackFraction,
            canvasAspect: 1,
            normalization: normalization,
            parameters: parameters)
    }

    /// Full control surface (canvas aspect for the re-fitting branch).
    func refine(
        ids: [String],
        edges: [LayoutEdge],
        anchors: [String: CGPoint],
        iterations: Int,
        anchorStiffness: Double,
        newAnchorFraction: Double,
        bridgeSlackFraction: Double,
        canvasAspect: Double,
        normalization: AtlasNormalization?,
        parameters: AtlasParameters?
    ) -> AtlasResult {
        // Mirrors AtlasLayout.Constant (private there); kept identical by
        // the golden fingerprint + refinement gates.
        let theta = 1.2
        let maxDisplacement = 10.0
        let attractionFloor = 0.01
        let bridgeCapMultiple = 4.0
        let bridgeSpanThreshold = 2.0 // in spring scales (a new node whose positioned neighbors span >2 spring scales bridges distant structure)
        let cooldownPasses = 10
        let cooldownDecay = 0.6
        let outputSide = 1000.0
        let outputMargin = 40.0

        let params = parameters ?? .default
        let sortedIDs = Set(ids).sorted()
        let n = sortedIDs.count
        if n == 0 {
            return AtlasResult(
                positions: [:], workingPositions: [:], iterationsRun: 0, converged: true,
                finalSwingRatio: 0, normalization: .centered)
        }
        if n == 1 {
            // Degenerate: single node (new or survivor) at the canvas
            // center regardless of anchors — nothing to refine against.
            let center = CGPoint(x: outputSide / 2, y: outputSide / 2)
            return AtlasResult(
                positions: [sortedIDs[0]: center], workingPositions: [sortedIDs[0]: .zero],
                iterationsRun: 0, converged: true, finalSwingRatio: 0, normalization: .centered)
        }

        var indexOf: [String: Int] = [:]
        indexOf.reserveCapacity(n)
        for (position, id) in sortedIDs.enumerated() { indexOf[id] = position }

        // 0. Canonical edges — identical rule to compute: (a < b),
        // deduplicated by (pair, kind) keeping the heaviest weight, sorted.
        struct CanonicalEdge {
            let a: Int
            let b: Int
            let kind: String
            let weight: Double
            let key: Int
        }
        var candidates: [CanonicalEdge] = []
        candidates.reserveCapacity(edges.count)
        for edge in edges {
            guard let a = indexOf[edge.source], let b = indexOf[edge.target], a != b else { continue }
            let (lo, hi) = a < b ? (a, b) : (b, a)
            candidates.append(CanonicalEdge(
                a: lo, b: hi, kind: edge.kind, weight: edge.weight, key: lo * n + hi))
        }
        candidates.sort { lhs, rhs in
            (lhs.key, lhs.kind, rhs.weight) < (rhs.key, rhs.kind, lhs.weight)
        }
        var canonical: [CanonicalEdge] = []
        var lastKey = -1
        var lastKind = "\u{0}"
        for edge in candidates {
            if edge.key == lastKey && edge.kind == lastKind { continue }
            canonical.append(edge)
            lastKey = edge.key
            lastKind = edge.kind
        }

        // 1. Degrees, masses, attractions — identical to compute.
        var degree = [Int](repeating: 0, count: n)
        for edge in canonical {
            degree[edge.a] += 1
            degree[edge.b] += 1
        }
        let mass: [Double] = degree.map { params.features.degreeWeighting ? Double($0 + 1) : 1 }
        struct Attraction {
            let a: Int
            let b: Int
            let factor: Double
        }
        let attractions: [Attraction] = canonical.compactMap { edge in
            guard params.features.attracts(kind: edge.kind) else { return nil }
            let base = max(edge.weight, 0)
            let factor = base == 1 ? 1 : pow(base, params.edgeWeightExponent)
            return Attraction(a: edge.a, b: edge.b, factor: factor)
        }
        func kind(of id: String) -> String {
            String(id.prefix(while: { $0 != "/" }))
        }
        let classOf: [Int] = sortedIDs.map { params.features.repulsionClasses[kind(of: $0)] ?? 0 }
        let crossScale = params.features.crossClassRepulsionScale
        let classCount = Set(classOf).count
        let singleTree = classCount <= 1 || crossScale == 1

        // Spring scale (the de-coincidence/spacing reference — identical
        // formula to compute): √(kr) × the mean edge-endpoint mass.
        let sortedMass = mass.sorted()
        let medianMass = sortedMass[sortedMass.count / 2]
        var massSum = 0.0
        for edge in canonical {
            massSum += mass[edge.a] + mass[edge.b]
        }
        let meanEdgeMass = canonical.isEmpty ? medianMass : massSum / Double(2 * canonical.count)
        let springScale = (params.repulsionScale * meanEdgeMass * meanEdgeMass).squareRoot()

        // 2. Seed positions (working space): survivors keep their anchors;
        // new nodes take their positioned neighbors' barycenter (id
        // order; already-seeded new nodes count), else the centroid of
        // everything positioned.
        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        var anchorX = [Double](repeating: 0, count: n)
        var anchorY = [Double](repeating: 0, count: n)
        var isSurvivor = [Bool](repeating: false, count: n)
        var positionedCount = 0
        var positionedXSum = 0.0
        var positionedYSum = 0.0
        for (i, id) in sortedIDs.enumerated() {
            guard let anchor = anchors[id] else { continue }
            x[i] = Double(anchor.x)
            y[i] = Double(anchor.y)
            anchorX[i] = Double(anchor.x)
            anchorY[i] = Double(anchor.y)
            isSurvivor[i] = true
            positionedCount += 1
            positionedXSum += Double(anchor.x)
            positionedYSum += Double(anchor.y)
        }

        // Adjacency over the canonical graph (for seeding + bridges).
        var adjacency: [[Int]] = Array(repeating: [], count: n)
        for edge in canonical {
            adjacency[edge.a].append(edge.b)
            adjacency[edge.b].append(edge.a)
        }

        var newIndices: [Int] = []
        var hasPosition = isSurvivor
        for (i, id) in sortedIDs.enumerated() where anchors[id] == nil {
            newIndices.append(i)
            var neighborXSum = 0.0
            var neighborYSum = 0.0
            var neighborCount = 0
            for neighbor in adjacency[i] where hasPosition[neighbor] {
                neighborXSum += x[neighbor]
                neighborYSum += y[neighbor]
                neighborCount += 1
            }
            if neighborCount > 0 {
                x[i] = neighborXSum / Double(neighborCount)
                y[i] = neighborYSum / Double(neighborCount)
            } else if positionedCount > 0 {
                x[i] = positionedXSum / Double(positionedCount)
                y[i] = positionedYSum / Double(positionedCount)
            } // else: everything is new (degenerate) — origin; gravity/de-coincide handles it.
            anchorX[i] = x[i]
            anchorY[i] = y[i]
            hasPosition[i] = true
            positionedCount += 1
            positionedXSum += x[i]
            positionedYSum += y[i]
        }

        // De-coincidence: a barycenter seed can land exactly on an existing
        // point (a new satellite whose sole neighbor is a hub). Nudge each
        // coincident NEW node off on a small deterministic ring, in id
        // order — anchors never move.
        let spreadRadius = max(springScale * 0.05, 1e-9)
        var coincidentCounter = 0
        for i in newIndices {
            var coincides = false
            for j in 0..<n where j != i {
                if x[j].bitPattern == x[i].bitPattern, y[j].bitPattern == y[i].bitPattern {
                    coincides = true
                    break
                }
            }
            guard coincides else { continue }
            coincidentCounter += 1
            let angle = 2 * .pi * Double(coincidentCounter) / Double(max(newIndices.count, 1))
            x[i] += spreadRadius * cos(angle)
            y[i] += spreadRadius * sin(angle)
            anchorX[i] = x[i]
            anchorY[i] = y[i]
        }

        // 3. Bridge detection (Crnovrsanin: high-energy local refinement):
        // a new node whose positioned neighbors span a large distance gets
        // a disturbance set = itself ∪ its 1-hop neighborhood, with reduced
        // anchor stiffness and a ×4 displacement cap.
        var stiffnessScale = [Double](repeating: 1, count: n)
        var capMultiple = [Double](repeating: 1, count: n)
        for i in newIndices where adjacency[i].count >= 2 {
            var span = 0.0
            let neighbors = adjacency[i]
            for a in neighbors.indices {
                for b in (a + 1)..<neighbors.count {
                    let dx = x[neighbors[a]] - x[neighbors[b]]
                    let dy = y[neighbors[a]] - y[neighbors[b]]
                    span = max(span, (dx * dx + dy * dy).squareRoot())
                }
            }
            if span > bridgeSpanThreshold * springScale {
                for j in [i] + adjacency[i] {
                    stiffnessScale[j] = min(stiffnessScale[j], bridgeSlackFraction)
                    capMultiple[j] = bridgeCapMultiple
                }
            }
        }

        // 4. Force pass — bit-identical kernel definitions to
        //    AtlasLayout.computeForces (the golden fingerprint gate pins
        //    the main engine; this mirror exists so the refinement never
        //    perturbs compute's pinned arithmetic) + the anchor spring.
        func computeForces(x: [Double], y: [Double]) -> (fx: [Double], fy: [Double]) {
            var centroidX = 0.0, centroidY = 0.0
            for i in 0..<n {
                centroidX += x[i]
                centroidY += y[i]
            }
            centroidX /= Double(n)
            centroidY /= Double(n)

            var fx = [Double](repeating: 0, count: n)
            var fy = [Double](repeating: 0, count: n)

            for edge in attractions {
                var dx = x[edge.b] - x[edge.a]
                var dy = y[edge.b] - y[edge.a]
                var distance = (dx * dx + dy * dy).squareRoot()
                if distance < attractionFloor {
                    if distance < 1e-12 {
                        dx = edge.a < edge.b ? 1 : -1
                        dy = (edge.a & 1) == 0 ? 1 : -1
                    }
                    distance = attractionFloor
                }
                let magnitude =
                    (params.linLog ? log1p(distance) : distance) * edge.factor
                let ux = dx / distance
                let uy = dy / distance
                fx[edge.a] += magnitude * ux
                fy[edge.a] += magnitude * uy
                fx[edge.b] -= magnitude * ux
                fy[edge.b] -= magnitude * uy
            }

            if singleTree {
                let tree = BarnesHutTree(points: x, y: y, masses: mass)
                for i in 0..<n {
                    let kernel = tree.repulsionKernel(
                        queryX: x[i], queryY: y[i], excludeIndex: i, theta: theta)
                    fx[i] += params.repulsionScale * mass[i] * kernel.x
                    fy[i] += params.repulsionScale * mass[i] * kernel.y
                }
            } else {
                let classes = Set(classOf).sorted()
                struct ClassTree {
                    let tree: BarnesHutTree
                    let localIndex: [Int: Int]
                }
                var classTrees: [Int: ClassTree] = [:]
                for c in classes {
                    var members: [Int] = []
                    var localIndex: [Int: Int] = [:]
                    for i in 0..<n where classOf[i] == c {
                        localIndex[i] = members.count
                        members.append(i)
                    }
                    classTrees[c] = ClassTree(
                        tree: BarnesHutTree(
                            points: members.map { x[$0] },
                            y: members.map { y[$0] },
                            masses: members.map { mass[$0] }),
                        localIndex: localIndex)
                }
                for i in 0..<n {
                    var kernelX = 0.0
                    var kernelY = 0.0
                    for c in classes {
                        let scale = c == classOf[i] ? 1 : crossScale
                        guard scale != 0, let entry = classTrees[c] else { continue }
                        let exclude = c == classOf[i] ? entry.localIndex[i]! : -1
                        let kernel = entry.tree.repulsionKernel(
                            queryX: x[i], queryY: y[i], excludeIndex: exclude, theta: theta)
                        kernelX += scale * kernel.x
                        kernelY += scale * kernel.y
                    }
                    fx[i] += params.repulsionScale * mass[i] * kernelX
                    fy[i] += params.repulsionScale * mass[i] * kernelY
                }
            }

            // Gravity toward the running centroid (compute's deliberate
            // deviation from Gephi's fixed origin — inherited here).
            if params.gravityScale > 0 {
                let gravityCoefficient = params.gravityScale * params.repulsionScale
                for i in 0..<n {
                    let dx = centroidX - x[i]
                    let dy = centroidY - y[i]
                    let distance = (dx * dx + dy * dy).squareRoot()
                    guard distance > 1e-12 else { continue }
                    if params.strongGravity {
                        fx[i] += gravityCoefficient * mass[i] * dx
                        fy[i] += gravityCoefficient * mass[i] * dy
                    } else {
                        let g = gravityCoefficient * mass[i]
                        fx[i] += g * dx / distance
                        fy[i] += g * dy / distance
                    }
                }
            }

            // ANCHOR SPRING: every node is pulled to its anchor (a
            // survivor's prior position, a new node's seed) with weight
            // α·mass — mass-weighted like the engine's other forces.
            // Bridges' neighborhoods carry the reduced stiffness from
            // step 3; new nodes the looser newAnchorFraction.
            for i in 0..<n {
                let weight = anchorStiffness
                    * (isSurvivor[i] ? 1 : newAnchorFraction)
                    * stiffnessScale[i]
                    * mass[i]
                fx[i] += weight * (anchorX[i] - x[i])
                fy[i] += weight * (anchorY[i] - y[i])
            }
            return (fx, fy)
        }

        // 5. Anchored FA2 passes — the SAME adaptive speed system as
        //    compute (Eqs 8–14: swinging/traction, jitter tolerance,
        //    speed-efficiency protection, the ±50% rise cap, local speed
        //    damping, the Eq 10 displacement cap — ×4 in the disturbance
        //    set), with the anchor springs inside the force pass so the
        //    damping sees them. A bounded nudge, not a re-heat: the budget
        //    is the caller's `iterations` (10–30 per the spec), the
        //    convergence floor/window are shortened, and the cool-down
        //    tail is the same geometric quench as compute's. (A plain
        //    fixed-step loop was tried first and oscillates: the anchor
        //    springs make the system stiff, and without swinging-based
        //    local damping each pass overshoots by ~k·Δ.)
        var oldFx = [Double](repeating: 0, count: n)
        var oldFy = [Double](repeating: 0, count: n)
        var speed = 1.0
        var speedEfficiency = 1.0
        var iterationsRun = 0
        var converged = false
        var finalSwingRatio = 0.0
        let minIterations = 5
        let convergenceWindow = 5
        let minSpeedEfficiency = 0.05
        var displacementHistory = [Double](repeating: .infinity, count: convergenceWindow)
        var swingHistory = [Bool](repeating: false, count: convergenceWindow)
        let budget = max(1, iterations)

        for iteration in 0..<budget {
            iterationsRun = iteration + 1
            let forces = computeForces(x: x, y: y)

            var totalSwinging = 0.0
            var totalTraction = 0.0
            var swinging = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let sdx = forces.fx[i] - oldFx[i]
                let sdy = forces.fy[i] - oldFy[i]
                let swg = (sdx * sdx + sdy * sdy).squareRoot()
                let tdx = forces.fx[i] + oldFx[i]
                let tdy = forces.fy[i] + oldFy[i]
                let tra = 0.5 * (tdx * tdx + tdy * tdy).squareRoot()
                swinging[i] = swg
                totalSwinging += mass[i] * swg
                totalTraction += mass[i] * tra
            }

            if totalSwinging == 0 {
                converged = true // exact equilibrium
                finalSwingRatio = 0
                break
            }
            if totalTraction == 0 {
                converged = iteration >= minIterations
                finalSwingRatio = .infinity
                break
            }

            // Jitter tolerance auto-scaling (Gephi) — identical to compute.
            let optimalTolerance = 0.05 * Double(n).squareRoot()
            let jt = params.jitterTolerance
                * max(optimalTolerance.squareRoot(), min(10, optimalTolerance * totalTraction / Double(n * n)))
            if totalSwinging / totalTraction > 2 {
                speedEfficiency = max(minSpeedEfficiency, speedEfficiency * 0.5)
            }
            let targetSpeed = jt * speedEfficiency * totalTraction / totalSwinging
            if totalSwinging > jt * totalTraction {
                speedEfficiency = max(minSpeedEfficiency, speedEfficiency * 0.7)
            } else if speed < 1000 {
                speedEfficiency *= 1.3
            }
            speed = speed + min(targetSpeed - speed, 0.5 * speed)

            var totalDisplacement = 0.0
            for i in 0..<n {
                let forceX = forces.fx[i]
                let forceY = forces.fy[i]
                oldFx[i] = forceX
                oldFy[i] = forceY
                let forceNorm = (forceX * forceX + forceY * forceY).squareRoot()
                if forceNorm == 0 { continue }
                var factor = speed / (1 + (speed * swinging[i]).squareRoot())
                factor = min(factor * forceNorm, maxDisplacement * capMultiple[i]) / forceNorm
                x[i] += forceX * factor
                y[i] += forceY * factor
                totalDisplacement += factor * forceNorm
            }

            finalSwingRatio = totalSwinging / totalTraction
            var radiusSquare = 0.0
            for i in 0..<n {
                radiusSquare += x[i] * x[i] + y[i] * y[i]
            }
            let currentRadius = max((radiusSquare / Double(n)).squareRoot(), 1e-9)
            let displacementLimit = 1e-3 * currentRadius
            guard iteration >= minIterations else { continue }
            let slot = iteration % convergenceWindow
            displacementHistory[slot] = totalDisplacement / Double(n)
            swingHistory[slot] = finalSwingRatio >= 0.99
            if displacementHistory.allSatisfy({ $0 < displacementLimit })
                || swingHistory.allSatisfy({ $0 }) {
                converged = true
                break
            }
        }

        // Cool-down tail (compute's quench, shortened): the speed system
        // sustains a mild limit cycle by design; the geometric decay
        // settles the refinement onto its nearest equilibrium.
        var cooldownSpeed = max(speed, 1e-6)
        for _ in 0..<cooldownPasses {
            iterationsRun += 1
            let forces = computeForces(x: x, y: y)
            var totalDisplacement = 0.0
            for i in 0..<n {
                let forceNorm = (forces.fx[i] * forces.fx[i] + forces.fy[i] * forces.fy[i]).squareRoot()
                guard forceNorm > 0 else { continue }
                let step = min(cooldownSpeed * forceNorm, maxDisplacement * capMultiple[i])
                x[i] += forces.fx[i] * step / forceNorm
                y[i] += forces.fy[i] * step / forceNorm
                totalDisplacement += step
            }
            cooldownSpeed *= cooldownDecay
            if totalDisplacement / Double(n) < 1e-9 {
                break
            }
        }

        // 6. Output: caller-supplied normalization (canvas continuity) or
        //    a fresh fit identical to compute's.
        let map: AtlasNormalization
        if let normalization {
            map = normalization
        } else {
            var minX = Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for i in 0..<n {
                minX = min(minX, x[i]); maxX = max(maxX, x[i])
                minY = min(minY, y[i]); maxY = max(maxY, y[i])
            }
            let width = max(maxX - minX, 1e-9)
            let height = max(maxY - minY, 1e-9)
            let aspect = min(max(canvasAspect, 0.1), 10)
            let usable = outputSide - 2 * outputMargin
            let targetWidth = aspect >= 1 ? usable : usable * aspect
            let targetHeight = aspect >= 1 ? usable / aspect : usable
            let scale = min(targetWidth / width, targetHeight / height)
            map = AtlasNormalization(
                scale: scale,
                offsetX: outputSide / 2 - (minX + maxX) / 2 * scale,
                offsetY: outputSide / 2 - (minY + maxY) / 2 * scale)
        }

        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(n)
        var working: [String: CGPoint] = [:]
        working.reserveCapacity(n)
        for i in 0..<n {
            positions[sortedIDs[i]] = map.apply(x: x[i], y: y[i])
            working[sortedIDs[i]] = CGPoint(x: x[i], y: y[i])
        }
        return AtlasResult(
            positions: positions,
            workingPositions: working,
            iterationsRun: iterationsRun,
            converged: converged,
            finalSwingRatio: finalSwingRatio,
            normalization: map)
    }
}
