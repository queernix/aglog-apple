import Testing
import Foundation
@testable import Aglog

/// M2.10 window-min + search-degradation tests (user-directed 2026-12-02).
///
/// Two portable value types carry the behavior; the macOS wiring stays in
/// the view layer:
/// - `GraphToolbarMetrics` — the window minimum width and the collapse
///   threshold, both DERIVED from the toolbar's intrinsic content (never a
///   magic number that can drift from the toolbar's real content).
/// - `ToolbarSearchPresentation` — the collapse state machine: below the
///   feasible toolbar width the field collapses into a magnifier button
///   that expands it back (restoring focus); the search TEXT lives in the
///   model and is never touched by the presentation, so expand always
///   restores text AND focus. The field must never silently VANISH (the
///   reported bug: the fixed-width field was dropped by the toolbar layout
///   once it stopped fitting).
@Suite("Toolbar search presentation (min width + collapse-to-button degradation)")
struct ToolbarSearchPresentationTests {

    // MARK: - Derivation (the window minimum + collapse threshold)

    @Test("feasible width sums the toolbar's real intrinsic content")
    func feasibleWidthDerivation() {
        // Four flexible items (type filter, group-by, recenter,
        // toggle-inspector) at their fallback estimate, each in its slot.
        let flexible = [CGFloat](repeating: GraphToolbarMetrics.flexibleItemFallbackWidth,
                                 count: GraphToolbarMetrics.flexibleItemCount)
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: flexible)

        let expected = GraphToolbarMetrics.timeWindowPickerWidth
            + flexible.reduce(0, +)
            + CGFloat(flexible.count) * GraphToolbarMetrics.itemSlotPadding
            + GraphToolbarMetrics.searchFieldWidth
            + 2 * GraphToolbarMetrics.fixedSpacerWidth
            + GraphToolbarMetrics.sectionEdgePadding
        #expect(feasible == expected,
                "feasible = picker + items+slots + field + two spacers + padding")
    }

    @Test("measured item widths tighten the threshold (the estimate is only the floor)")
    func measuredWidthsBeatTheEstimate() {
        let estimate = GraphToolbarMetrics.feasibleToolbarWidth(
            itemWidths: [CGFloat](repeating: GraphToolbarMetrics.flexibleItemFallbackWidth,
                                   count: GraphToolbarMetrics.flexibleItemCount)
        )
        let measured = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [40, 44, 52, 48])
        #expect(measured < estimate,
                "runtime-measured items must lower the threshold below the estimate")
    }

    @Test("window minimum covers the sidebar + the feasible toolbar")
    func windowMinimumCoversFeasibleToolbar() {
        let fallback = GraphToolbarMetrics.feasibleToolbarWidth(
            itemWidths: [CGFloat](repeating: GraphToolbarMetrics.flexibleItemFallbackWidth,
                                  count: GraphToolbarMetrics.flexibleItemCount)
        )
        // The window minimum must fit the toolbar's intrinsic content at the
        // smallest useful layout: sidebar budget + feasible toolbar + margin.
        #expect(GraphToolbarMetrics.minimumWindowWidth
                == GraphToolbarMetrics.sidebarWidthBudget + fallback + GraphToolbarMetrics.minimumMargin)
        // Sanity: the minimum is a USEFUL window, not a sliver.
        #expect(GraphToolbarMetrics.minimumWindowWidth >= 1000)
        #expect(GraphToolbarMetrics.minimumWindowWidth <= 1280)
    }

    // MARK: - The collapse state machine

    @Test("a wide toolbar never collapses; narrowing collapses; widening restores")
    func widthDrivesCollapseAndRestore() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [40, 44, 52, 48])

        presentation.update(availableWidth: feasible + 200, feasibleWidth: feasible, fieldActive: false)
        #expect(!presentation.isCollapsed, "plenty of room — the field shows")

        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        #expect(presentation.isCollapsed,
                "below the feasible width the field collapses — never vanishes")

        presentation.update(availableWidth: feasible, feasibleWidth: feasible, fieldActive: false)
        #expect(!presentation.isCollapsed, "exactly feasible fits; widening restores the field")
    }

    @Test("expand restores the field and requests focus exactly once")
    func expandRestoresFieldAndRequestsFocus() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [])

        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        #expect(presentation.isCollapsed)

        presentation.expandRequested()
        #expect(!presentation.isCollapsed, "the magnifier button expands the field back")
        #expect(presentation.focusRequested, "expanding must request focus (keyboard-ready)")

        presentation.focusConsumed()
        #expect(!presentation.focusRequested, "the focus request is one-shot")
    }

    @Test("a manual expand survives narrow widths while the search is active")
    func manualExpandSurvivesNarrowWidthWhileActive() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [])

        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        presentation.expandRequested()
        presentation.focusConsumed()

        // Still narrow, but the user is mid-search (focused / has text): the
        // field must NOT fold back under them on the next layout pass.
        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: true)
        #expect(!presentation.isCollapsed, "an active search stays expanded at narrow widths")
    }

    @Test("it folds back once the search is done at a narrow width")
    func foldsBackWhenDoneSearching() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [])

        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        presentation.expandRequested()
        presentation.focusConsumed()

        // The user blurred and cleared the text at a still-narrow width: the
        // degradation returns (the field folds back into the button).
        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        #expect(presentation.isCollapsed, "an inactive search at a narrow width folds back")
    }

    @Test("returning to a feasible width clears the manual expand")
    func wideningClearsManualExpand() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [])

        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        presentation.expandRequested()
        presentation.focusConsumed()

        presentation.update(availableWidth: feasible + 300, feasibleWidth: feasible, fieldActive: true)
        #expect(!presentation.isCollapsed)
        // And the sticky manual expand is gone: a later narrow pass collapses
        // again rather than trusting a stale user intent.
        presentation.update(availableWidth: feasible - 1, feasibleWidth: feasible, fieldActive: false)
        #expect(presentation.isCollapsed)
    }

    @Test("unknown width (nil canvas) is not treated as narrow")
    func unknownWidthKeepsCurrentState() {
        var presentation = ToolbarSearchPresentation()
        let feasible = GraphToolbarMetrics.feasibleToolbarWidth(itemWidths: [])
        presentation.update(availableWidth: feasible + 100, feasibleWidth: feasible, fieldActive: false)
        #expect(!presentation.isCollapsed)

        // The view passes nil until the first geometry pass — the
        // presentation must not collapse from "no data yet".
        presentation.update(availableWidth: nil, feasibleWidth: feasible, fieldActive: false)
        #expect(!presentation.isCollapsed, "no geometry yet is not a narrow toolbar")
    }
}
