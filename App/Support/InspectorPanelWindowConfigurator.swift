#if canImport(AppKit)
import AppKit
import SwiftUI

/// The surgical AppKit touches on the Tier-3 inspector's native
/// `UtilityWindow` scene (USER-DIRECTED 2026-12-03 API lead: "If any of
/// the six behaviors is NOT covered by UtilityWindow's native semantics,
/// configure the remainder surgically on top").
///
/// Of the six panel behaviors, five come from the scene's documented
/// defaults (see AglogApp's UtilityWindow declaration for the citations):
/// `.floating` level, standard (non-HUD) chrome, no Window-menu
/// document-list entry, key only when explicitly needed, and not
/// HIDING when the app deactivates (the one deliberate deviation,
/// USER-DIRECTED: the user studies the inspector while switching apps).
///
/// The sixth and seventh are RETEST-2026-12-03 findings, both verified
/// against the RUNNING scene (probe evidence, macOS 26.7.3):
///
/// 1. CLOSE-ONLY STOPLIGHTS. The scene's "not minimizable by default"
///    (UtilityWindow docs) means the minimize button is PRESENT BUT
///    DISABLED, not absent — the backing `AppKitPanel` (an NSPanel
///    subclass; the concrete class name is in the `panel_config` trace
///    line) materializes all three titlebar buttons and greys out the
///    miniaturize one (`styleMask` already LACKS `.miniaturizable`, yet
///    `standardWindowButton(.miniaturizeButton)` is non-nil and merely
///    `isEnabled == false` — and the zoom button is fully enabled
///    because the window is `.resizable`). USER-DIRECTED: the panel
///    must be CLOSE-ONLY — no minimize, no zoom, both gone entirely.
///    Style-mask bits alone CANNOT remove already-materialized buttons
///    (and clearing `.resizable` would break the required
///    still-user-resizable behavior), so the documented removal
///    mechanism is `NSWindow.standardWindowButton(_:)` — "Returns the
///    window button of a given window button kind in the window's view
///    hierarchy" — followed by hiding the returned views
///    (`isHidden = true`). Applied by `InspectorPanelStoplights`.
///
/// 2. THE CONTENT-FIT HEIGHT, CORRECTED FROM REAL LAYOUT. The scene's
///    `defaultWindowPlacement` measures `content.sizeThatFits` BEFORE
///    the window is visible — on a FRESH panel open (no prior docked
///    inspection) the panel's own `.task` fetch is still in flight, so
///    the measurement sees the transient `ContentUnavailableView` /
///    `ProgressView`, not the populated Form (probe-verified: with the
///    Form already populated the same `sizeThatFits` call measures the
///    FULL form height — ~1035pt for a 20-row mirror at width 340 — so
///    the scroll container itself is NOT the trap on this OS; the trap
///    is WHAT is mounted when the placement measures). The placement
///    math stays as the first-line default, and this configurator adds
///    the deterministic corrector: once the populated Form has actually
///    LAID OUT, the true content height is read from the Form's own
///    scroll-view document view (the ground truth, immune to
///    measurement traps, OS version differences, and saved-state
///    restoration overriding the placement) and the window is grown —
///    GROW-ONLY, never fighting a placement or a user that already
///    made the window big enough — to fit ALL sections, through the
///    SAME extracted clamp (`InspectorPanel.appliedHeight`: floor 320,
///    cap the screen's visible frame).
///
/// Both touches are EVIDENCE, not just wiring: the `panel_config` trace
/// line carries the runtime window traits (the concrete class, the
/// panel style-mask bits, the level, `hidesOnDeactivate` before/after,
/// and the stoplight button states before the override — the exact
/// evidence the user's retest was based on), and the content-fit lands
/// in a `panel_fit` line with the before/natural/applied/cap geometry:
///   grep 'ev=panel_config' ~/Library/Logs/aglog-trace.log | tail
///   grep 'ev=panel_fit'    ~/Library/Logs/aglog-trace.log | tail
struct InspectorPanelWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        InspectorPanelWindowConfigProbe()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The close-only stoplight policy for the inspector panel — extracted
/// so the unit suite can pin it against a REAL AppKit panel (the exact
/// mechanism the app runs, not a re-implementation).
enum InspectorPanelStoplights {
    /// The token the `panel_config` trace line carries once applied.
    static let traceToken = "close-only"

    /// Removes the miniaturize and zoom standard buttons from a window's
    /// titlebar (the documented removal mechanism: fetch the button
    /// views via `NSWindow.standardWindowButton(_:)` and hide them —
    /// the close button is left untouched). Idempotent. MainActor: the
    /// standard buttons are AppKit UI (both callers — the window probe
    /// and the unit test — are main-actor already).
    @MainActor
    @discardableResult
    static func makeCloseOnly(_ window: NSWindow) -> String {
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        return traceToken
    }
}

/// The zero-size probe view that applies the panel configuration as soon
/// as SwiftUI mounts it in the utility window's content hierarchy.
private final class InspectorPanelWindowConfigProbe: NSView {
    /// The window instance this probe has already configured (the
    /// application is idempotent — viewDidMoveToWindow re-fires on
    /// hierarchy moves, and a re-mounted probe in the SAME window must
    /// not duplicate the evidence line; a NEW window instance — state
    /// restoration creating a fresh panel — configures again, once).
    private var configuredWindowID: ObjectIdentifier?

    /// The window instance this probe has already content-fitted (the
    /// fit is a DEFAULT-OPENING correction — once per window instance,
    /// never fighting a user who is already happy with the height).
    private var fittedWindowID: ObjectIdentifier?

    /// How long after mount the content-fit keeps watching for the
    /// populated Form (a fresh panel open fetches its document over the
    /// network; the fit must not fire before the real content lays
    /// out). 250 ms × 120 = 30 s of cheap main-async checks.
    private static let fitPollInterval: TimeInterval = 0.25
    private static let fitPollTicks = 120

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        configureIfNeeded(window)
        scheduleContentFit()
    }

    /// Applies the close-only stoplights + the hide-on-deactivate
    /// override once per window instance, and traces the runtime state
    /// BEFORE and AFTER (the `panel_config` evidence line).
    private func configureIfNeeded(_ window: NSWindow) {
        let windowID = ObjectIdentifier(window)
        guard configuredWindowID != windowID else { return }
        configuredWindowID = windowID

        let className = String(describing: type(of: window))
        let mask = window.styleMask
        let utilityBit = mask.contains(.utilityWindow)
        let nonactivatingBit = mask.contains(.nonactivatingPanel)
        let level = window.level.rawValue

        // The stoplight states AS THE SCENE SHIPPED THEM — the user's
        // retest evidence, made machine-readable: the miniaturize
        // button present-but-disabled ("not minimizable by default"
        // means GREYED, not absent) and the zoom button enabled (the
        // panel is resizable).
        let miniBefore = buttonState(window.standardWindowButton(.miniaturizeButton))
        let zoomBefore = buttonState(window.standardWindowButton(.zoomButton))

        // The user-directed deviation from the scene default (see
        // InspectorPanel.hidesWhenAppDeactivates for the full rationale):
        // keep the panel on screen while OTHER apps are frontmost.
        var hidesBefore = "n/a"
        if let panel = window as? NSPanel {
            hidesBefore = "\(panel.hidesOnDeactivate)"
            panel.hidesOnDeactivate = InspectorPanel.hidesWhenAppDeactivates
        }
        let hidesAfter: String
        if let panel = window as? NSPanel {
            hidesAfter = "\(panel.hidesOnDeactivate)"
        } else {
            hidesAfter = "n/a"
        }

        // The user-directed close-only stoplights (retest finding #1):
        // both the minimize and zoom buttons gone entirely, close stays.
        let buttonsToken = InspectorPanelStoplights.makeCloseOnly(window)

        AglogTrace.event(
            "panel_config",
            "class=\(className)",
            "utility=\(utilityBit)",
            "nonactivating=\(nonactivatingBit)",
            "level=\(AglogTrace.num(CGFloat(level)))",
            "mini=\(miniBefore)",
            "zoom=\(zoomBefore)",
            "buttons=\(buttonsToken)",
            "hidesBefore=\(hidesBefore)",
            "hidesAfter=\(hidesAfter)"
        )
    }

    /// One token describing a standard window button's runtime state
    /// (the trace vocabulary for the before/after evidence).
    private func buttonState(_ button: NSButton?) -> String {
        guard let button else { return "absent" }
        if button.isHidden { return "hidden" }
        return button.isEnabled ? "visible" : "disabled"
    }

    // MARK: - Content-fit (the too-short panel, corrected from layout)

    /// Watches for the populated Form and, once it has laid out, grows
    /// the window to the form's TRUE height (once per window instance).
    private func scheduleContentFit() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fitPollInterval) {
            self.contentFitTick(remaining: Self.fitPollTicks)
        }
    }

    private func contentFitTick(remaining: Int) {
        guard let window, remaining > 0 else { return }
        guard fittedWindowID != ObjectIdentifier(window) else { return }
        if let natural = populatedDocumentHeight(in: window) {
            applyContentFit(to: window, natural: natural)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fitPollInterval) {
                self.contentFitTick(remaining: remaining - 1)
            }
        }
    }

    /// The populated Form's true rendered height: the LARGEST scroll
    /// view document in the window's content hierarchy is the grouped
    /// Form's own scroll container (the horizontal breadcrumb scroller
    /// nested inside it is a few points tall). Nil until the populated
    /// Form mounts — the empty/loading states have no vertical scroll
    /// container, so the fit waits for real content by construction.
    private func populatedDocumentHeight(in window: NSWindow) -> CGFloat? {
        guard let contentView = window.contentView else { return nil }
        var scrollViews: [NSScrollView] = []
        collectScrollViews(contentView, into: &scrollViews)
        let tallest = scrollViews
            .compactMap { $0.documentView?.frame.height }
            .max()
        guard let tallest, tallest > 0 else { return nil }
        return tallest
    }

    private func collectScrollViews(_ view: NSView, into out: inout [NSScrollView]) {
        if let scroll = view as? NSScrollView { out.append(scroll) }
        for sub in view.subviews { collectScrollViews(sub, into: &out) }
    }

    /// Grows the window (GROW-ONLY) so the full document height is
    /// visible, through the same extracted clamp as the placement
    /// (floor at the content's minHeight, cap at the screen's visible
    /// frame), then traces the geometry in the `panel_fit` line.
    private func applyContentFit(to window: NSWindow, natural: CGFloat) {
        // Once is enough — mark before any early exit so a panel whose
        // window has no screen (headless/test environments) or whose
        // content already fits simply keeps its current height.
        fittedWindowID = ObjectIdentifier(window)
        guard !window.inLiveResize else { return }
        guard let screen = window.screen else { return }

        let visible = screen.visibleFrame
        let chrome = window.frame.height - window.contentLayoutRect.height
        let before = window.contentLayoutRect.height
        // GROW-ONLY: a window that already shows all sections (the
        // placement measured the populated Form, or the user/restored
        // state is taller) is never shrunk — the fit is the too-short
        // panel's corrector, not a size dictator.
        guard natural > before + 1 else { return }

        let fitted = InspectorPanel.fittedFrame(
            current: window.frame,
            chrome: chrome,
            natural: natural,
            visible: visible
        )
        guard fitted.height > window.frame.height + 1 else { return }
        window.setFrame(fitted, display: true, animate: false)

        AglogTrace.event(
            "panel_fit",
            "before=\(AglogTrace.num(before))",
            "natural=\(AglogTrace.num(natural))",
            "applied=\(AglogTrace.num(fitted.height - chrome))",
            "cap=\(AglogTrace.num(visible.height))",
            "w=\(AglogTrace.num(window.frame.width))"
        )
    }
}
#endif
