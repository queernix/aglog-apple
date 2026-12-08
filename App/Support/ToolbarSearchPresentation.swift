import Foundation
import CoreGraphics

/// M2.10 window-min + search-degradation metrics (user-directed 2026-12-02).
///
/// Everything is DERIVED from the toolbar's intrinsic content so the numbers
/// cannot silently drift from what the toolbar actually holds:
/// - The WINDOW MINIMUM WIDTH (enforced via `.frame(minWidth:)` on the
///   content root + `.windowResizability(.contentMinSize)` — the documented
///   WindowResizability strategy where "a minimum size matches the minimum
///   size of the window's content") fits the sidebar budget + every toolbar
///   item at its intrinsic width: "the toolbar's intrinsic content at the
///   smallest useful layout", per the user's directive.
/// - The COLLAPSE THRESHOLD (`feasibleToolbarWidth`) is the toolbar width at
///   which the expanded search field just fits. Below it, the field
///   degrades to a magnifier button (`ToolbarSearchPresentation`) — the
///   user's chosen degradation, BEFORE the toolbar would drop the
///   fixed-width item entirely (the "field silently vanishes" bug). The
///   HIG's system-managed overflow menu ("The system automatically adds an
///   overflow menu in macOS when items no longer fit. Don't add an
///   overflow menu manually") stays the last resort for whatever remains.
///
/// The flexible items (type filter, group-by, recenter, toggle-inspector)
/// are MEASURED at runtime where possible (GraphView's
/// `measuredToolbarItemWidths`); `flexibleItemFallbackWidth` is the
/// pre-measurement floor — a generous icon+text estimate, so an unmeasured
/// toolbar collapses early (safe) rather than late (the drop the user
/// reported).
enum GraphToolbarMetrics {
    /// The search field's pinned width (M2.8: `.frame(width:)` pins
    /// ideal+min+max — a TextField is width-greedy without it).
    static let searchFieldWidth: CGFloat = 170
    /// The time-window segmented picker's pinned width.
    static let timeWindowPickerWidth: CGFloat = 232
    /// Per-item Liquid Glass capsule padding (a measured content width
    /// excludes its slot's padding — this converts content width to slot
    /// width; deliberately generous so the threshold errs narrow).
    static let itemSlotPadding: CGFloat = 24
    /// One `ToolbarSpacer(.fixed)` capsule split's width. The 2026-12-08
    /// layout has TWO: upstream of search (M2.9) and between search and the
    /// trailing inspector toggle.
    static let fixedSpacerWidth: CGFloat = 16
    /// Capsule edge padding + inter-item spacing across the section.
    static let sectionEdgePadding: CGFloat = 42

    /// Fallback intrinsic content width for one flexible toolbar item
    /// (icon + visible label — the macOS rendering; never a slimmer
    /// icon-only guess that could let the field drop before collapsing).
    static let flexibleItemFallbackWidth: CGFloat = 100
    /// The flexible items the fallback estimate covers.
    static let flexibleItemCount = 4

    /// The toolbar width at which the expanded search field just fits:
    /// picker + every flexible item (content + slot padding) + field +
    /// TWO fixed spacers (recenter→search and search→toggle, 2026-12-08) +
    /// section padding. Unmeasured items use the fallback estimate, so the
    /// value only ever errs WIDE (collapse early, safe).
    static func feasibleToolbarWidth(itemWidths: [CGFloat]) -> CGFloat {
        let measured = itemWidths.reduce(0, +) + CGFloat(itemWidths.count) * itemSlotPadding
        let unmeasured = CGFloat(max(flexibleItemCount - itemWidths.count, 0))
            * (flexibleItemFallbackWidth + itemSlotPadding)
        return timeWindowPickerWidth + measured + unmeasured
            + searchFieldWidth + 2 * fixedSpacerWidth + sectionEdgePadding
    }

    /// The sidebar's width budget in the minimum-window derivation (its
    /// default NavigationSplitView width; the content-root min frame is
    /// what enforces the total).
    static let sidebarWidthBudget: CGFloat = 180
    /// Safety margin over the analytic minimum.
    static let minimumMargin: CGFloat = 20

    /// The window's minimum width: the toolbar's intrinsic content at the
    /// smallest useful layout (sidebar + feasible toolbar + margin).
    static var minimumWindowWidth: CGFloat {
        sidebarWidthBudget
            + feasibleToolbarWidth(itemWidths: .init(
                repeating: flexibleItemFallbackWidth,
                count: flexibleItemCount
            ))
            + minimumMargin
    }
}

/// The toolbar search field's presentation state machine (M2.10,
/// user-directed: "below the feasible toolbar width, the search field
/// collapses into a magnifier-button that expands it back — it must never
/// silently VANISH").
///
/// Pure value type (the macOS wiring stays in GraphView): the view feeds it
/// the toolbar's available width, the feasible width (derived from
/// `GraphToolbarMetrics` with the items' measured widths), and whether the
/// search is ACTIVE (focused or holding text); it decides collapsed vs
/// expanded.
///
/// - Width below feasible → collapsed (the magnifier button).
/// - Width back at/above feasible → expanded again (automatic restore).
/// - `expandRequested()` (the button) → expanded + `focusRequested` (the
///   view focuses the field, then consumes the request — one-shot). The
///   search TEXT lives in the model and is never touched here, so expanding
///   always restores text AND focus.
/// - A manual expand is STICKY while the search is active (the field never
///   folds back under a focused/held search on a layout pass) and folds
///   back once the search is done (blurred + cleared) at a narrow width.
/// - `nil` width (no geometry yet) keeps the current state — "no data" is
///   not "narrow".
struct ToolbarSearchPresentation: Equatable {
    /// Whether the toolbar renders the magnifier button instead of the
    /// field. Both carry the `toolbar.search` identifier — the search
    /// affordance exists at EVERY width (the XCUI gates query it cold).
    private(set) var isCollapsed = false
    /// One-shot focus request for the view to consume after expanding.
    private(set) var focusRequested = false
    /// Width-driven half of the collapsed state.
    private var autoCollapsed = false
    /// The user's manual expand (sticky while the search is active).
    private var userExpanded = false

    /// Re-evaluate for a new layout pass. `fieldActive` = the field is
    /// focused or holds text; `nil` width keeps the current state.
    mutating func update(availableWidth: CGFloat?, feasibleWidth: CGFloat, fieldActive: Bool) {
        guard let width = availableWidth else { return }
        if width >= feasibleWidth {
            // Room again: the field returns on its own, and any manual
            // expand is spent (a later narrow pass collapses afresh).
            autoCollapsed = false
            userExpanded = false
        } else {
            autoCollapsed = true
            if !fieldActive {
                // Done searching at a narrow width: fold back into the button.
                userExpanded = false
            }
        }
        isCollapsed = autoCollapsed && !userExpanded
    }

    /// The magnifier button's action: expand the field and request focus.
    mutating func expandRequested() {
        userExpanded = true
        isCollapsed = false
        focusRequested = true
    }

    /// The view focused the field — the request is spent.
    mutating func focusConsumed() {
        focusRequested = false
    }
}
