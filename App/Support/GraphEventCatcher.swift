#if os(macOS)
import AppKit
import SwiftUI

/// Scroll-wheel + secondary-click WIRING (M2.5a wheel, M2.7 context menus).
///
/// Wheel (USER-DIRECTED M2.5a — "pinch-only zoom is invisible to mouse
/// users"): plain wheel = ZOOM (the maps-app convention), ⌘+wheel = pan. This
/// is pure macOS wiring — every zoom/pan state change goes through the
/// portable `GraphViewport` (the source of truth), so a future iOS/iPadOS
/// target reuses the state logic unchanged.
///
/// Right-click (M2.7): the monitor RECORDS where the secondary click landed
/// (canvas-local, hit-testable) and then LETS THE EVENT THROUGH — SwiftUI's
/// `.contextMenu` presentation consumes it; the menu content reads the
/// recorded target, so one attached context menu serves node / super-node /
/// canvas targets without a parallel event path.
///
/// Mechanism: app-local `NSEvent` monitors that act only while the pointer is
/// inside the canvas. The representable's NSView is a zero-interaction
/// coordinate anchor (`hitTest` returns nil, so SwiftUI's own gesture
/// recognizers keep owning the canvas) used to convert the event into
/// canvas-local coordinates — flipping the y axis, because AppKit window
/// space is y-up relative to SwiftUI's top-left origin.
struct GraphEventCatcher: NSViewRepresentable {
    /// delta in screen points, location in canvas-local (SwiftUI) points,
    /// commandPressed = whether ⌘ is held (⌘+wheel pans).
    var onWheel: (_ delta: CGPoint, _ location: CGPoint, _ commandPressed: Bool) -> Void
    /// Right-click location in canvas-local (SwiftUI) points — recorded
    /// BEFORE the context menu presents, never consuming the event.
    var onRightClick: (_ location: CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWheel = onWheel
        view.onRightClick = onRightClick
        context.coordinator.installMonitors(anchor: view)
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.onWheel = onWheel
        view.onRightClick = onRightClick
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.removeMonitors()
    }

    final class Coordinator {
        private var wheelMonitor: Any?
        private var rightClickMonitor: Any?

        func installMonitors(anchor: AnchorView) {
            // App-local, removed on dismantle. Local monitors run on the main
            // thread; NSEvent is not Sendable, so only Sendable extracts
            // cross the main-actor hop.
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                let windowNumber = event.windowNumber
                let locationInWindow = CGPoint(x: event.locationInWindow.x, y: event.locationInWindow.y)
                let delta = CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)
                let commandPressed = event.modifierFlags.contains(.command)
                let consumed = MainActor.assumeIsolated {
                    anchor.consumeWheel(
                        windowNumber: windowNumber,
                        locationInWindow: locationInWindow,
                        delta: delta,
                        commandPressed: commandPressed
                    )
                }
                return consumed ? nil : event
            }
            // M2.7: record the secondary-click location, then PASS THE EVENT
            // THROUGH — SwiftUI presents the .contextMenu from the same
            // rightMouseDown after the monitor returns it.
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                let windowNumber = event.windowNumber
                let locationInWindow = CGPoint(x: event.locationInWindow.x, y: event.locationInWindow.y)
                _ = MainActor.assumeIsolated {
                    anchor.recordRightClick(windowNumber: windowNumber, locationInWindow: locationInWindow)
                }
                return event
            }
        }

        func removeMonitors() {
            for monitor in [wheelMonitor, rightClickMonitor] {
                if let monitor {
                    NSEvent.removeMonitor(monitor)
                }
            }
            wheelMonitor = nil
            rightClickMonitor = nil
        }
    }

    final class AnchorView: NSView {
        var onWheel: ((CGPoint, CGPoint, Bool) -> Void)?
        var onRightClick: ((CGPoint) -> Void)?

        /// Zero interaction: the SwiftUI canvas (and its drag/tap/hover
        /// gestures) keeps receiving every mouse event.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Consume the wheel event when the pointer is inside this view's
        /// frame (the canvas) and the event belongs to this window.
        func consumeWheel(windowNumber: Int, locationInWindow: CGPoint, delta: CGPoint, commandPressed: Bool) -> Bool {
            guard let local = localPoint(windowNumber: windowNumber, locationInWindow: locationInWindow) else { return false }
            onWheel?(delta, local, commandPressed)
            return true
        }

        /// Record the right-click location when it lands inside the canvas;
        /// the event itself always passes through.
        func recordRightClick(windowNumber: Int, locationInWindow: CGPoint) -> Bool {
            guard let local = localPoint(windowNumber: windowNumber, locationInWindow: locationInWindow) else { return false }
            onRightClick?(local)
            return true
        }

        /// Canvas-local (SwiftUI) coordinates for a window-space point, when
        /// the point is inside this view's frame and the event belongs to
        /// this window. AppKit window space is y-up; SwiftUI local space is
        /// y-down.
        private func localPoint(windowNumber: Int, locationInWindow: CGPoint) -> CGPoint? {
            guard let window, window.windowNumber == windowNumber else { return nil }
            let frame = convert(bounds, to: nil) // canvas frame in window coords
            guard frame.contains(locationInWindow) else { return nil }
            return CGPoint(
                x: locationInWindow.x - frame.origin.x,
                y: frame.maxY - locationInWindow.y
            )
        }
    }
}
#endif
