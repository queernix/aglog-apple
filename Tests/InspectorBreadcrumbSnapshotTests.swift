import Testing
import Foundation
@testable import Aglog

/// 2026-12-03 user-reported crash: viewing a REPOSITORY node in the inspector
/// and clicking an EDGE in its edge list trapped EXC_BREAKPOINT on the main
/// thread — `closure #3 … in InspectorView.breadcrumbSection.getter` →
/// `Array._checkSubscript` → trap, inside `ForEachChild.updateValue()`.
///
/// Root cause: the breadcrumb `ForEach` used OFFSET identity
/// (`model.breadcrumb.indices`, `id: \.self`) while its body subscripted the
/// LIVE `@Observable` array — `model.breadcrumb[index]` re-read on every child
/// update. A stack mutation landing inside the same SwiftUI transaction (the
/// edge click's drill-down; a selection change resetting the stack through
/// `open`) leaves a child evaluating a stale index against the mutated array:
/// out of bounds, trap. The fix is VALUE SEMANTICS: capture the path ONCE per
/// view update (`let path = model.breadcrumb`) and read ONLY the snapshot
/// inside the ForEach — children evaluate against internally-consistent data,
/// and SwiftUI rebuilds with the next update's fresh snapshot. Offset
/// identity is deliberate and stays: drill-down paths may legally revisit a
/// document, so id-by-element would collide on duplicate ids.
///
/// Testability note (honest): the trap is a VIEW-LAYER transactional-identity
/// bug. The model's stack mutations (`drill`/`pop`/`pop(to:)`/`open`) are
/// synchronous, coherent, and never leave `breadcrumb` inconsistent with the
/// stack, so no model-level test can reproduce the crash — the mutation that
/// hurt the ForEach was the VIEW's own live re-read, which lives in the view
/// layer only. The RED gate is therefore the SOURCE-STRUCTURE pin
/// (`#filePath`-anchored file reads, the ErrorTextSelectionTests /
/// HistoryPopoverSizingTests / NodeTypeColorTests discipline): it fails
/// against the pre-fix source and pins that every breadcrumb read goes through
/// the captured snapshot. The model test below is NOT red against the pre-fix
/// code — it pins the repro's data transition (repository node + edge click →
/// the breadcrumb state change) and the VALUE-PROJECTION property the fix
/// depends on, as a regression guard.
@MainActor
@Suite("Inspector breadcrumb snapshot (2026-12-03 edge-click crash report)")
struct InspectorBreadcrumbSnapshotTests {
    // MARK: - Source-structure gates (#filePath discipline)

    /// Repo-root lookup mirrors `NodeTypeColorTests`' `#filePath` convention.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func viewSource(_ file: String) throws -> String {
        try String(contentsOf: repoRoot.appending(path: "App/Views/\(file)"), encoding: .utf8)
    }

    /// Comment-stripped source — the gates reason about CODE, not doc-comment
    /// mentions (a `/// …model.breadcrumb…` note must never satisfy a gate).
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The source slice between two anchor strings (the ErrorTextSelectionTests
    /// slicing discipline).
    private static func region(from startAnchor: String, to endAnchor: String, in source: String) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    /// THE reported case: the breadcrumb ForEach reads ONLY through a captured
    /// value snapshot — the once-per-update capture, the ForEach data from the
    /// same snapshot, exactly ONE live `model.breadcrumb` read in the whole
    /// section (the capture itself), and NO direct live subscript anywhere
    /// (the exact `model.breadcrumb[index]` that trapped).
    @Test func breadcrumbForEachReadsOnlyThroughACapturedValueSnapshot() throws {
        let source = try Self.viewSource("InspectorView.swift")
        let section = Self.code(String(try Self.region(
            from: "private var breadcrumbSection",
            to: "private func fieldsSection",
            in: source
        )))

        #expect(section.contains("let path = model.breadcrumb"),
                "breadcrumbSection must capture the path ONCE per view update (value snapshot) — live reads inside the ForEach are the crash")
        #expect(section.contains("ForEach(path.indices, id: \\.self)"),
                "the ForEach data must come from the captured snapshot too (offset identity stays — drill-down paths may legally revisit a document)")
        let liveReads = section.components(separatedBy: "model.breadcrumb").count - 1
        #expect(liveReads == 1,
                "breadcrumbSection must read model.breadcrumb exactly ONCE (the capture line) — found \(liveReads): every other read must go through the snapshot")
        #expect(!section.contains("model.breadcrumb["),
                "no direct live-array subscript in breadcrumbSection — model.breadcrumb[index] against a mid-transaction mutation is the EXC_BREAKPOINT trap")
    }

    /// The class-level invariant (the gate that would have caught the crash at
    /// review time): InspectorView NEVER subscripts a live `@Observable` model
    /// array directly — a model array is captured into a local value (per view
    /// update) and subscripts go through the snapshot. Sweeps the whole view
    /// file, so the pattern cannot re-enter through any other ForEach.
    @Test func inspectorNeverSubscriptsALiveModelArray() throws {
        let code = Self.code(try Self.viewSource("InspectorView.swift"))
        let regex = try #require(try NSRegularExpression(pattern: "model\\.[A-Za-z_][A-Za-z0-9_]*\\["))
        let matches = regex.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
        #expect(matches == 0,
                "InspectorView.swift subscripts a live @Observable model array directly at \(matches) site(s) — capture the array into a local value per view update and subscript the snapshot (the breadcrumb EXC_BREAKPOINT bug class)")
    }

    // MARK: - The repro's data transition (model level — NOT red; see the
    // suite header for why the honest red gate is the source pin above)

    /// Serves the repro's Repository document (the fixture set carries no
    /// Repository `/doc` payload, so the document is built inline with a
    /// normative curatable Set predicate — `related_to`, spec §2.2's
    /// predicate whitelist) and any other requested id as a minimal Concept,
    /// the InspectorTests stub discipline.
    @MainActor
    final class StubDocService: AglogServicing {
        private(set) var requestedIDs: [String] = []

        func rawDocument(id: String, ref: String?) async throws -> Data {
            requestedIDs.append(id)
            if id == "Repository/aglog" {
                return Data(#"""
                {"@id": "Repository/aglog", "@type": "Repository", "label": "aglog",
                 "related_to": ["Project/xdmod"]}
                """#.utf8)
            }
            return Data("""
            {"@id": "\(id)", "@type": "Concept", "label": "\(id)"}
            """.utf8)
        }

        func meta() async throws -> Meta {
            try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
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
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    /// The repro's data transition at the model level: a Repository node open
    /// in the inspector, an edge from the document's edge list clicked (the
    /// exact extraction the inspector renders + the exact `drill` call its
    /// reference button drives) → the stack pushes and the breadcrumb appends.
    /// Pins the VALUE-PROJECTION property the view fix depends on: a
    /// once-captured `breadcrumb` snapshot is immune to the stack mutation the
    /// click causes — a stale-offset child evaluates against consistent,
    /// in-bounds data instead of trapping.
    @Test func repositoryEdgeClickTransitionsTheBreadcrumbAsAValueSnapshot() async throws {
        let service = StubDocService()
        let model = InspectorModel(service: { service })

        // The repro's start state: a Repository node in the inspector.
        await model.open("Repository/aglog")
        #expect(model.phase == .populated)
        #expect(model.breadcrumb == ["Repository/aglog"])
        #expect(!model.canGoBack)

        // The inspector's edge list is exactly this extraction; clicking an
        // edge drives exactly this model call.
        let document = try #require(model.current?.document)
        let edge = try #require(
            DocumentReferences.references(in: document).first { $0.target == "Project/xdmod" }
        )

        // The view's per-update capture — taken BEFORE the click mutates the stack.
        let path = model.breadcrumb

        await model.drill(to: edge.target)  // the edge click

        // VALUE semantics: the captured snapshot is untouched by the mutation
        // (the property that makes the view's snapshot fix sound).
        #expect(path == ["Repository/aglog"])
        #expect(path.count == 1)
        // The live state moved on: the breadcrumb appended the edge target.
        #expect(model.breadcrumb == ["Repository/aglog", "Project/xdmod"])
        #expect(model.canGoBack)
        #expect(model.phase == .populated)
        // Index consistency of the live projection (what the ForEach renders).
        for (index, id) in model.breadcrumb.enumerated() {
            #expect(model.stack[index].document.id == id,
                    "breadcrumb[\(index)] must equal stack[\(index)] — the rendered path is the stack, in order")
        }
    }
}
