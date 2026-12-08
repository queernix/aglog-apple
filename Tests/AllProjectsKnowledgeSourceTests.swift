import Testing
import Foundation
@testable import Aglog

/// Source-structure gates for the FR-11 All-Projects contract that behavior
/// tests cannot see: `q` MUST be sent to the backend (never re-implemented as
/// client-side text filtering), and the filter surface MUST be native
/// SwiftUI controls.
@MainActor
@Suite("All-Projects knowledge source rules")
struct AllProjectsKnowledgeSourceTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repoRoot.appending(path: relativePath),
            encoding: .utf8
        )
    }

    /// Strip comment-only lines so documentation that mentions the retired
    /// shape cannot satisfy or trip a source assertion.
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private static func section(
        of code: String,
        from startMarker: String,
        to endMarker: String
    ) throws -> String {
        let start = try #require(code.range(of: startMarker))
        let end = try #require(code.range(of: endMarker))
        return String(code[start.lowerBound..<end.lowerBound])
    }

    @Test func allKnowledgeSectionSendsQInsteadOfFilteringLocally() throws {
        let code = Self.code(try Self.source("App/Support/LibraryModel.swift"))
        let section = try Self.section(
            of: code,
            from: "var knowledgeQueryParameter: String?",
            to: "var sections: [TimelineSection] {"
        )
        #expect(section.contains("q: knowledgeQueryParameter"),
                "q must be passed to the service as a backend query parameter")
        #expect(section.contains("fetchKnowledge("),
                "the All-Projects corpus must come from GET /knowledge")
        // NORMATIVE: the client must not re-implement statement/detail text
        // filtering. The per-project KnowledgeList search is a different
        // code path and is intentionally outside this section.
        #expect(!section.contains("KnowledgeList.filter"))
        #expect(!section.contains("knowledgeQuery.lowercased()"))
        #expect(!section.contains("statement.lowercased()"))
        #expect(!section.contains("detail.lowercased()"))
        // hide-superseded is the ONLY local narrowing of the fetched array.
        #expect(section.contains("var visibleAllKnowledgeEntries: [KnowledgeEntry]"))
        #expect(section.contains("compactMap(\\.supersedes)"))
    }

    @Test func allKnowledgeViewUsesNativeControlsAndServerBackedRows() throws {
        let code = Self.code(try Self.source("App/Views/KnowledgeView.swift"))
        // Native scope switch + filter controls (no custom control inventions).
        #expect(code.contains(".pickerStyle(.segmented)"))
        #expect(code.contains(".pickerStyle(.menu)"))
        #expect(code.contains("Toggle(\"Hide superseded\""))
        #expect(code.contains("TextField("))
        #expect(!code.contains(".searchable"))
        // The All-Projects list renders the server response + the
        // hide-superseded view toggle, NOT the per-project search filter.
        #expect(code.contains("let entries = model.visibleAllKnowledgeEntries"))
        let listSection = try Self.section(
            of: code,
            from: "private var allKnowledgeList: some View",
            to: "private var perProjectKnowledgeList: some View"
        )
        #expect(!listSection.contains("KnowledgeList.filter"))
        #expect(!listSection.contains("knowledgeQuery"))
        #expect(listSection.contains("visibleAllKnowledgeEntries"))
        // Derived project/actor context + stable AX identifiers for the rows.
        #expect(code.contains(#"knowledge.entry.project.\(entry.id)"#))
        #expect(code.contains(#"knowledge.entry.actors.\(entry.id)"#))
    }

    @Test func allProjectsScopeHasNoNeedsProjectState() throws {
        let code = Self.code(try Self.source("App/Support/LibraryModel.swift"))
        let phase = try Self.section(
            of: code,
            from: "enum AllKnowledgePhase: Equatable",
            to: "struct RevealRequest: Equatable"
        )
        #expect(!phase.contains("needsProject"),
                "FR-20: the All-Projects corpus is server-wide; no project gate")
        let view = Self.code(try Self.source("App/Views/KnowledgeView.swift"))
        #expect(view.contains("allKnowledgeFirstRunState"))
        #expect(view.contains("allKnowledgeNoMatchesState"))
    }
}