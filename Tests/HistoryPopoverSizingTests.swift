import Testing
import Foundation
@testable import Aglog

/// 2026-12-03 user report: the toolbar's revision-history popover opened
/// "very squat — not even tall enough to see the first listing in full."
/// Root cause: the revision list is a `ScrollView` (which has NO intrinsic
/// content size) inside a maxHeight-ONLY frame — a macOS popover sizes to
/// its content's ideal, and a max-only frame collapses that ideal toward
/// zero, so the popover opened squat. The gate: the list's frame must carry
/// a minHeight FLOOR alongside its cap.
///
/// Testability note (honest): `.frame` is a view-layer modifier — this
/// package has NO view-inspection dependency (no ViewInspector), so the
/// modifier cannot be asserted by evaluating a rendered hierarchy
/// headlessly. This gate therefore follows the repo's SOURCE-STRUCTURE pin
/// pattern (`#filePath`-anchored file reads, the ErrorTextSelectionTests /
/// NodeTypeColorTests discipline).
///
/// Scope note: this pins the PRESENCE of the minHeight floor, not its
/// number — the floor may tune; a max-only frame is the bug.
@Suite("History popover sizing (2026-12-03 squat-popover report)")
struct HistoryPopoverSizingTests {
    /// Repo-root lookup mirrors `NodeTypeColorTests`' `#filePath` convention.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func viewSource(_ file: String) throws -> String {
        try String(contentsOf: repoRoot.appending(path: "App/Views/\(file)"), encoding: .utf8)
    }

    /// Comment-stripped source — the gate reasons about CODE, not comments
    /// (the explanatory comment at the frame line must never satisfy the
    /// gate).
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The source slice between two anchor strings (the first occurrence of
    /// each) — the ErrorTextSelectionTests slicing discipline.
    private static func region(from startAnchor: String, to endAnchor: String, in source: String) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    /// THE reported case: the revision list's frame must carry a minHeight
    /// floor — a max-only frame on a ScrollView (no intrinsic content size)
    /// collapses the popover's ideal height to ~zero (the squat-popover
    /// bug); the floor pins the first listings readable in full.
    @Test func revisionListFrameCarriesAMinHeightFloor() throws {
        let source = try Self.viewSource("HistoryPopover.swift")
        // The list slice: from the revisionList property to the Load-More
        // pagination footer that follows it.
        let list = Self.code(String(try Self.region(
            from: "private var revisionList",
            to: "Load More",
            in: source
        )))
        #expect(list.contains("minHeight:"),
                "the revision-list frame must carry a minHeight floor — a max-only frame collapses the popover's ideal height (the squat-popover bug)")
        // The cap is the other half of the contract and must SURVIVE the
        // fix: long lists must not eat the screen.
        #expect(list.contains("maxHeight:"),
                "the revision-list frame must keep its maxHeight cap — long lists must not eat the screen")
    }
}
