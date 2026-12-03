import Testing
import Foundation
import CoreGraphics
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
}
