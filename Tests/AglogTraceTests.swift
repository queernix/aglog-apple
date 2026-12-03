import Testing
import Foundation
@testable import Aglog

/// M2.8 evidence-pass gate: the always-on trace must actually WRITE parseable
/// lines — the whole point of the instrumentation is that the live user's
/// ONE reproduction lands everything needed to convict, so the writer itself
/// gets a mechanical test (the headless stand-in for the GUI-only XCUI run).
/// Each test uses a per-run unique marker AND scopes to this process's
/// `launch=` id, so the shared, append-only log file never makes assertions
/// order-, history-, or SIBLING-PROCESS-sensitive (the round-two conviction:
/// the GUI app-under-test interleaved its own launch auto-fit into a unit
/// test's marker window).
@Suite("AglogTrace writer")
struct AglogTraceTests {
    /// A written line must carry the stable prefix (seq, timestamp, launch id,
    /// event) and the formatted fields, appended to the shared log file.
    @Test func writtenEventIsParseableAndAppendsToFile() {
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

    /// Geometry snapshots dedupe: an unchanged frame must not re-log.
    @Test func frameSnapshotDeduplicates() {
        let id = "trace-selftest.item-\(UUID().uuidString.prefix(8))"
        let rect = CGRect(x: 1, y: 2, width: 170, height: 24)
        AglogTrace.frame(id, rect)
        AglogTrace.frame(id, rect) // identical — must be a no-op
        let wrote = Self.lines().filter { $0.contains("id=\(id)") }.count
        #expect(wrote == 1, "identical frame re-log must dedupe; wrote \(wrote) lines")
    }

    /// This process's OWN lines only — the log is append-only and shared
    /// across processes (the GUI app writes the same file); the `launch=`
    /// id is the per-process scope.
    private static func lines() -> [String] {
        let text = (try? String(contentsOf: URL(fileURLWithPath: AglogTrace.logPath), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
            .filter { $0.contains("launch=\(AglogTrace.launchID) ") }
    }
}
