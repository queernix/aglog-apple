import Testing
import Foundation
@testable import Aglog

/// Source-structure gates for the rendering rules that SwiftUI cannot expose
/// headlessly without a view-inspection dependency. These pin the layout
/// contract of the new type-aware renderer itself: unbounded selectable
/// prose/paths, full-width leading alignment, and no custom content
/// backgrounds/materials (the native-Form directive).
@MainActor
@Suite("Document type-aware rendering source rules")
struct DocumentRenderingSourceTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repoRoot.appending(path: relativePath),
            encoding: .utf8
        )
    }

    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    @Test func typedRendererHasNoLineLimits() throws {
        let code = Self.code(try Self.source("App/Views/DocumentDetailViews.swift"))
        #expect(!code.contains(".lineLimit("),
                "summary/detail/statement/cwd/path and reference labels must never be truncated")
    }

    @Test func typedRendererUsesNoCustomBackgroundsOrMaterials() throws {
        let code = Self.code(try Self.source("App/Views/DocumentDetailViews.swift"))
        #expect(!code.contains(".background("),
                "the inspector content layer is native Form/Section only — badges use stroked capsules, not custom backgrounds")
        #expect(!code.contains("Material"),
                "no custom materials in the type-aware content renderer")
    }

    @Test func longTextIsSelectableFullWidthAndLeadingAligned() throws {
        let code = Self.code(try Self.source("App/Views/DocumentDetailViews.swift"))
        let selectableCount = code.components(separatedBy: ".textSelection(.enabled)").count - 1
        #expect(selectableCount >= 8,
                "prose, facts, identities, names, counts, and list subtitles must be selectable")
        #expect(code.components(separatedBy: ".frame(maxWidth: .infinity, alignment: .leading)").count - 1 >= 5,
                "long-form values must take the full inspector width")
        #expect(code.components(separatedBy: ".multilineTextAlignment(.leading)").count - 1 >= 4,
                "long-form values must be leading-aligned")
    }

    @Test func inspectorUsesTypedRendererAndKeepsGenericFallback() throws {
        let code = Self.code(try Self.source("App/Views/InspectorView.swift"))
        #expect(code.contains("DocumentTypeDetailView(presentation: presentation)"),
                "known types must use the type-aware builder")
        #expect(code.contains("if presentation.isKnownType"),
                "the generic fallback must be selected only for unknown/future types")
        #expect(code.contains("fieldsSection(entry.document)"))
        #expect(code.contains("referencesSection(entry.document)"))
    }

    @Test func identityCarriesTypeColorIconAndHumanLabel() throws {
        let code = Self.code(try Self.source("App/Views/InspectorView.swift"))
        #expect(code.contains("NodeTypeColor.color(for: type)"))
        #expect(code.contains("NodeTypeIcon.symbol(for: type)"))
        #expect(code.contains("Text(presentation.title)"))
    }
}