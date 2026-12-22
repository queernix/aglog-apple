import Testing
import Foundation
@testable import Aglog

// POLL-LOOP DEATH PROBES (uncommitted diagnostic — the poll-death delegation, 2026-12-22).
//
// CONTEXT (the report under diagnosis): "the revision-poll loop SILENTLY DIES within
// the first ~1-2 minutes while remaining .connected and showing a live-looking graph."
// Live forensics on five VM instances (canary writes, tcpdump, lldb swift_task_cancel
// breakpoints, trace correlation) found NO loop death: every poll cadence stayed
// punctual, every head change was detected within one interval, and zero task
// cancellations ever fired. The "silent death" signature — polling continues,
// .connected preserved, zero revision_change trace events, stale "live-looking"
// graph — is EXACTLY the documented PIN (history) / Off semantics: comparison is
// paused while health polling continues (RevisionHistory.swift: "paused = silent
// observation"), and a quiet window with no DB writes is indistinguishable from
// death in the trace unless a canary write proves liveness.
//
// These two tests pin the contracts that make the distinction MECHANICAL:
//
// 1. pinnedSilenceIsNotPollDeath — the paused-comparison semantics AT THE MODEL
//    LEVEL: probes keep hitting the server (call count grows) while
//    revisionEpoch stays frozen; unpausing neither floods (already-observed
//    heads are not "changes") nor loses the next real change.
//
// 2. liveLoopSurvivesBurstsQuietAndCanaries — the LIVE contract against a real
//    serve backed by the runner's OWN testenv instance (env-gated; skips when
//    no stack is provided — it never targets dogfood):
//      - a single write is detected within one poll interval,
//      - the exact repro pattern from the report (two writes 5 s apart) is
//        detected,
//      - a LONG QUIET stretch (the state that looks like death) is survived:
//        the first canary write afterwards is still detected,
//      - .connected and `meta` hold throughout,
//      - and the ONLY thing that stops the loop is the structured
//        cancellation of its own task (a post-cancel write is not observed).
//
// If either test ever goes RED, the loop genuinely broke; if both stay green
// while a run "looks dead", the answer is a canary write + pin-state check,
// not a poll-loop bug.

// MARK: - Shared stub (meta-only, test-controlled revision + probe counter)

@MainActor
private final class CountingMetaService: AglogServicing {
    var revision = ""
    private(set) var metaCallCount = 0

    func meta() async throws -> Meta {
        metaCallCount += 1
        return Meta(
            product: "aglog", version: "0.1.0", api: 1,
            database: "admin/agentlog", up: true, revision: revision
        )
    }
    func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
    func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
        GraphPayload(nodes: [], links: [])
    }
    func document(id: String, ref: String?) async throws -> AglogDocument {
        try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
    }
    func rawDocument(id: String, ref: String?) async throws -> Data {
        Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
    }
    func projects(ref: String?) async throws -> [ProjectSummary] { [] }
    func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
        try Fixtures.decode(Timeline.self, from: "timeline.json")
    }
    func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
    func review(days: Int?, ref: String?) async throws -> ReviewReport {
        try Fixtures.decode(ReviewReport.self, from: "review.json")
    }
    func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
        try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
    }
    func cluster(k: Int?) async throws -> ClusterResponse {
        try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
    }
    func link(_ request: LinkRequest) async throws -> LinkResponse {
        try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
    }
}

/// A fresh AppConfig bound to an isolated defaults suite (never the user's
/// domain) with an explicit base URL, an absent Keychain service (no real
/// secret is read), and the default auto cadence.
@MainActor
private func probeConfig(baseURL: String) -> AppConfig {
    let suiteName = "polldx-probe-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)! // unique suite: no user state
    defaults.set(baseURL, forKey: "connection.baseURL")
    return AppConfig(
        defaults: defaults,
        keychainService: "edu.upenn.parcc.aglog.polldx.absent"
    )
}

// MARK: - Probe 1: pin/Off silence is NOT poll death (pure stub, fast)

@MainActor
@Test func pinnedSilenceIsNotPollDeath() async throws {
    let service = CountingMetaService()
    service.revision = "r0"
    let model = AppModel(config: probeConfig(baseURL: "http://127.0.0.1:1"), clientFactory: { _ in service })

    // The pause flag stands in for HistoryModel.isPinned
    // (AglogApp: `model.isRevisionComparisonPaused = { history.isPinned }`).
    var pinned = false
    model.isRevisionComparisonPaused = { pinned }

    // Baseline while unpaused: observed, no epoch bump.
    await model.probeOnce()
    #expect(model.meta != nil)
    #expect(model.state == .connected)
    #expect(model.revisionEpoch == 0, "baseline observation never bumps the epoch")
    #expect(service.metaCallCount == 1)

    // PIN. New head lands while pinned: probes CONTINUE (health polling),
    // comparison is silent — this is the exact signature misread as
    // "the poll loop died": no epoch bump, no latestRevision, yet the
    // server is still being asked on every poll.
    pinned = true
    service.revision = "r1"
    for _ in 0..<3 { await model.probeOnce() }
    #expect(service.metaCallCount == 4, "probes continue while comparison is paused")
    #expect(model.revisionEpoch == 0, "pinned: no revision_change signal")
    #expect(model.latestRevision == nil, "pinned: no latest-revision signal")
    #expect(model.state == .connected, "pinned is NOT disconnected")

    // UNPIN. The heads observed during the pause are not "changes" (no
    // flood); the CURRENT head is not a change; the NEXT real one is.
    pinned = false
    await model.probeOnce()
    #expect(model.revisionEpoch == 0, "unpin at an already-observed head fires nothing")
    service.revision = "r2"
    await model.probeOnce()
    #expect(model.revisionEpoch == 1, "the first change after unpinning fires")
    #expect(model.latestRevision == "r2")
    #expect(service.metaCallCount == 6)
}

// MARK: - Probe 2: the live loop survives bursts, quiet stretches, and canaries

/// Env-gated: the runner provides its OWN isolated stack (never dogfood).
///   AGLOG_POLLDX_SERVE  — base URL of an `aglog serve` (e.g. http://127.0.0.1:28787)
///   AGLOG_POLLDX_DB     — AGLOG_URL the CLI uses to commit (the serve's backend)
///   AGLOG_POLLDX_CWD    — a directory holding an active `aglog session start`
///   AGLOG_POLLDX_CLI    — path to the aglog CLI (default ~/.local/bin/aglog)
private struct LiveStack {
    let serve: String
    let dbURL: String
    let cwd: String
    let cli: String

    static func fromEnvironment() -> LiveStack? {
        let env = ProcessInfo.processInfo.environment
        guard let serve = env["AGLOG_POLLDX_SERVE"],
              let dbURL = env["AGLOG_POLLDX_DB"],
              let cwd = env["AGLOG_POLLDX_CWD"] else { return nil }
        let cli = env["AGLOG_POLLDX_CLI"]
            ?? NSHomeDirectory() + "/.local/bin/aglog"
        return LiveStack(serve: serve, dbURL: dbURL, cwd: cwd, cli: cli)
    }

    /// One external commit, exactly like the report's "external write".
    func commit(_ summary: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["log", "--kind", "document", "--summary", summary]
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.environment = ["AGLOG_URL": dbURL]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw CocoaError(.userActivityConnectionUnavailable)
        }
    }
}

private let liveStackConfigured =
    ProcessInfo.processInfo.environment["AGLOG_POLLDX_SERVE"] != nil

@MainActor
@Test(.enabled(if: liveStackConfigured))
func liveLoopSurvivesBurstsQuietAndCanaries() async throws {
    guard let stack = LiveStack.fromEnvironment() else { return } // unreachable when disabled

    let model = AppModel(
        config: probeConfig(baseURL: stack.serve),
        clientFactory: { _ in ApiClient(baseURL: URL(string: stack.serve)!, token: nil) }
    )
    model.isRevisionComparisonPaused = { false }

    // Poll deadlines: healthy cadence is 5 s; allow one full interval of
    // slack per observation (the loop may have just missed a poll slot).
    func waitUntilPoll(
        _ what: String, deadline: TimeInterval, _ condition: @MainActor () -> Bool
    ) async throws {
        let start = Date()
        while Date().timeIntervalSince(start) < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        Issue.record("TIMED OUT waiting for: \(what)")
    }

    let pollTask = Task { await model.run() }

    // 1. Baseline connection.
    try await waitUntilPoll("initial .connected", deadline: 20) { model.state == .connected }
    let baselineEpoch = model.revisionEpoch
    #expect(model.meta != nil)

    // 2. Single write detected within one poll interval (+slack).
    try stack.commit("polldx-probe single canary")
    try await waitUntilPoll("single-write detection", deadline: 13) {
        model.revisionEpoch > baselineEpoch
    }
    let afterSingle = model.revisionEpoch
    #expect(afterSingle == baselineEpoch + 1)

    // 3. THE REPORT'S EXACT PATTERN: two writes 5 s apart (the burst that
    //    "killed" instances A/B/C in the report).
    try stack.commit("polldx-probe burst 1 of 2")
    try await Task.sleep(for: .seconds(5))
    try stack.commit("polldx-probe burst 2 of 2")
    try await waitUntilPoll("burst detection", deadline: 13) {
        model.revisionEpoch > afterSingle
    }
    #expect(model.state == .connected, "the burst never disconnects the app")

    // 4. THE LONG QUIET STRETCH — the state that LOOKS dead (this is where
    //    every run in the report was declared dead). 25 s of nothing.
    let epochBeforeQuiet = model.revisionEpoch
    try await Task.sleep(for: .seconds(25))

    // 5. The canary: the loop MUST still be alive after the quiet stretch.
    try stack.commit("polldx-probe canary after quiet")
    try await waitUntilPoll("canary after quiet", deadline: 13) {
        model.revisionEpoch > epochBeforeQuiet
    }
    #expect(model.meta != nil)
    #expect(model.state == .connected)

    // 6. The ONLY thing that stops the loop is its own structured
    //    cancellation: cancel, let the current sleep observe it, then a
    //    final write MUST go undetected.
    pollTask.cancel()
    try await Task.sleep(for: .seconds(7))
    let epochAtCancel = model.revisionEpoch
    try stack.commit("polldx-probe after cancel")
    try await Task.sleep(for: .seconds(7))
    #expect(model.revisionEpoch == epochAtCancel, "a cancelled loop observes nothing")
}
