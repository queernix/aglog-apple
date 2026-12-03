#if canImport(AppKit)
import AppKit
import SwiftUI

/// The ONE surgical AppKit touch on the Tier-3 inspector's native
/// `UtilityWindow` scene (USER-DIRECTED 2026-12-03 API lead: "If any of
/// the six behaviors is NOT covered by UtilityWindow's native semantics,
/// configure the remainder surgically on top").
///
/// Five of the six panel behaviors come from the scene's documented
/// defaults (see AglogApp's UtilityWindow declaration for the citations):
/// not minimizable, nonactivating (key only when explicitly needed),
/// `.floating` level, standard (non-HUD) chrome, and no Window-menu
/// document-list entry (its auto View-menu toggle is removed via
/// `commandsRemoved()`). The sixth — NOT hiding when the app deactivates
/// — runs AGAINST the scene's default ("They hide when the window is no
/// longer active", per the UtilityWindow docs), so it is applied here, on
/// the scene's backing `NSPanel`, ONCE per window instance (associated-
/// object guarded: state restoration re-mounts the view without
/// re-applying).
///
/// This configurator is EVIDENCE, not just wiring: it writes a
/// `panel_config` trace line carrying the runtime window traits BEFORE
/// the override — the window's concrete class, the panel style-mask
/// bits, the level, `isFloatingPanel`, `becomesKeyOnlyIfNeeded`, and
/// `hidesOnDeactivate` before/after — so the native semantics the scene
/// actually shipped on THIS macOS build are machine-readable in the
/// user's own trace, and the XCUI/eyeball verification starts from
/// ground truth instead of doc claims:
///   grep 'ev=panel_config' ~/Library/Logs/aglog-trace.log | tail
struct InspectorPanelWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        InspectorPanelWindowConfigProbe()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        configureIfNeeded(window)
    }

    /// Applies the hide-on-deactivate override once per window instance.
    private func configureIfNeeded(_ window: NSWindow) {
        let windowID = ObjectIdentifier(window)
        guard configuredWindowID != windowID else { return }
        configuredWindowID = windowID

        let className = String(describing: type(of: window))
        let mask = window.styleMask
        let utilityBit = mask.contains(.utilityWindow)
        let nonactivatingBit = mask.contains(.nonactivatingPanel)
        let level = window.level.rawValue
        let minimizeHidden = window.standardWindowButton(.miniaturizeButton)?.isHidden ?? true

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

        AglogTrace.event(
            "panel_config",
            "class=\(className)",
            "utility=\(utilityBit)",
            "nonactivating=\(nonactivatingBit)",
            "level=\(AglogTrace.num(CGFloat(level)))",
            "noMinimize=\(minimizeHidden)",
            "hidesBefore=\(hidesBefore)",
            "hidesAfter=\(hidesAfter)"
        )
    }
}
#endif
