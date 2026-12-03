import Testing
import Foundation
import CoreGraphics
#if canImport(AppKit)
import AppKit
#endif
@testable import Aglog

/// USER-DIRECTED 2026-12-03 ("ensure that the inspector is either a proper
/// `Panel` or `HUD Panel` — it currently appears to be a regular window with
/// all 3 stoplight controls"): the Tier-3 pop-out inspector is re-declared
/// as SwiftUI's native `UtilityWindow` scene — Apple's macOS 15+ scene type
/// whose documented defaults ARE the auxiliary-panel contract (not
/// minimizable; `.floating` level; focus only when explicitly needed; hides
/// when the app is inactive; openable with `openWindow`). This suite pins
/// the extracted configuration value type — the identity + content-fit
/// geometry the scene, the `openWindow` wiring, and the XCUI content-fit
/// gate all depend on:
///
/// - IDENTITY: the scene id every entry point opens, and the title-bar
///   noun the XCUI gate addresses the window by (HIG Panels: "Write a
///   brief title that describes the panel's purpose... For example... many
///   apps use the title 'Inspector'");
/// - CONTENT-FIT CLAMP: the exact `defaultWindowPlacement` height math
///   (floor at the content's minHeight, cap at the display's visible
///   height, degenerate-zero measurement falls back to the previous fixed
///   default) — the same math the XCUI gate re-derives from the
///   `panel_placement` trace line, pinned here at the value-type seam.
@Suite("Inspector panel configuration (UtilityWindow scene, Tier 3)")
struct InspectorPanelTests {
    // MARK: - Identity (the XCUI gate + openWindow wiring depend on these)

    @Test func sceneIdentityIsStable() {
        #expect(InspectorPanel.sceneID == "inspector-panel",
                "every entry point opens this id (View menu, context menu, quick-look escalation)")
        #expect(InspectorPanel.title == "Inspector",
                "the XCUI content-fit gate addresses app.windows[title]; HIG: panels use a short noun title")
    }

    @Test func designedColumnGeometryIsStable() {
        #expect(InspectorPanel.width == 340,
                "the designed column width (user directive: width stays 340 unless content demands otherwise)")
        #expect(InspectorPanel.minHeight == 320,
                "the height floor must equal InspectorPanelView's own minHeight")
        #expect(InspectorPanel.fallbackHeight == 520,
                "the degenerate-measurement fallback is the previous fixed default height")
    }

    /// The ONE deliberate deviation from UtilityWindow's native panel
    /// semantics (USER-DIRECTED 2026-12-03 API lead, reconciliation item
    /// (e)): the scene hides when the app deactivates by default; the
    /// user studies the inspector while switching apps, so the surgical
    /// NSPanel override keeps it on screen. Pinned here so the HIG
    /// default never silently returns.
    @Test func panelStaysVisibleWhenAppDeactivates() {
        #expect(InspectorPanel.hidesWhenAppDeactivates == false,
                "USER-DIRECTED: the panel must not hide when the app deactivates (the user studies while switching apps) — InspectorPanelWindowConfigurator applies this")
    }

    // MARK: - Content-fit clamp (the defaultWindowPlacement height math)

    @Test func inRangeNaturalHeightPassesThrough() {
        // A real document's Form measures between the floor and the cap —
        // the window opens EXACTLY tall enough (the user report: "no forced
        // scrolling on first open").
        #expect(InspectorPanel.appliedHeight(natural: 800, visibleHeight: 1200) == 800)
    }

    @Test func degenerateZeroMeasurementFallsBackToFixedDefault() {
        // The nothing-selected empty state before the first layout measures
        // 0 — the panel still opens at the previous usable default.
        #expect(InspectorPanel.appliedHeight(natural: 0, visibleHeight: 1200) == 520)
    }

    @Test func shortContentFloorsAtContentMinHeight() {
        #expect(InspectorPanel.appliedHeight(natural: 100, visibleHeight: 1200) == 320,
                "a degenerate short measurement can't collapse the window under the content's minHeight")
    }

    @Test func pathologicalDocumentCapsAtVisibleFrame() {
        // Beyond the cap the Form scrolls internally (its own scroll
        // container) — a pathological document can't oversize the window
        // past the screen's visible frame.
        #expect(InspectorPanel.appliedHeight(natural: 5000, visibleHeight: 900) == 900)
    }

    @Test func capWinsOverFloorOnTinyDisplays() {
        // The current production math (min applied LAST): a display whose
        // visible frame is under the floor gets the cap, not the floor —
        // pinned so the extraction reproduces the shipped clamp exactly.
        #expect(InspectorPanel.appliedHeight(natural: 100, visibleHeight: 240) == 240)
    }

    // MARK: - Close-only stoplights (retest finding: all three buttons shipped)

    /// USER-DIRECTED 2026-12-03 ("It should not have the maximize or
    /// minimize buttons AT ALL"): the panel is close-only. Pinned against
    /// a REAL AppKit panel constructed the way the scene constructs its
    /// backing panel — all three standard buttons materialized — because
    /// the removal mechanism is button-view-hiding, not style-mask bits
    /// (the scene's panel already lacks `.miniaturizable` yet the
    /// minimize button exists, disabled — the user's greyed-out
    /// observation).
    @MainActor
    @Test func closeOnlyPolicyHidesMiniaturizeAndZoomButtons() {
        #if canImport(AppKit)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 380),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        defer { panel.close() }

        let token = InspectorPanelStoplights.makeCloseOnly(panel)
        #expect(token == "close-only", "the panel_config trace carries buttons=close-only")

        let miniaturize = panel.standardWindowButton(.miniaturizeButton)
        #expect(miniaturize == nil || miniaturize!.isHidden,
                "the minimize button must be GONE (hidden), not greyed")
        let zoom = panel.standardWindowButton(.zoomButton)
        #expect(zoom == nil || zoom!.isHidden,
                "the maximize/zoom button must be GONE (hidden)")
        let close = panel.standardWindowButton(.closeButton)
        #expect(close?.isHidden == false,
                "the close button stays — the panel is close-ONLY, not buttonless")
        // Idempotent (the probe can re-mount in the same window).
        _ = InspectorPanelStoplights.makeCloseOnly(panel)
        #expect(panel.standardWindowButton(.zoomButton)?.isHidden ?? true)
        #endif
    }

    // MARK: - Content-fit geometry (the too-short panel, corrected from layout)

    @Test func fittedFrameGrowsTheWindowToTheFullDocumentHeight() {
        // The too-short case the user reported: a panel that opened at
        // ~320 (the placement measured the transient empty/loading state)
        // with a ~1009pt populated Form — the fit GROWS the window to
        // show ALL sections. Growing past the screen's bottom slides
        // the TOP up (never past the visible frame's top).
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 1200)
        let current = CGRect(x: 100, y: 700, width: 340, height: 300)   // top = 1000
        let fitted = InspectorPanel.fittedFrame(current: current, chrome: 28, natural: 1009, visible: visible)
        #expect(fitted.width == 340, "the fit never touches the designed width")
        #expect(fitted.height == 1037, "the full document height + chrome (1009 + 28)")
        #expect(fitted.maxY == 1037, "the top slides up to fit (bottom clamps at the visible frame)")
        #expect(fitted.minY == visible.minY, "grown exactly to the bottom of the visible frame")
    }

    @Test func fittedFramePreservesTheTopEdgeWhenGrowingKeepsItOnScreen() {
        // Growth that fits below the current top: the top edge stays
        // exactly where the system placed it (or the user left it).
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 2000)
        let current = CGRect(x: 100, y: 1100, width: 340, height: 300)   // top = 1400
        let fitted = InspectorPanel.fittedFrame(current: current, chrome: 28, natural: 1000, visible: visible)
        #expect(fitted.maxY == 1400, "top preserved")
        #expect(fitted.height == 1028)
        #expect(fitted.minY == 372)
    }

    @Test func fittedFrameCapsAtTheVisibleFrame() {
        // A pathological document can't push the window past the screen's
        // visible frame — the same cap as the placement (the cap wins
        // over chrome overflow; the window stays fully on screen).
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let current = CGRect(x: 100, y: 600, width: 340, height: 300)   // top = 900
        let fitted = InspectorPanel.fittedFrame(current: current, chrome: 28, natural: 5000, visible: visible)
        #expect(fitted.maxY == visible.maxY)
        #expect(fitted.minY == visible.minY)
        #expect(fitted.height == visible.height, "capped at the visible frame exactly")
    }

    @Test func fittedFrameFloorsAtContentMinHeight() {
        // A degenerate short measurement can't collapse the window under
        // the content's own minHeight — the same floor as the placement.
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 1200)
        let current = CGRect(x: 100, y: 500, width: 340, height: 350)   // top = 850
        let fitted = InspectorPanel.fittedFrame(current: current, chrome: 28, natural: 40, visible: visible)
        #expect(fitted.height == 348, "the fit floors at the content's minHeight (320 + 28)")
        #expect(fitted.maxY == 850, "top preserved")
    }
}
