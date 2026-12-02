import Foundation
import CoreGraphics
@testable import Aglog

/// Density-matched synthetic fixture (FR-4 readability regression target).
///
/// Measured profile of the REAL 253-node / 526-link live graph the first user
/// called "very jumbled": kinds Concept 78, Artifact 48, Activity 69, Knowledge 30,
/// Session 22, Project 3, Repository 2, Actor 1; SEVEN mega-hubs concentrate the
/// density (degrees 47, 40, 27, 25, 25, 23, 22 — funneling ~200 of the 526
/// edges) while 241 nodes sit below degree 10. The old synthetic 1k test graph
/// (`ForceLayoutTests.syntheticGraph`) is structurally EASIER than this — which
/// is exactly why its perf test passed while the real graph rendered as a
/// hairball.
///
/// This generator reproduces that profile deterministically (no randomness —
/// pure index arithmetic, so the fixture is stable test data):
///   • 253 nodes with the exact kind mix above.
///   • The 7 mega-hubs with EXACT degrees 47/40/27/25/25/23/22, wired
///     kind-plausibly (repository → actor/projects/sessions/artifacts, concept →
///     activities/knowledge, session → activities, actor → sessions/concepts).
///   • A long low-degree tail: every one of the 246 non-hub nodes ends up
///     below degree 10 (mean ≈ 3.4), mirroring the real graph's 241.
///   • Exactly 526 unique links.
enum DensityMatchedGraph {
    /// The seven mega-hubs, id → exact degree (matches the live measurement).
    static let megaHubs: [(id: String, degree: Int)] = [
        ("Repository/aglog", 47),
        ("Concept/terminusdb", 40),
        ("Concept/provenance", 27),
        ("Session/mega-1", 25),
        ("Session/mega-2", 25),
        ("Concept/go", 23),
        ("Actor/hermes", 22),
    ]

    static let megaHubIDs = Set(megaHubs.map(\.id))

    // MARK: - Node pools (246 non-hub nodes; ids carry the kind prefix)

    private static let repositoryOthers = ["Repository/other-repo"]                        // 1
    private static let projects = (0..<3).map { "Project/p\($0)" }                          // 3
    private static let sessions = (0..<20).map { "Session/s\($0)" }                         // 20
    private static let concepts = (0..<75).map { "Concept/c\($0)" }                         // 75
    private static let activities = (0..<69).map { "Activity/a\($0)" }                      // 69
    private static let artifacts = (0..<48).map { "Artifact/f\($0)" }                        // 48
    private static let knowledge = (0..<30).map { "Knowledge/k\($0)" }                       // 30

    /// All 246 non-hub ids in a fixed order (used by the deterministic tail pass).
    static let tailIDs: [String] =
        repositoryOthers + projects + sessions + concepts + activities + artifacts + knowledge

    /// Number of links the generator must produce (the live measurement).
    static let expectedLinkCount = 526

    // MARK: - Generation

    /// The full 253-node / 526-link graph as layout inputs.
    static func make() -> (nodes: [ForceLayout.LayoutNode], links: [ForceLayout.LayoutLink]) {
        var links: [ForceLayout.LayoutLink] = []
        links.reserveCapacity(expectedLinkCount)

        func link(_ a: String, _ b: String) {
            links.append(ForceLayout.LayoutLink(source: a, target: b))
        }

        func range(_ prefix: String, _ from: Int, _ to: Int) -> [String] {
            (from..<to).map { "\(prefix)\($0)" }
        }

        // 1. Mega-hub edges — exact degrees, kind-plausible wiring (rels in comments;
        //    the layout is rel-agnostic, FR-4 renders rel as edge color only).
        //    Repository/aglog (47): the actor, all 3 projects, 12 sessions, 31 artifacts.
        link("Repository/aglog", "Actor/hermes")                                  // .actors
        for id in range("Project/p", 0, 3) { link("Repository/aglog", id) }       // .project
        for id in range("Session/s", 0, 12) { link("Repository/aglog", id) }        // .repositories
        for id in range("Artifact/f", 0, 31) { link("Repository/aglog", id) }      // .repository
        //    Concept/terminusdb (40): 25 activities, 10 knowledge, 5 artifacts.
        for id in range("Activity/a", 0, 25) { link(id, "Concept/terminusdb") }     // .mentions
        for id in range("Knowledge/k", 0, 10) { link(id, "Concept/terminusdb") }    // .about
        for id in range("Artifact/f", 31, 36) { link(id, "Concept/terminusdb") }    // .discovered_in
        //    Concept/provenance (27): 21 activities, 6 artifacts.
        for id in range("Activity/a", 25, 46) { link(id, "Concept/provenance") }   // .mentions
        for id in range("Artifact/f", 36, 42) { link(id, "Concept/provenance") }    // .discovered_in
        //    Session/mega-1 (25): 19 activities, 6 knowledge.
        for id in range("Activity/a", 46, 65) { link(id, "Session/mega-1") }       // .part_of
        for id in range("Knowledge/k", 10, 16) { link(id, "Session/mega-1") }       // .session
        //    Session/mega-2 (25): 4 activities, 6 knowledge, 6 artifacts, 9 concepts.
        for id in range("Activity/a", 65, 69) { link(id, "Session/mega-2") }        // .part_of
        for id in range("Knowledge/k", 16, 22) { link(id, "Session/mega-2") }       // .session
        for id in range("Artifact/f", 42, 48) { link(id, "Session/mega-2") }        // .produced
        for id in range("Concept/c", 0, 9) { link(id, "Session/mega-2") }           // .mentions
        //    Concept/go (23): 8 sessions, 11 concepts, 4 knowledge.
        for id in range("Session/s", 12, 20) { link(id, "Concept/go") }              // .related_to
        for id in range("Concept/c", 9, 20) { link(id, "Concept/go") }               // .related_to
        for id in range("Knowledge/k", 22, 26) { link(id, "Concept/go") }            // .about
        //    Actor/hermes (22): the repository (edge already exists — deduped by the
        //    layout), 4 sessions, 4 knowledge, 13 concepts.
        for id in range("Session/s", 16, 20) { link("Actor/hermes", id) }            // .actor
        for id in range("Knowledge/k", 26, 30) { link("Actor/hermes", id) }          // .actor
        for id in range("Concept/c", 20, 33) { link("Actor/hermes", id) }            // .actor

        // 2. Low-degree tail: 318 unique edges over the 246 tail nodes via two
        //    deterministic stride passes (ring stride 1 → 246 edges, then the
        //    first 72 pairs of stride 5). Every tail node ends with degree ≤ 6.
        let tail = tailIDs
        let count = tail.count
        for i in 0..<count {
            link(tail[i], tail[(i + 1) % count])
        }
        for i in 0..<72 {
            link(tail[i], tail[(i + 5) % count])
        }

        // 3. Assemble nodes (253 total).
        let nodeIDs = tail + megaHubs.map(\.id)
        precondition(nodeIDs.count == 253, "fixture kind mix drifted: \(nodeIDs.count)")
        precondition(links.count == expectedLinkCount, "fixture link count drifted: \(links.count)")
        return (nodeIDs.map(ForceLayout.LayoutNode.init(id:)), links)
    }

    /// The same graph as wire `GraphNode`s (label = id's last path component) —
    /// for view-model-level tests (label policy). `GraphNode` is Decodable-only.
    static func graphNodes() throws -> [GraphNode] {
        let (nodes, _) = make()
        func kind(of id: String) -> String { String(id.prefix(while: { $0 != "/" })) }
        func label(of id: String) -> String { String(id.split(separator: "/").last ?? "") }
        var json = "["
        for (index, node) in nodes.enumerated() {
            if index > 0 { json += "," }
            json += "{\"id\":\"\(node.id)\",\"type\":\"\(kind(of: node.id))\",\"label\":\"\(label(of: node.id))\"}"
        }
        json += "]"
        return try JSONDecoder().decode([GraphNode].self, from: Data(json.utf8))
    }

    /// Unique-edge degree map over the layout inputs.
    static func degrees(links: [ForceLayout.LayoutLink]) -> [String: Int] {
        var seen = Set<String>()
        var degree: [String: Int] = [:]
        for link in links {
            let key = link.source < link.target ? "\(link.source)|\(link.target)" : "\(link.target)|\(link.source)"
            guard seen.insert(key).inserted else { continue }
            degree[link.source, default: 0] += 1
            degree[link.target, default: 0] += 1
        }
        return degree
    }

    /// Direct neighbors of `hubID` (the hub-spread gate's subject set).
    static func neighbors(of hubID: String, links: [ForceLayout.LayoutLink]) -> [String] {
        var result: [String] = []
        for link in links {
            if link.source == hubID { result.append(link.target) }
            if link.target == hubID { result.append(link.source) }
        }
        return result.sorted()
    }

    // MARK: - Grouped wire variant (plan Step 2d crossing-pressure gates)

    /// The density-matched graph as WIRE payload data — the same 253/526
    /// profile, rel-typed for the aggregation (ForceLayout is rel-agnostic,
    /// which is why `make()` carries none), PLUS the structural chain the
    /// group-by derives its keys from (activity→session→project,
    /// knowledge→activity): the REAL live graph carries these links; the
    /// layout-only fixture omits them because the plain layout never reads
    /// rels. `make()` — the readability-gate fixture — is UNCHANGED.
    ///
    /// Added edges (98): every activity → a session (46), every session → a
    /// project (22), every knowledge → its discovering activity (30). None
    /// touches a mega-hub's degree except mega-1/mega-2 (already sessions).
    static func groupedWireGraph() throws -> (nodes: [GraphNode], links: [GraphLink]) {
        let (layoutNodes, layoutLinks) = make()
        var links = layoutLinks.map { link in
            GraphLink(source: link.source, target: link.target, rel: rel(for: link.source, target: link.target))
        }
        for i in 0..<46 {
            links.append(GraphLink(source: "Activity/a\(i)", target: "Session/s\(i % 20)", rel: .session))
        }
        for i in 0..<20 {
            links.append(GraphLink(source: "Session/s\(i)", target: "Project/p\(i % 3)", rel: .project))
        }
        links.append(GraphLink(source: "Session/mega-1", target: "Project/p0", rel: .project))
        links.append(GraphLink(source: "Session/mega-2", target: "Project/p1", rel: .project))
        for i in 0..<30 {
            links.append(GraphLink(source: "Knowledge/k\(i)", target: "Activity/a\(i % 69)", rel: .discoveredIn))
        }
        return (try graphNodes(), links)
    }

    /// Kind-plausible rel for a fixture edge (the layout fixture's comments).
    private static func rel(for source: String, target: String) -> LinkRel {
        func kind(_ id: String) -> String { String(id.prefix(while: { $0 != "/" })) }
        switch (kind(source), kind(target)) {
        case ("Activity", "Session"): return .session
        case ("Activity", "Concept"): return .mentions
        case ("Knowledge", "Concept"): return .about
        case ("Knowledge", "Session"): return .session
        case ("Knowledge", "Activity"): return .discoveredIn
        case ("Artifact", "Concept"): return .discoveredIn
        case ("Artifact", "Session"): return .produced
        case ("Session", "Project"): return .project
        case ("Repository", "Actor"): return .actors
        case ("Repository", "Project"): return .project
        case ("Repository", "Session"): return .repositories
        case ("Repository", "Artifact"): return .repository
        case ("Actor", "Session"), ("Actor", "Knowledge"), ("Actor", "Concept"): return .actor
        default: return .relatedTo
        }
    }

    /// Deterministic semantic assignments for the density fixture — a
    /// plausible stand-in for the server's `/api/v1/cluster` (spec §3.2):
    /// on activity graphs the vector index clusters same-session work
    /// (activities with their session, the knowledge discovered there), so
    /// the stand-in assigns every activity to its session's cluster and
    /// every knowledge node to its discovering activity's session's
    /// cluster; nodes without a session chain stay singletons (the server
    /// clusters them separately, and they render individually — same rule).
    static func semanticAssignments() -> [String: String] {
        let (layoutNodes, _) = make()
        var assignments: [String: String] = [:]
        var sessionOfActivity: [String: String] = [:]
        for i in 0..<69 {
            sessionOfActivity["Activity/a\(i)"] = i < 46 ? "Session/s\(i % 20)" : (i < 65 ? "Session/mega-1" : "Session/mega-2")
        }
        for node in layoutNodes {
            func kind(_ id: String) -> String { String(id.prefix(while: { $0 != "/" })) }
            switch kind(node.id) {
            case "Activity":
                assignments[node.id] = sessionOfActivity[node.id]
            case "Knowledge":
                // Knowledge clusters with its discovering activity's session.
                if let n = trailingNumber(node.id) {
                    assignments[node.id] = sessionOfActivity["Activity/a\(n % 69)"]
                }
            default:
                break // singletons — no session chain
            }
        }
        return assignments
    }

    /// The trailing integer of an id's last path component ("mega-1" → 1).
    private static func trailingNumber(_ id: String) -> Int? {
        let last = String(id.split(separator: "/").last ?? "")
        var digits = ""
        for character in last.reversed() {
            guard character.isNumber, character.isASCII else { break }
            digits = String(character) + digits
        }
        return Int(digits)
    }
}
