import CoreGraphics

/// The Tier-3 pop-out inspector's panel configuration — the ONE source of
/// truth for the scene identity and content-fit geometry that three
/// consumers depend on: the `UtilityWindow` scene declaration (AglogApp),
/// the `openWindow` wiring every entry point escalates through
/// (ContentView), and the XCUI content-fit gate (which re-derives the
/// clamp from the `panel_placement` trace line and addresses the window
/// by its title).
///
/// USER-DIRECTED 2026-12-03: the pop-out is a proper auxiliary PANEL, not
/// a document window — declared as SwiftUI's native `UtilityWindow`
/// scene (macOS 15+; "sometimes referred to as tool palettes or inspector
/// windows" — Apple's own words for this scene type), whose documented
/// defaults are the panel contract the HIG prescribes:
/// not minimizable, `.floating` level, key only when explicitly needed,
/// hidden while the app is inactive. The value type below carries only
/// what the platform does NOT derive for us: the identity and the
/// content-fit clamp.
enum InspectorPanel {
    /// The scene id every entry point opens — View menu, node context
    /// menu, quick-look escalation — via `openWindow(id:)` (which
    /// focuses an existing panel instead of stacking duplicates).
    static let sceneID = "inspector-panel"

    /// The panel's title-bar noun. HIG Panels: "Write a brief title that
    /// describes the panel's purpose... using a noun — for example...
    /// many apps use the title 'Inspector.'" The XCUI content-fit gate
    /// addresses the window by this exact title.
    static let title = "Inspector"

    /// The designed column width — the inspector is a narrow-column
    /// surface (the docked column is 270 wide); its rows wrap and
    /// truncate at the column width, so the width stays by design
    /// (user directive: width stays unless content demands otherwise).
    static let width: CGFloat = 340

    /// The height FLOOR — `InspectorPanelView`'s own `minHeight`: a
    /// degenerate short measurement can't collapse the window under
    /// the content's own minimum.
    static let minHeight: CGFloat = 320

    /// The degenerate-measurement FALLBACK — the previous fixed default
    /// height, used when `sizeThatFits` measures 0 (e.g. the
    /// nothing-selected empty state before the first layout).
    static let fallbackHeight: CGFloat = 520

    /// USER-DIRECTED 2026-12-03 (API lead): the panel must stay visible
    /// while OTHER apps are frontmost — the user studies the inspector
    /// while switching apps. This is the ONE panel behavior where the
    /// user's workflow overrides the platform default: `UtilityWindow`'s
    /// documented behavior is "They hide when the window is no longer
    /// active" (and the HIG Panels page prescribes "When your app is
    /// inactive, hide all of its panels"), so the scene's backing NSPanel
    /// ships with `hidesOnDeactivate == true` — the surgical AppKit touch
    /// in `InspectorPanelWindowConfigurator` flips it, ONCE, on window
    /// open, and traces the before/after (the `panel_config` evidence
    /// line). Pinned by test so the deviation from the HIG default stays
    /// a DELIBERATE, documented decision.
    static let hidesWhenAppDeactivates = false

    /// The content-fit height clamp — the EXACT math of the scene's
    /// `defaultWindowPlacement` closure, extracted so the XCUI gate's
    /// re-derivation (`applied == clamp(natural, 320, visible)`) is
    /// pinned at the value-type seam:
    /// a zero measurement falls back to the fixed default, the result
    /// floors at the content's own minHeight, and caps at the display's
    /// visible-frame height (the cap applied LAST: a display shorter
    /// than the floor gets the cap, not the floor — the shipped
    /// behavior, pinned by test).
    static func appliedHeight(natural: CGFloat, visibleHeight: CGFloat) -> CGFloat {
        min(max(natural > 0 ? natural : fallbackHeight, minHeight), visibleHeight)
    }

    /// The post-layout content-fit geometry — the frame the panel window
    /// is GROWN to once its populated Form has actually laid out (the
    /// `InspectorPanelWindowConfigurator` corrector for the retest
    /// finding "still opens too short"; see there for why the scene's
    /// `defaultWindowPlacement` measurement alone can't guarantee it).
    /// Pure geometry, pinned by test:
    ///   • the content height is the SAME clamp as the placement
    ///     (`appliedHeight`: floor `minHeight`, cap the visible frame);
    ///   • the TOP EDGE is preserved when growing keeps the window
    ///     fully on screen, and otherwise the top slides up (never
    ///     past the visible frame's top) so the full height fits;
    ///   • the bottom edge never leaves the visible frame.
    static func fittedFrame(current: CGRect, chrome: CGFloat, natural: CGFloat, visible: CGRect) -> CGRect {
        let desiredHeight = appliedHeight(natural: natural, visibleHeight: visible.height) + chrome
        var top = min(current.maxY, visible.maxY)
        if top - desiredHeight < visible.minY {
            // Keeping the current top would push the bottom off screen —
            // slide the top up instead (capped at the visible frame's top).
            top = min(visible.minY + desiredHeight, visible.maxY)
        }
        let bottom = max(top - desiredHeight, visible.minY)
        return CGRect(x: current.minX, y: bottom, width: current.width, height: top - bottom)
    }
}
