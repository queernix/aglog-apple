import Foundation
@testable import Aglog

/// Swift Testing runs suites in parallel in one process, so filtering the
/// process-wide trace by `AglogTrace.launchID` does not isolate a test's
/// marker window from sibling tests. Each trace-reading test gets its own
/// task-local temporary sink instead; the suite stays fully parallel.
enum TraceTestSupport {
    /// Run `operation` with its own trace file, removed on exit. Reads must
    /// happen inside the closure (use `lines()` there).
    static func withIsolatedTrace<T>(_ operation: () throws -> T) rethrows -> T {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aglog-trace-test-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        return try AglogTrace.withTestLogPath(url.path, operation: operation)
    }

    /// Async form for Swift Testing tests. `nonsending` preserves the test's
    /// actor isolation (and its task-local sink) across the closure call.
    nonisolated(nonsending) static func withIsolatedTrace<T>(_ operation: () async throws -> T) async rethrows -> T {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aglog-trace-test-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: url) }
        return try await AglogTrace.withTestLogPath(url.path, operation: operation)
    }

    /// THIS test task's trace sink, scoped to this process's launch id.
    static func lines() -> [String] {
        let text = (try? String(contentsOfFile: AglogTrace.currentLogPath, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
            .filter { $0.contains("launch=\(AglogTrace.launchID) ") }
    }
}