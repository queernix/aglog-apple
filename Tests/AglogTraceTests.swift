import Testing
import Foundation
@testable import Aglog

/// M2.8 evidence-pass gate: the always-on trace must actually WRITE parseable
/// lines — the whole point of the instrumentation is that the live user's
/// ONE reproduction lands everything needed to convict, so the writer itself
/// gets a mechanical test (the headless stand-in for the GUI-only XCUI run).
/// Each test uses a per-run unique marker AND its own task-local trace sink
/// (`TraceTestSupport`), so parallel suites in this process cannot interleave
/// their events into these assertions.
@Suite("AglogTrace writer")
struct AglogTraceTests {
    /// A written line must carry the stable prefix (seq, timestamp, launch id,
    /// event) and the formatted fields, appended to the test's trace file.
    @Test func writtenEventIsParseableAndAppendsToFile() {
        TraceTestSupport.withIsolatedTrace {
            let marker = "trace_selftest_\(UUID().uuidString.prefix(8))"
            AglogTrace.event(marker, "ptr=\(AglogTrace.pt(CGPoint(x: 1.5, y: -2.25)))")
            AglogTrace.event(marker, "vp=\(AglogTrace.vp(GraphViewport(scale: 0.5, pan: CGSize(width: 10, height: -4))))")

            let lines = Self.lines()
            let ours = lines.filter { $0.contains("ev=\(marker)") }
            #expect(ours.count == 2, "both selftest lines must be in the log; got \(ours.count)")
            for line in ours {
                #expect(line.hasPrefix("aglog seq="), "stable prefix: \(line)")
                #expect(line.contains(" t="), "timestamp field: \(line)")
                // The per-launch id (2026-12-03 round two): every line carries
                // THIS process's `launch=` so shared-log readers can scope.
                #expect(line.contains("launch=\(AglogTrace.launchID) "), "per-launch id field: \(line)")
            }
            #expect(ours.last?.contains("vp=(scale=0.5,pan=(w=10.0,h=-4.0))") == true, "viewport format: \(ours.last ?? "")")
            #expect(ours.first?.contains("ptr=(x=1.5,y=-2.2)") == true, "point format (1 decimal): \(ours.first ?? "")")
        }
    }

    /// Geometry snapshots dedupe: an unchanged frame must not re-log.
    @Test func frameSnapshotDeduplicates() {
        TraceTestSupport.withIsolatedTrace {
            let id = "trace-selftest.item-\(UUID().uuidString.prefix(8))"
            let rect = CGRect(x: 1, y: 2, width: 170, height: 24)
            AglogTrace.frame(id, rect)
            AglogTrace.frame(id, rect) // identical — must be a no-op
            let wrote = Self.lines().filter { $0.contains("id=\(id)") }.count
            #expect(wrote == 1, "identical frame re-log must dedupe; wrote \(wrote) lines")
        }
    }

    /// Parallel test tasks can each write a marker stream; neither sink may
    /// observe the other's events (the old shared-file/launch-id scheme could
    /// not make this distinction within one test process).
    @Test func concurrentTaskLocalSinksDoNotInterleave() async {
        let markerA = "trace_sink_a_\(UUID().uuidString.prefix(8))"
        let markerB = "trace_sink_b_\(UUID().uuidString.prefix(8))"
        async let aLines: [String] = TraceTestSupport.withIsolatedTrace {
            for _ in 0..<50 {
                AglogTrace.event(markerA)
                await Task.yield()
            }
            return TraceTestSupport.lines()
        }
        async let bLines: [String] = TraceTestSupport.withIsolatedTrace {
            for _ in 0..<50 {
                AglogTrace.event(markerB)
                await Task.yield()
            }
            return TraceTestSupport.lines()
        }
        let (a, b) = await (aLines, bLines)
        #expect(a.count == 50)
        #expect(b.count == 50)
        #expect(a.allSatisfy { $0.contains("ev=\(markerA)") }, "sink A polluted: \(a)")
        #expect(b.allSatisfy { $0.contains("ev=\(markerB)") }, "sink B polluted: \(b)")
    }

    /// This test sink's own lines only, still scoped to the process launch.
    private static func lines() -> [String] {
        TraceTestSupport.lines()
    }
}
