#if os(macOS)
import AppKit
import SwiftUI

/// Scroll-wheel compatibility (M2.5a, USER-DIRECTED — "pinch-only zoom is
/// invisible to mouse users"): plain wheel = ZOOM (the maps-app convention),
/// ⌘+wheel = pan. This is pure macOS WIRING — every zoom/pan state change
/// goes through the portable `GraphViewport` (the source of truth), so a
/// future iOS/iPadOS target reuses the state logic unchanged.
///
/// Mechanism: an app-local `NSEvent` scroll-wheel monitor that consumes wheel
/// events only while the pointer is inside the canvas. The representable's
/// NSView is a zero-interaction coordinate anchor (`hitTest` returns nil, so
/// SwiftUI's own gesture recognizers keep owning the canvas) used to convert
/// the event into canvas-local coordinates — flipping the y axis, because
/// AppKit window space is y-up relative to SwiftUI's top-left origin.
struct GraphWheelCatcher: NSViewRepresentable {
    /// delta in screen points, location in canvas-local (SwiftUI) points,
    /// commandPressed = whether ⌘ is held (⌘+wheel pans).
    var onWheel: (_ delta: CGPoint, _ location: CGPoint, _ commandPressed: Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWheel = onWheel
        context.coordinator.installMonitor(anchor: view)
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.onWheel = onWheel
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        private var monitor: Any?

        func installMonitor(anchor: AnchorView) {
            // App-local, removed on dismantle. Local monitors run on the main
            // thread; NSEvent is not Sendable, so only Sendable extracts
            // cross the main-actor hop.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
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
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }

    final class AnchorView: NSView {
        var onWheel: ((CGPoint, CGPoint, Bool) -> Void)?

        /// Zero interaction: the SwiftUI canvas (and its drag/tap/hover
        /// gestures) keeps receiving every mouse event.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Consume the wheel event when the pointer is inside this view's
        /// frame (the canvas) and the event belongs to this window.
        func consumeWheel(windowNumber: Int, locationInWindow: CGPoint, delta: CGPoint, commandPressed: Bool) -> Bool {
            guard let window, window.windowNumber == windowNumber else { return false }
            let frame = convert(bounds, to: nil) // canvas frame in window coords
            guard frame.contains(locationInWindow) else { return false }
            // AppKit window space is y-up; SwiftUI local space is y-down.
            let local = CGPoint(
                x: locationInWindow.x - frame.origin.x,
                y: frame.maxY - locationInWindow.y
            )
            onWheel?(delta, local, commandPressed)
            return true
        }
    }
}
#endif
