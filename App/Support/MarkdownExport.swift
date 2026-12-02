import Foundation
#if canImport(AppKit)
import AppKit
import UniformTypeIdentifiers
#endif

// MARK: - FR-10 workstream export (bytes verbatim; the client owns nothing else)

/// Suggested export filename: `workstream-<project-slug>.md` (FR-10). The slug
/// uses the CLI's `Slugify` semantics (see `AglogSlug`) so `Xdmod Portal!`
/// suggests `workstream-xdmod-portal.md`. A name with no slug characters falls
/// back to plain `workstream.md`.
enum WorkstreamFilename {
    static func suggested(projectName: String) -> String {
        let slug = AglogSlug.slugify(projectName)
        return slug.isEmpty ? "workstream.md" : "workstream-\(slug).md"
    }
}

/// The byte sink: writes the server's `/workstream` payload VERBATIM — no
/// transformation, no re-encoding (spec §6.4 Behavior: export bytes identical
/// to the CLI's `aglog workstream` output). Atomic so a cancel mid-write can
/// never leave a torn file.
enum WorkstreamWriter {
    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }
}

/// The save-dialog seam. The model drives ONE export path (menu command and
/// toolbar button both call `LibraryModel.exportWorkstream()`); the panel is
/// injected so tests substitute a deterministic presenter (NSSavePanel
/// automation in unit tests is flaky by nature — the seam is the testable part).
typealias SavePanelPresenter = @MainActor (_ suggestedName: String) async -> URL?

/// The production presenter: a standard `NSSavePanel` (spec §6.2). Runs as an
/// async sheet-modal session so the export path stays structured-concurrency
/// friendly; cancel returns `nil` (no write, no error).
@MainActor
enum WorkstreamSavePanel {
    @MainActor
    static func present(suggestedName: String) async -> URL? {
        #if canImport(AppKit)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedName
        if let markdown = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [markdown]
        }
        let response = await panel.begin()
        return response == .OK ? panel.url : nil
        #else
        _ = suggestedName
        return nil
        #endif
    }
}
