import CoreGraphics
import Foundation

/// `AtlasParameters` — the Atlas engine's persisted tuning surface (Codable
/// value; the app's AppConfig coercion discipline handles unknown → default
/// when this reaches persistence in P2/P4). Defaults mirror Gephi's
/// ForceAtlas2 settings (ScalingRatio 2, JitterTolerance 1 with Gephi's
/// size-aware auto-scaling, gravity on so disconnected components stay on
/// canvas, LinLog and strong gravity off — the FA2 paper's own warnings
/// about both).
public struct AtlasParameters: Codable, Hashable, Sendable, LayoutParameters {
    /// **ForceFeature multi-select** (redesign spec §Force-feature): which
    /// links contribute attraction, whether node kinds form repulsion
    /// classes, and whether forces are degree-weighted. Default = FA2
    /// behavior: every link attracts, degree weighting on, one repulsion
    /// class.
    public struct ForceFeature: Codable, Hashable, Sendable {
        /// Which link kinds (raw `rel` values) contribute attraction.
        /// `.all` includes untyped edges (`kind == ""`); `.only(set)` keeps
        /// untyped edges plus the selected kinds.
        public enum AttractionFilter: Codable, Hashable, Sendable {
            case all
            case only(Set<String>)
        }

        public var attraction: AttractionFilter
        /// FA2 degree weighting: repulsion/gravity use (deg+1); off → mass 1.
        public var degreeWeighting: Bool
        /// Node-kind (id prefix before "/") → repulsion class. Unlisted
        /// kinds share class 0. Empty → single class (default).
        public var repulsionClasses: [String: Int]
        /// Repulsion multiplier BETWEEN different classes (1 = no effect);
        /// > 1 pushes the classes apart (e.g. activities away from concepts).
        public var crossClassRepulsionScale: Double

        public init(
            attraction: AttractionFilter = .all,
            degreeWeighting: Bool = true,
            repulsionClasses: [String: Int] = [:],
            crossClassRepulsionScale: Double = 1
        ) {
            self.attraction = attraction
            self.degreeWeighting = degreeWeighting
            self.repulsionClasses = repulsionClasses
            self.crossClassRepulsionScale = crossClassRepulsionScale
        }

        func attracts(kind: String) -> Bool {
            switch attraction {
            case .all:
                return true
            case .only(let selected):
                return kind.isEmpty || selected.contains(kind)
            }
        }
    }

    /// LinLog attraction Fa = log(1+d) (FA2 Eq 3) — tighter, more separated
    /// clusters at slower convergence. Off by default.
    public var linLog: Bool
    /// Strong gravity Fg = kg·(deg+1)·d (FA2 Eq 5) — compact but biased;
    /// off by default.
    public var strongGravity: Bool
    /// Gravity scale kg (FA2 Eq 4: Fg = kg·(deg+1) toward the centroid).
    public var gravityScale: Double
    /// Repulsion scale kr (FA2 Eq 2: Fr = kr·(deg1+1)(deg2+1)/d).
    public var repulsionScale: Double
    /// Edge-weight exponent δ (FA2 Eq 6: attraction × w^δ; 0 = ignore).
    public var edgeWeightExponent: Double
    /// Fixed iteration budget — the engine also stops early on its swing /
    /// displacement criteria (FA2 itself never stops; the stop rule is ours).
    public var maxIterations: Int
    /// Jitter tolerance τ (FA2 Eq 14), auto-scaled per network size the way
    /// Gephi's reference implementation does (Gephi default: 1.0).
    public var jitterTolerance: Double
    public var features: ForceFeature

    public init(
        linLog: Bool = false,
        strongGravity: Bool = false,
        gravityScale: Double = 1,
        repulsionScale: Double = 2,
        edgeWeightExponent: Double = 1,
        maxIterations: Int = 500,
        jitterTolerance: Double = 1,
        features: ForceFeature = ForceFeature()
    ) {
        self.linLog = linLog
        self.strongGravity = strongGravity
        self.gravityScale = gravityScale
        self.repulsionScale = repulsionScale
        self.edgeWeightExponent = edgeWeightExponent
        self.maxIterations = maxIterations
        self.jitterTolerance = jitterTolerance
        self.features = features
    }

    public static let `default` = AtlasParameters()
}

/// The working→canvas affine map an Atlas run fitted (`AtlasResult
/// .normalization`). P2's anchored refinement consumes it: an incremental
/// update maps its refined working positions through the PREVIOUS run's
/// map, so the picture stays in the frame the user is looking at instead
/// of re-fitting (canvas positions are continuous across the update).
public struct AtlasNormalization: Hashable, Sendable {
    public let scale: Double
    public let offsetX: Double
    public let offsetY: Double

    public init(scale: Double, offsetX: Double, offsetY: Double) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    /// Working → canvas.
    public func apply(x: Double, y: Double) -> CGPoint {
        CGPoint(x: x * scale + offsetX, y: y * scale + offsetY)
    }

    /// Canvas → working (the inverse).
    public func inverse(_ point: CGPoint) -> (x: Double, y: Double) {
        ((point.x - offsetX) / scale, (point.y - offsetY) / scale)
    }

    /// The degenerate one-node map: working origin → canvas center.
    public static let centered = AtlasNormalization(scale: 1, offsetX: 500, offsetY: 500)
}

/// The engine result: canvas-normalized positions (the `LayoutEngine`
/// contract) plus the pre-normalization working positions — the P2
/// anchored-increment seam (refinement passes seed from `workingPositions`,
/// which are working-scale coordinates by contract) and the fitted
/// working→canvas map (refinement passes render through the PREVIOUS
/// run's `normalization` so the canvas frame persists).
public struct AtlasResult: Sendable {
    public let positions: [String: CGPoint]
    public let workingPositions: [String: CGPoint]
    public let iterationsRun: Int
    public let converged: Bool
    /// swg(G)/tra(G) at the final iteration (FA2 Eqs 11–13).
    public let finalSwingRatio: Double
    /// The working→canvas map `positions` were fitted through.
    public let normalization: AtlasNormalization
}

/// **Atlas** — the deterministic ForceAtlas2-model engine (redesign spec
/// §Architecture 2, literature report §2), Phase P1 core:
///
/// 1. **Init**: deterministic PivotMDS (Brandes–Pich) scaled to the engine's
///    working radius, or caller-supplied working positions (anchored
///    refinement). No randomness anywhere — the `seed` of the
///    `LayoutEngine` seam is accepted and ignored.
/// 2. **Forces** (FA2 paper, section refs in the report):
///    attraction Fa = d (LinLog: log(1+d)) per edge, × w^δ;
///    repulsion Fr = kr·(deg1+1)(deg2+1)/d via the Barnes–Hut quadtree
///    (θ = 1.2, fixed quadrant order — the 1/d falloff is what keeps dense
///    patches dense); gravity Fg = kg·(deg+1) toward the RUNNING centroid
///    (strong mode: ×d) — a deliberate deviation from Gephi's reference,
///    which pulls toward the fixed layout origin: centering on the running
///    centroid keeps a drifting or partially-seeded working frame
///    self-centered (and the P2 anchored refinement inherits that frame
///    coherently).
/// 3. **Adaptive speeds** (FA2 Eqs 8–14 with Gephi's reference dynamics):
///    per-node swinging damping, global speed s(G) = τ·tra/swg with the
///    ±50%/step rise cap, per-network jitter-tolerance auto-scaling, and
///    Gephi's speed-efficiency protection. NOTE (deviation, deliberate):
///    the paper's Eq 9 is the literal `s(n) = ks·s(G)/(1 + s(G)·swg(n))` —
///    no radical and no mass factor (mass enters only through the global
///    aggregates of Eqs 11–13). This engine follows Gephi's reference
///    implementation form `1 + √(s·swg)` (graph-tool and the graphology
///    fa2 port agree) — the gentler damping of the two; an earlier note
///    here wrongly attributed the radical to the paper itself.
/// 4. **Stop** (the paper's engine never stops — the rule is ours):
///    exact equilibrium (swg(G) = 0), OR sustained convergence — mean
///    displacement below 1e-3·R for 10 consecutive iterations, OR sustained
///    oscillation (swing ratio ≥ 0.99 for 10 consecutive iterations, i.e.
///    all remaining force activity is jitter), all after a 30-iteration
///    floor — OR the fixed `maxIterations` budget.
/// 5. **Output**: fit (no distortion) into the aspect-adjusted rect inside
///    the shared [40, 960]² canvas, centered at (500, 500).
///
/// Determinism discipline (report §6A): id-sorted node order everywhere,
/// canonicalized (deduplicated, direction-normalized, sorted) edges, fixed
/// quadrant order, fixed traversal orders, no unordered-collection
/// iteration, no Foundation.random — same input → byte-identical output.
public struct AtlasLayout: Sendable, LayoutEngine {
    public static let id = "atlas"
    public let displayName = "Atlas (ForceAtlas2 + PivotMDS)"

    private enum Constant {
        /// Barnes–Hut opening angle (FA2 default).
        static let theta = 1.2
        /// Max displacement per node per iteration (FA2 Eq 10, ksmax = 10).
        static let maxDisplacement: Double = 10
        /// Attraction distance floor (coincident endpoints).
        static let attractionFloor = 0.01
        /// Convergence: no stop before this many iterations.
        static let minIterations = 30
        /// Convergence: criteria must hold for this many consecutive iterations.
        static let convergenceWindow = 10
        /// Displacement criterion: mean movement < 1e-3 × working radius.
        static let displacementEpsilon = 1e-3
        /// Swing criterion: swg(G)/tra(G) at or above this = pure oscillation.
        static let swingRatioThreshold = 0.99
        static let minSpeedEfficiency = 0.05
        /// Cool-down (limit-cycle quench): geometric decay per iteration.
        static let cooldownIterations = 25
        static let cooldownDecay = 0.6
        static let outputSide = 1000.0
        static let outputMargin = 40.0
    }

    public init() {}

    // MARK: - LayoutEngine conformance

    public func layout(
        ids: [String],
        edges: [LayoutEdge],
        canvasAspect: Double,
        seed: UInt64,
        parameters: (any LayoutParameters)?
    ) -> [String: CGPoint] {
        // Atlas has no randomness — `seed` is accepted and ignored by design.
        let atlasParameters = (parameters as? AtlasParameters) ?? AtlasParameters.default
        return compute(
            ids: ids, edges: edges, canvasAspect: canvasAspect, parameters: atlasParameters
        ).positions
    }

    // MARK: - Typed entry point

    public func compute(
        ids: [String],
        edges: [LayoutEdge],
        canvasAspect: Double = 1,
        initialPositions: [String: CGPoint]? = nil,
        parameters: AtlasParameters? = nil
    ) -> AtlasResult {
        let params = parameters ?? .default
        let sortedIDs = Set(ids).sorted()
        let n = sortedIDs.count

        // Degenerate sizes.
        if n == 0 {
            return AtlasResult(
                positions: [:], workingPositions: [:], iterationsRun: 0, converged: true,
                finalSwingRatio: 0, normalization: .centered)
        }
        if n == 1 {
            let center = CGPoint(x: Constant.outputSide / 2, y: Constant.outputSide / 2)
            return AtlasResult(
                positions: [sortedIDs[0]: center], workingPositions: [sortedIDs[0]: .zero],
                iterationsRun: 0, converged: true, finalSwingRatio: 0, normalization: .centered)
        }

        var indexOf: [String: Int] = [:]
        indexOf.reserveCapacity(n)
        for (position, id) in sortedIDs.enumerated() { indexOf[id] = position }

        // 0. Canonical edges: (a < b), deduplicated by (pair, kind) keeping
        //    the heaviest weight, sorted — accumulation order must not depend
        //    on the server's link order/direction.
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
            if edge.key == lastKey && edge.kind == lastKind { continue } // dedupe, heaviest first
            canonical.append(edge)
            lastKey = edge.key
            lastKind = edge.kind
        }

        // 1. Degrees (over the full graph — masses describe graph structure
        //    even when the attraction filter excludes some link kinds).
        var degree = [Int](repeating: 0, count: n)
        for edge in canonical {
            degree[edge.a] += 1
            degree[edge.b] += 1
        }
        let mass: [Double] = degree.map { params.features.degreeWeighting ? Double($0 + 1) : 1 }

        // Attraction set: filtered edges with their weight^δ factors.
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

        // Repulsion classes (node kind = id prefix before "/").
        func kind(of id: String) -> String {
            String(id.prefix(while: { $0 != "/" }))
        }
        let classOf: [Int] = sortedIDs.map { params.features.repulsionClasses[kind(of: $0)] ?? 0 }
        let crossScale = params.features.crossClassRepulsionScale
        let classCount = Set(classOf).count
        let singleTree = classCount <= 1 || crossScale == 1

        // 2. Initial positions (working space). The PivotMDS embedding is
        //    centered, then scaled to HALF the gravity–repulsion equilibrium
        //    radius R* = Σm/(kr·kg) (0.5·R*, see below) — NOT the spring
        //    scale. PivotMDS output can be arbitrarily clumped (nodes with
        //    identical distance profiles pile up — the density fixture
        //    embeds most of the graph within a few units), which makes
        //    repulsion dominate globally: the layout then explodes at the
        //    displacement cap while the FA2 speed system "heats" on the
        //    smooth expansion and never quiesces. Starting AT the global
        //    force-balance scale keeps repulsion and attraction comparable
        //    from iteration 0. (`springScale` below is only the de-coincide
        //    spread radius and the edge-endpoint mass balance.)
        let sortedMass = mass.sorted()
        let medianMass = sortedMass[sortedMass.count / 2]
        // Spring scale from the EDGE-ENDPOINT mass (hub-influenced — the
        // median node mass ignores the mega-hubs that dominate spacing).
        var massSum = 0.0
        for edge in canonical {
            massSum += mass[edge.a] + mass[edge.b]
        }
        let meanEdgeMass = canonical.isEmpty ? medianMass : massSum / Double(2 * canonical.count)
        let springScale = (params.repulsionScale * meanEdgeMass * meanEdgeMass).squareRoot()
        var x = [Double](repeating: 0, count: n)
        var y = [Double](repeating: 0, count: n)
        if let initial = initialPositions {
            var provided = 0
            var meanX = 0.0, meanY = 0.0
            for (i, id) in sortedIDs.enumerated() {
                if let p = initial[id] {
                    x[i] = Double(p.x)
                    y[i] = Double(p.y)
                    meanX += Double(p.x)
                    meanY += Double(p.y)
                    provided += 1
                }
            }
            if provided > 0 && provided < n {
                // Nodes without a position (P2's new-node case) start at the
                // centroid of the provided ones.
                meanX /= Double(provided)
                meanY /= Double(provided)
                for i in 0..<n where initial[sortedIDs[i]] == nil {
                    x[i] = meanX
                    y[i] = meanY
                }
            }
        } else {
            let embedding = PivotMDS(
                nodeCount: n,
                edges: canonical.map { (source: $0.a, target: $0.b) }
            ).embed(dimensions: 2, pivotLimit: 64)
            var meanX = 0.0, meanY = 0.0
            for i in 0..<n {
                meanX += embedding.x[i]
                meanY += embedding.y[i]
            }
            meanX /= Double(n)
            meanY /= Double(n)
            for i in 0..<n {
                x[i] = embedding.x[i] - meanX
                y[i] = embedding.y[i] - meanY
            }
            // Target scale: the gravity–repulsion equilibrium radius
            // R* = Σm/(kr·kg) (peripheral-node force balance). Starting AT
            // the global equilibrium leaves only local structure to resolve;
            // a smaller init makes the whole graph drift outward for hundreds
            // of iterations (FA2's expansion phase), which never quiesces
            // within budget.
            let totalMass = mass.reduce(0, +)
            let gravityCoefficient = params.gravityScale * params.repulsionScale
            let equilibriumRadius =
                gravityCoefficient > 0
                ? totalMass / gravityCoefficient
                : springScale * Double(n).squareRoot()
            var rms = 0.0
            for i in 0..<n {
                rms += x[i] * x[i] + y[i] * y[i]
            }
            rms = (rms / Double(n)).squareRoot()
            if rms > 1e-12 {
                let scale = max(0.5 * equilibriumRadius, 1e-9) / rms
                for i in 0..<n {
                    x[i] *= scale
                    y[i] *= scale
                }
            } else {
                // Degenerate embedding (all points identical): deterministic
                // id-order ring at the equilibrium scale.
                let radius = max(0.5 * equilibriumRadius, 1e-9)
                for i in 0..<n {
                    let angle = 2 * .pi * (Double(i) + 0.5) / Double(n)
                    x[i] = radius * cos(angle)
                    y[i] = radius * sin(angle)
                }
            }
        }

        // 2b. De-coincidence: PivotMDS maps nodes with identical distance
        //     profiles to identical points (symmetric graphs produce many —
        //     the density fixture has hundreds); exact duplicates saturate
        //     the displacement cap with rigid-body repulsion. Spread every
        //     duplicate group on a small circle, members in id order.
        deCoincide(&x, &y, spread: springScale * 0.1)

        // 3. FA2 iterations (adaptive speeds, swinging damping).
        var oldFx = [Double](repeating: 0, count: n)
        var oldFy = [Double](repeating: 0, count: n)
        var speed = 1.0
        var speedEfficiency = 1.0
        var iterationsRun = 0
        var converged = false
        var finalSwingRatio = 0.0
        var displacementHistory = [Double](repeating: .infinity, count: Constant.convergenceWindow)
        var swingHistory = [Bool](repeating: false, count: Constant.convergenceWindow)
        let budget = max(1, params.maxIterations)

        // One force pass (attraction + Barnes–Hut repulsion + gravity).
        // Shared by the FA2 main loop and the cool-down so both phases use
        // bit-identical force definitions.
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

            // Attraction along (filtered) edges — Fa = d (or log(1+d)).
            for edge in attractions {
                var dx = x[edge.b] - x[edge.a]
                var dy = y[edge.b] - y[edge.a]
                var distance = (dx * dx + dy * dy).squareRoot()
                if distance < Constant.attractionFloor {
                    if distance < 1e-12 {
                        dx = edge.a < edge.b ? 1 : -1
                        dy = (edge.a & 1) == 0 ? 1 : -1
                    }
                    distance = Constant.attractionFloor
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

            // Repulsion via Barnes–Hut (kr·mass_i × the tree kernel).
            if singleTree {
                let tree = BarnesHutTree(points: x, y: y, masses: mass)
                for i in 0..<n {
                    let kernel = tree.repulsionKernel(
                        queryX: x[i], queryY: y[i], excludeIndex: i, theta: Constant.theta)
                    fx[i] += params.repulsionScale * mass[i] * kernel.x
                    fy[i] += params.repulsionScale * mass[i] * kernel.y
                }
            } else {
                // Per-class trees (sorted class order — never dictionary order).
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
                            queryX: x[i], queryY: y[i], excludeIndex: exclude, theta: Constant.theta)
                        kernelX += scale * kernel.x
                        kernelY += scale * kernel.y
                    }
                    fx[i] += params.repulsionScale * mass[i] * kernelX
                    fy[i] += params.repulsionScale * mass[i] * kernelY
                }
            }

            // Gravity toward the running centroid. Gephi's reference gravity
            // is the repulsion coefficient × the gravity setting
            // (ForceFactory linRepulsion.apply(Node, double g)), i.e.
            // Fg = kr·kg·(deg+1) — normal mode constant-magnitude toward the
            // center, strong mode ∝ distance (FA2 Eqs 4–5). DEVIATION
            // (deliberate): the reference pulls toward the fixed layout
            // origin; this engine pulls toward the RUNNING centroid, so a
            // partially-seeded or drifting working frame stays self-centered
            // (anchored refinement relies on exactly that).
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
            return (fx, fy)
        }

        for iteration in 0..<budget {
            iterationsRun = iteration + 1

            let forces = computeForces(x: x, y: y)
            let fx = forces.fx
            let fy = forces.fy

            // 3d. Adaptive speed system (FA2 Eqs 8–14, Gephi reference form).
            var totalSwinging = 0.0
            var totalTraction = 0.0
            var swinging = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let sdx = fx[i] - oldFx[i]
                let sdy = fy[i] - oldFy[i]
                let swg = (sdx * sdx + sdy * sdy).squareRoot()
                let tdx = fx[i] + oldFx[i]
                let tdy = fy[i] + oldFy[i]
                let tra = 0.5 * (tdx * tdx + tdy * tdy).squareRoot()
                swinging[i] = swg
                totalSwinging += mass[i] * swg
                totalTraction += mass[i] * tra
            }

            if totalSwinging == 0 {
                converged = true // exact equilibrium (all forces unchanged & vanishing)
                finalSwingRatio = 0
                break
            }
            if totalTraction == 0 {
                // Pure oscillation with no converging component — nothing
                // more to gain; only report convergence past the floor.
                converged = iteration >= Constant.minIterations
                finalSwingRatio = .infinity
                break
            }

            // Jitter tolerance auto-scaling (Gephi): bigger networks tolerate
            // more swing; the tolerance tracks the traction scale.
            let optimalTolerance = 0.05 * Double(n).squareRoot()
            let jt = params.jitterTolerance
                * max(optimalTolerance.squareRoot(), min(10, optimalTolerance * totalTraction / Double(n * n)))
            if totalSwinging / totalTraction > 2 {
                speedEfficiency = max(Constant.minSpeedEfficiency, speedEfficiency * 0.5)
            }
            let targetSpeed = jt * speedEfficiency * totalTraction / totalSwinging
            if totalSwinging > jt * totalTraction {
                speedEfficiency = max(Constant.minSpeedEfficiency, speedEfficiency * 0.7)
            } else if speed < 1000 {
                speedEfficiency *= 1.3
            }
            // Eq 14 + the paper's 50%-per-step rise cap.
            speed = speed + min(targetSpeed - speed, 0.5 * speed)

            // 3e. Apply displacements with the local swinging damping and
            //     the Eq 10 displacement cap.
            var totalDisplacement = 0.0
            for i in 0..<n {
                let forceX = fx[i]
                let forceY = fy[i]
                oldFx[i] = forceX
                oldFy[i] = forceY
                let forceNorm = (forceX * forceX + forceY * forceY).squareRoot()
                if forceNorm == 0 { continue }
                var factor = speed / (1 + (speed * swinging[i]).squareRoot())
                factor = min(factor * forceNorm, Constant.maxDisplacement) / forceNorm
                x[i] += forceX * factor
                y[i] += forceY * factor
                totalDisplacement += factor * forceNorm
            }

            // 3f. Stop criteria (spec: swing-ratio + fixed budget). The
            //     displacement limit tracks the CURRENT layout scale (the
            //     working radius drifts during the run), so quiescence is
            //     scale-relative, not init-relative.
            finalSwingRatio = totalSwinging / totalTraction
            var radiusSquare = 0.0
            for i in 0..<n {
                radiusSquare += x[i] * x[i] + y[i] * y[i]
            }
            let currentRadius = max((radiusSquare / Double(n)).squareRoot(), 1e-9)
            let displacementLimit = Constant.displacementEpsilon * currentRadius
            guard iteration >= Constant.minIterations else { continue }
            let slot = iteration % Constant.convergenceWindow
            displacementHistory[slot] = totalDisplacement / Double(n)
            swingHistory[slot] = finalSwingRatio >= Constant.swingRatioThreshold
            if displacementHistory.allSatisfy({ $0 < displacementLimit })
                || swingHistory.allSatisfy({ $0 }) {
                converged = true
                break
            }
        }

        // 3g. Cool-down: FA2's speed system sustains a mild limit cycle
        //     (by design — it is a continuous interactive layout), so the
        //     state at stop depends on the cycle's phase and any refined
        //     run re-inflates the jitter. Quench with a geometrically
        //     decaying speed so the layout settles onto the nearest force
        //     equilibrium; the total cool-down displacement is bounded by
        //     speed₀·‖F‖/(1−0.6), so it only ever moves the layout locally.
        var cooldownSpeed = max(speed, 1e-6)
        var cooldownIterationsRun = 0
        for _ in 0..<Constant.cooldownIterations {
            cooldownIterationsRun += 1
            let forces = computeForces(x: x, y: y)
            var totalDisplacement = 0.0
            for i in 0..<n {
                let forceNorm = (forces.fx[i] * forces.fx[i] + forces.fy[i] * forces.fy[i]).squareRoot()
                guard forceNorm > 0 else { continue }
                let step = min(cooldownSpeed * forceNorm, Constant.maxDisplacement)
                x[i] += forces.fx[i] * step / forceNorm
                y[i] += forces.fy[i] * step / forceNorm
                totalDisplacement += step
            }
            cooldownSpeed *= Constant.cooldownDecay
            if totalDisplacement / Double(n) < 1e-9 {
                break
            }
        }
        iterationsRun += cooldownIterationsRun // actual passes run (the early break counts honestly)

        // 4. Normalize into the aspect-adjusted rect inside the shared
        //    [40, 960]² canvas (fit — no distortion).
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
        let usable = Constant.outputSide - 2 * Constant.outputMargin
        let targetWidth = aspect >= 1 ? usable : usable * aspect
        let targetHeight = aspect >= 1 ? usable / aspect : usable
        let scale = min(targetWidth / width, targetHeight / height)
        let offsetX = Constant.outputSide / 2 - (minX + maxX) / 2 * scale
        let offsetY = Constant.outputSide / 2 - (minY + maxY) / 2 * scale

        var positions: [String: CGPoint] = [:]
        positions.reserveCapacity(n)
        var working: [String: CGPoint] = [:]
        working.reserveCapacity(n)
        for i in 0..<n {
            positions[sortedIDs[i]] = CGPoint(x: x[i] * scale + offsetX, y: y[i] * scale + offsetY)
            working[sortedIDs[i]] = CGPoint(x: x[i], y: y[i])
        }
        return AtlasResult(
            positions: positions,
            workingPositions: working,
            iterationsRun: iterationsRun,
            converged: converged,
            finalSwingRatio: finalSwingRatio,
            normalization: AtlasNormalization(scale: scale, offsetX: offsetX, offsetY: offsetY))
    }

    /// Spread exact-duplicate positions on a small circle (radius = 10% of
    /// the spring scale), group members in id order at even-step angles.
    /// Groups are processed in first-member id order — never dictionary
    /// order — so the pass is deterministic.
    private func deCoincide(_ x: inout [Double], _ y: inout [Double], spread: Double) {
        let n = x.count
        guard n > 1 else { return }
        var groupOf: [String: Int] = [:]
        var groups: [[Int]] = []
        for i in 0..<n {
            let key = "\(x[i].bitPattern),\(y[i].bitPattern)"
            if let group = groupOf[key] {
                groups[group].append(i)
            } else {
                groupOf[key] = groups.count
                groups.append([i])
            }
        }
        let spread = max(spread, 1e-9)
        for members in groups where members.count > 1 {
            for (offset, member) in members.enumerated() {
                let angle = 2 * .pi * (Double(offset) + 0.5) / Double(members.count)
                x[member] += spread * cos(angle)
                y[member] += spread * sin(angle)
            }
        }
    }
}
