import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// M2.5a WIRING-level tests: the drag-pan handler seam. The value-type tests
/// prove `GraphViewport.panned` is 1:1; these prove the EVENT-SEQUENCE wiring
/// that feeds it is too — the live user's report ("at low speeds panning is
/// close to mouse-absolute but as you move the mouse faster it moves the
/// graph disproportionately") is a velocity-correlated gain, which only a
/// simulated event sequence through the actual seam can catch: the classic
/// cause is applying `DragGesture`'s CUMULATIVE translation as a per-event
/// delta, so over-application grows with event frequency, i.e. with drag speed.
///
/// (The `#require` macro cannot expand mutating calls, so results hoist into
/// locals — same discipline as the DoubleClickDetector tests.)
@Suite("Pan session seam (DragGesture events → viewport)")
struct PanSessionSeamTests {
    private let content = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let canvas = CGSize(width: 800, height: 600)
    private var start: GraphViewport { GraphViewport(scale: 0.3, pan: CGSize(width: 100, height: 80)) }

    private func cumulative(_ fraction: CGFloat, of total: CGSize) -> CGSize {
        CGSize(width: total.width * fraction, height: total.height * fraction)
    }

    // MARK: - Velocity independence (THE regression pin)

    /// 3 sparse events vs 60 rapid events over the same total displacement
    /// must land on the IDENTICAL viewport — pan gain may never correlate
    /// with event rate (the user's "faster = disproportionately").
    @Test func rapidAndSlowEventSequencesLandIdentically() throws {
        let total = CGSize(width: 240, height: -120)

        var slow = PanSession()
        slow.begin(from: start)
        for fraction in [CGFloat(0.25), 0.6, 1.0] {
            _ = slow.update(cumulative: cumulative(fraction, of: total), rubberBanding: content, in: canvas)
        }

        var fast = PanSession()
        fast.begin(from: start)
        for index in 1...60 {
            let fraction = CGFloat(index) / 60
            _ = fast.update(cumulative: cumulative(fraction, of: total), rubberBanding: content, in: canvas)
        }

        guard let slowViewport = slow.viewport, let fastViewport = fast.viewport else {
            Issue.record("sessions must hold a live viewport")
            return
        }
        #expect(fastViewport == slowViewport, "pan must be velocity-independent: fast=\(fastViewport.pan) slow=\(slowViewport.pan)")
        // And the pan is EXACTLY the total pointer displacement (1:1), in both.
        let expected = CGSize(width: start.pan.width + total.width, height: start.pan.height + total.height)
        #expect(fastViewport.pan == expected, "fast sequence: \(fastViewport.pan) != \(expected)")
        #expect(slowViewport.pan == expected, "slow sequence: \(slowViewport.pan) != \(expected)")
    }

    /// The single-fast-event case (one big hop) is exactly the hop: nothing
    /// in the wiring may amplify a large per-event translation.
    @Test func singleLargeHopIsExact() throws {
        var session = PanSession()
        session.begin(from: start)
        let hop = CGSize(width: 320, height: 160)
        let updated = session.update(cumulative: hop, rubberBanding: content, in: canvas)
        #expect(updated != nil)
        #expect(updated?.pan == CGSize(width: start.pan.width + hop.width, height: start.pan.height + hop.height))
    }

    // MARK: - Event-stream robustness

    /// Coalesced/re-delivered events (same cumulative twice) must be no-ops —
    /// macOS can re-deliver an unchanged translation within a frame.
    @Test func coalescedEventRefiresAreNoOps() throws {
        var session = PanSession()
        session.begin(from: start)
        let first = session.update(cumulative: CGSize(width: 60, height: 20), rubberBanding: content, in: canvas)
        let refired = session.update(cumulative: CGSize(width: 60, height: 20), rubberBanding: content, in: canvas)
        #expect(first == refired, "a re-delivered event must not move the pan")
        let next = session.update(cumulative: CGSize(width: 100, height: 20), rubberBanding: content, in: canvas)
        #expect(next?.pan == CGSize(width: start.pan.width + 100, height: start.pan.height + 20))
    }

    /// An idle session ignores events; begin/end bracket the drag.
    @Test func idleSessionIgnoresEventsAndEndResets() throws {
        var session = PanSession()
        #expect(session.update(cumulative: CGSize(width: 500, height: 0), rubberBanding: content, in: canvas) == nil)
        session.begin(from: start)
        _ = session.update(cumulative: CGSize(width: 40, height: 0), rubberBanding: content, in: canvas)
        session.end()
        #expect(session.viewport == nil)
        #expect(session.isActive == false)
        // A new drag starts fresh from the CURRENT viewport.
        session.begin(from: start)
        let updated = session.update(cumulative: CGSize(width: 10, height: 0), rubberBanding: content, in: canvas)
        #expect(updated?.pan == CGSize(width: start.pan.width + 10, height: start.pan.height))
    }

    // MARK: - The wiring call pattern (THE live-user conviction)

    /// THE M2.8 evidence-pass conviction: the live user reported pan as
    /// "still not mouse-anchored and absolute" through THREE fix rounds while
    /// every test above stayed green. Code reading of `GraphView.dragGesture`
    /// found why: the handler runs its classification block on EVERY
    /// `onChanged`, and a pan leaves `draggedNodeID == nil` forever — so
    /// `panSession.begin(from:)` fires per-event, resetting
    /// `lastCumulative` to zero and turning every event's delta into the FULL
    /// cumulative translation. Total pan = Σcumulativeᵢ ≈ displacement ×
    /// (k+1)/2: slow drags (k ≈ 1) look 1:1, fast drags fling — exactly the
    /// report, untouched by every fix that didn't address the call pattern.
    ///
    /// This test drives the VIEW's real call pattern (begin before every
    /// update), so the degenerate wiring can never pass again.
    @Test func viewCallPatternReBeginPerEventStaysPointerAbsolute() throws {
        let total = CGSize(width: 240, height: -120)

        // The view's pattern: classify → begin, then [begin(from: the LIVE,
        // already-panned viewport) → update] on every event — `model.viewport`
        // is what the previous event's application advanced.
        var session = PanSession()
        var current = start // the view's `model.viewport`
        for index in 1...60 {
            let fraction = CGFloat(index) / 60
            session.begin(from: current) // the per-event re-begin (the bug)
            if let updated = session.update(cumulative: cumulative(fraction, of: total), rubberBanding: content, in: canvas) {
                current = updated // model.viewport = updated
            }
        }

        let expected = CGSize(width: start.pan.width + total.width, height: start.pan.height + total.height)
        #expect(
            current.pan == expected,
            "per-event re-begin must not restart the cumulative: pan \(current.pan) != pointer-absolute \(expected)"
        )
    }

    // MARK: - The fling clamp through the same seam

    /// 400 rapid events flinging hard in every direction: the content can
    /// never leave the viewport — the tightened rubber band guarantees a
    /// real intersection (≥16pt on both axes) at ANY event rate.
    @Test func flingSequenceNeverLosesTheContent() {
        let base = start
        for direction in [
            CGSize(width: 1, height: 0), CGSize(width: -1, height: 0),
            CGSize(width: 0, height: 1), CGSize(width: 0, height: -1),
            CGSize(width: 1, height: -1),
        ] {
            var session = PanSession()
            session.begin(from: base)
            for index in 1...400 {
                _ = session.update(
                    cumulative: CGSize(width: direction.width * CGFloat(index) * 1000, height: direction.height * CGFloat(index) * 1000),
                    rubberBanding: content,
                    in: canvas
                )
            }
            guard let viewport = session.viewport else {
                Issue.record("session went idle mid-fling")
                continue
            }
            let rect = CGRect(
                x: content.minX * viewport.scale + viewport.pan.width,
                y: content.minY * viewport.scale + viewport.pan.height,
                width: content.width * viewport.scale,
                height: content.height * viewport.scale
            )
            let visible = rect.intersection(CGRect(origin: .zero, size: canvas))
            #expect(visible.width >= 16, "direction \(direction): only \(visible.width)pt visible horizontally")
            #expect(visible.height >= 16, "direction \(direction): only \(visible.height)pt visible vertically")
        }
    }
}
