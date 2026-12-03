import Testing
import Foundation
@testable import Aglog

/// 2026-12-03 user report (reported twice — the standing follow-up): error
/// messages are NOT copyable. The live incident: the graph-load failure
/// state rendered "Couldn't load the graph" + a multi-line technical detail
/// (a DecodingError) + "Check that `aglog serve` is running, then retry." +
/// Retry — NONE of it selectable, so filing a bug meant screenshot-and-retype
/// (the agent had to OCR the screen). The rule this suite gates: EVERY
/// banner/error/notice surface's user-facing copy is selectable — verbatim
/// detail strings ride the shared `CopyableMessageText` (selectable text +
/// Copy context-menu action; payload = the full verbatim message), and
/// state views carry `.textSelection(.enabled)` so titles and fixed
/// guidance copy select too.
///
/// Testability note (honest): `.textSelection` is a view-layer modifier —
/// this package has NO view-inspection dependency (no ViewInspector), so
/// the modifier cannot be asserted by evaluating a rendered hierarchy
/// headlessly. The gates below therefore follow the repo's two established
/// patterns: (1) HEADLESS PAYLOAD assertions (`copyPayload`, the
/// BannerCopyTests discipline) for the copy affordance's data, and
/// (2) SOURCE-STRUCTURE pins (`#filePath`-anchored file reads, the
/// NodeTypeColorTests asset-pinning discipline) for the modifier wiring.
@MainActor
@Suite("Copyable error text on every banner/error surface (2026-12-03 report)")
struct ErrorTextSelectionTests {
    /// The live incident's message shape: a MULTI-LINE technical detail (a
    /// DecodingError dump) — exactly the text the user had to screenshot and
    /// retype by hand. The payload must carry EVERY line, newlines included.
    private static let multiLineDecodeError = """
        Swift.DecodingError.keyDecodingFailed(
          codingPath: [nodes, Index(12), meta],
          debugDescription: "the server's reply did not match the client's graph schema"
        )
        """

    // MARK: - Headless payload (the BannerCopyTests discipline)

    /// The reported surface itself: the graph error state's copy affordance
    /// must land the WHOLE multi-line detail on the pasteboard — the same
    /// contract `LibraryErrorState` and `StateBanner` already carry.
    @Test func graphErrorStateCopyPayloadCarriesTheWholeMultiLineDetail() {
        let state = GraphErrorState(message: Self.multiLineDecodeError) {}
        #expect(state.copyPayload == Self.multiLineDecodeError,
                "the copy payload must be the full multi-line message, not a summary")
        #expect(state.copyPayload.contains("DecodingError"),
                "the technical detail must survive into the payload")
        #expect(state.copyPayload.contains("\n"),
                "multi-line technical text must keep its lines — the incident was a multi-line DecodingError")
    }

    // MARK: - Source-structure gates (#filePath discipline)

    /// Repo-root lookup mirrors `NodeTypeColorTests`' `#filePath` convention.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root

    private static func viewSource(_ file: String) throws -> String {
        try String(contentsOf: repoRoot.appending(path: "App/Views/\(file)"), encoding: .utf8)
    }

    /// Comment-stripped source — the gates reason about CODE, not doc-comment
    /// mentions (a `/// …textSelection…` note must never satisfy a gate).
    private static func code(_ source: String) -> String {
        source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The struct's source slice: from `struct <name>` to the next top-level
    /// `struct` declaration (or end of file).
    private static func structBody(_ name: String, in source: String) throws -> Substring {
        let start = try #require(source.range(of: "struct \(name)")).lowerBound
        let rest = source[start...]
        let next = rest.range(of: "\nstruct ", range: rest.index(after: rest.startIndex)..<rest.endIndex)
        return source[start..<(next?.lowerBound ?? rest.endIndex)]
    }

    /// The source slice between two anchor strings (the first occurrence of
    /// each) — for views whose surfaces are not separate structs.
    private static func region(from startAnchor: String, to endAnchor: String, in source: String) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    /// THE reported case: the graph error state's DETAIL text (the verbatim
    /// multi-line message) rides the shared selectable component, and the
    /// state carries `.textSelection(.enabled)` so the title and the
    /// "Check that `aglog serve`…" hint copy too — the user's report named
    /// the whole block un-copyable.
    @Test func graphErrorStateDetailRidesTheSharedSelectableComponent() throws {
        let body = try Self.structBody("GraphErrorState", in: try Self.viewSource("GraphView.swift"))
        #expect(body.contains("CopyableMessageText(text: message)"),
                "the verbatim detail must ride CopyableMessageText — bare Text(message) is what the user reported")
        #expect(body.contains(".textSelection(.enabled)"),
                "the state must be selectable (title + hint copy), not just the detail")
    }

    /// The graph's empty-state matrix: the first-run and all-filtered-out
    /// states carry selectable copy (the survey's "empty states" class).
    @Test func graphEmptyStateMatrixCopyIsSelectable() throws {
        let source = try Self.viewSource("GraphView.swift")
        for name in ["GraphEmptyState", "GraphAllFilteredOutState"] {
            let body = try Self.structBody(name, in: source)
            #expect(body.contains(".textSelection(.enabled)"),
                    "\(name) state copy must be selectable")
        }
    }

    /// The shared full-screen error state: its description already rides
    /// `CopyableMessageText`; the state-level selection must carry the TITLE
    /// ("Couldn't load timeline"…) too — the report named titles as well.
    @Test func libraryErrorStateTitleCopyIsSelectableToo() throws {
        let body = try Self.structBody("LibraryErrorState", in: try Self.viewSource("EmptyErrorStates.swift"))
        #expect(body.contains(".textSelection(.enabled)"),
                "the LibraryErrorState title must select (its description already rides CopyableMessageText)")
    }

    /// The inspector's two error surfaces: the full-screen `.failed` state's
    /// detail, and the overlay failure banner that rides populated content —
    /// both render the verbatim upstream message, so both ride the shared
    /// selectable component ("inspector error rows" from the survey).
    @Test func inspectorFailedStateAndOverlayBannerRideTheSelectableComponent() throws {
        let source = try Self.viewSource("InspectorView.swift")
        let failedState = try Self.region(from: "case .failed:", to: ".task(id: rootID)", in: source)
        #expect(failedState.contains("CopyableMessageText(text: message)"),
                "the inspector .failed state's verbatim message must ride CopyableMessageText")
        let overlay = try Self.region(from: "private func failureBanner", to: "private func byteCount", in: source)
        #expect(overlay.contains("CopyableMessageText(text: message)"),
                "the inspector overlay failure banner's verbatim message must ride CopyableMessageText")
    }

    /// The M1 connection surface renders two verbatim error lines
    /// (`lastError`, `graphFetchError`); both must ride the selectable
    /// component — verbatim error text never renders bare.
    @Test func connectionViewErrorLinesRideTheSelectableComponent() throws {
        let code = Self.code(try Self.viewSource("ConnectionView.swift"))
        let selectableErrorLines = code.components(separatedBy: "CopyableMessageText(text: error)").count - 1
        #expect(selectableErrorLines == 2,
                "both verbatim error lines (status + graph summary) must ride CopyableMessageText, found \(selectableErrorLines)")
    }

    /// The Settings token-store warning (a verbatim Keychain failure string,
    /// OSStatus included) is selectable — settings warnings are bug-report
    /// material too.
    @Test func settingsTokenStoreWarningIsSelectable() throws {
        let code = Self.code(try Self.viewSource("SettingsView.swift"))
        #expect(code.contains("CopyableMessageText(text: warning)"),
                "the token-store warning must ride CopyableMessageText (selectable + Copy)")
    }

    /// The Quick Look popover's summary-failure notice ("popover notices"
    /// from the survey): the failure caption must be selectable.
    @Test func quickLookSummaryFailureNoticeIsSelectable() throws {
        let source = try Self.viewSource("QuickLookPopover.swift")
        let notice = try Self.region(from: "quickLookLoadFailed", to: "else if let document", in: source)
        #expect(Self.code(String(notice)).contains(".textSelection(.enabled)"),
                "the Quick Look summary-failure notice must be selectable")
    }

    /// The history popover's pinned-mode header notice: condensed but
    /// selectable (the full pinned text also rides the copyable app-level
    /// StateBanner).
    @Test func historyPinnedHeaderNoticeIsSelectable() throws {
        let source = try Self.viewSource("HistoryPopover.swift")
        let header = try Self.region(from: "private var pinnedHeader", to: "MARK: State matrix", in: source)
        #expect(Self.code(String(header)).contains(".textSelection(.enabled)"),
                "the history pinned-header notice must be selectable")
    }

    /// THE class-level invariant (the gate that would have caught this
    /// report at review time): no view renders a verbatim error string
    /// (`message` / `error` / `warning`) through a bare `Text` — verbatim
    /// error text always rides the shared selectable component.
    @Test func noViewRendersABareVerbatimErrorString() throws {
        let viewsDirectory = Self.repoRoot.appending(path: "App/Views", directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: viewsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty, "the App/Views directory must be where it was at authoring time")
        for file in files {
            let code = Self.code(try String(contentsOf: file, encoding: .utf8))
            for bare in ["Text(message)", "Text(error)", "Text(warning)"] {
                #expect(!code.contains(bare),
                        "\(file.lastPathComponent) renders verbatim error text via bare \(bare) — it must ride CopyableMessageText (selectable + Copy)")
            }
        }
    }

    /// The state-matrix floor (the survey's "empty states" sweep): every
    /// file that renders state views carries at least as many selectable
    /// constructions as it renders `ContentUnavailableView`s — the floor
    /// GraphView failed (3 state views, 0 selectable) the day of the report.
    @Test func stateMatrixFilesCarrySelectionOnEveryStateView() throws {
        let files = [
            "GraphView.swift", "EmptyErrorStates.swift", "KnowledgeView.swift",
            "TimelineView.swift", "HistoryPopover.swift", "InspectorView.swift",
            "ContentView.swift",
        ]
        for file in files {
            let code = Self.code(try Self.viewSource(file))
            let stateViews = code.components(separatedBy: "ContentUnavailableView").count - 1
            let selectable = code.components(separatedBy: ".textSelection(.enabled)").count - 1
            #expect(selectable >= stateViews,
                    "\(file): \(stateViews) state views but only \(selectable) selectable constructions — every state view's copy must select")
        }
    }
}
