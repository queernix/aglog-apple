import Testing
import Foundation
import AppKit
import Darwin
@testable import Aglog

/// FR-18 follow-up edge coverage: lifecycle races the independent review
/// reproduced, plus the launcher-level guards for the fixes. The fake process
/// and factory are shared with ServerLauncherTests; nothing here touches the
/// production Application Support directory.
@MainActor
@Suite("FR-18 ServerLauncher edge cases", .serialized)
struct ServerLauncherEdgeTests {
    private static func makeConfig() -> (config: AppConfig, cleanup: () -> Void) {
        let suite = "aglog-server-launcher-edge-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.launcher-edge.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        return (config, {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        })
    }

    private static func makeLauncher(
        config: AppConfig,
        ports: [Int],
        factory: FakeProcessFactory,
        healthProbe: @escaping (URL, String?) async -> Bool,
        suddenTermination: ((Bool) -> Void)? = nil,
        maxStartAttempts: Int = 2,
        readinessDeadline: Duration = .seconds(30),
        pollInterval: Duration = .milliseconds(5),
        notificationCenter: NotificationCenter = .default
    ) -> ServerLauncher {
        var remainingPorts = ports
        return ServerLauncher(
            config: config,
            portProvider: {
                remainingPorts.isEmpty ? 49999 : remainingPorts.removeFirst()
            },
            binaryLocator: { URL(fileURLWithPath: "/usr/local/bin/aglog") },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: healthProbe,
            suddenTermination: suddenTermination,
            maxStartAttempts: maxStartAttempts,
            readinessDeadline: readinessDeadline,
            pollInterval: pollInterval,
            notificationCenter: notificationCenter
        )
    }

    private func waitUntil(
        _ deadlineSeconds: TimeInterval = 30,
        _ predicate: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(deadlineSeconds)
        while !predicate() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "condition was not met before the bounded wait expired")
    }

    // MARK: - FIX 1: quit during an in-flight start

    @Test func quitDuringFirstReadinessProbeDoesNotSpawnOrPublishAfterProbeResumes() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8101)
        let second = FakeServerProcess(pid: 8102)
        factory.queued = [first, second]

        var probeCount = 0
        var probeEntered = false
        var releaseProbe: CheckedContinuation<Bool, Never>?
        let notificationCenter = NotificationCenter()
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48101, 48102],
            factory: factory,
            healthProbe: { _, _ in
                probeCount += 1
                if probeCount == 1 {
                    probeEntered = true
                    return await withCheckedContinuation { continuation in
                        releaseProbe = continuation
                    }
                }
                return true
            },
            maxStartAttempts: 2,
            readinessDeadline: .seconds(30),
            notificationCenter: notificationCenter
        )

        let startTask = Task { await launcher.start() }
        try await waitUntil { probeEntered }

        notificationCenter.post(
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        #expect(first.terminateCount == 1)

        releaseProbe?.resume(returning: true)
        releaseProbe = nil
        await startTask.value

        #expect(factory.spawns.count == 1, "a terminating launcher must never spawn the retry child")
        if case .running = launcher.phase {
            Issue.record("quit-during-start published .running after cleanup: \(launcher.phase)")
        }
        #expect(config.runtimeEndpoint == nil, "quit-during-start must not publish a runtime endpoint")
    }

    // MARK: - FIX 2: per-probe deadline

    @Test func readinessProbeIsBoundedByTheRemainingDeadlineAndRetries() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8201)
        let second = FakeServerProcess(pid: 8202)
        factory.queued = [first, second]

        var probeCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48201, 48202],
            factory: factory,
            healthProbe: { _, _ in
                probeCount += 1
                do {
                    // Cooperative cancellation: the launcher must cancel this
                    // probe when the attempt's remaining deadline expires.
                    try await Task.sleep(for: .seconds(30))
                    return true
                } catch {
                    return false
                }
            },
            maxStartAttempts: 2,
            readinessDeadline: .milliseconds(100),
            pollInterval: .milliseconds(2)
        )

        let clock = ContinuousClock()
        let started = clock.now
        await launcher.start()
        let elapsed = started.duration(to: clock.now)

        #expect(probeCount == 2, "each attempt gets its own bounded probe")
        #expect(factory.spawns.count == 2, "a timed-out probe follows the retry path")
        #expect(first.terminateCount == 1)
        #expect(second.terminateCount == 1)
        #expect(elapsed < .milliseconds(900),
                "two 100 ms deadlines must not wait for two 30 s probes (elapsed \(elapsed))")
        #expect(config.runtimeEndpoint == nil)
        guard case .failed(let message) = launcher.phase else {
            Issue.record("expected .failed, got \(launcher.phase)")
            return
        }
        #expect(message.contains("did not become ready"))
    }

    // MARK: - FIX 5: dynamic port must not shadow the configured server

    @Test func dynamicPortRerollsAwayFromTheConfiguredServerPort() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.baseURLString = "http://127.0.0.1:8787"
        let factory = FakeProcessFactory()
        var ports = [8787, 8787, 45000]
        let launcher = ServerLauncher(
            config: config,
            portProvider: { ports.isEmpty ? 49999 : ports.removeFirst() },
            binaryLocator: { URL(fileURLWithPath: "/usr/local/bin/aglog") },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: { _, _ in true },
            maxStartAttempts: 1
        )

        await launcher.start()

        #expect(factory.spawns.count == 1)
        #expect(factory.spawns.first?.arguments == ["serve", "--port", "45000"])
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:45000"))
        #expect(launcher.phase == .running(pid: factory.spawns[0].process.processIdentifier, port: 45000))
    }

    @Test func dynamicPortFailsHonestlyWhenEveryRerollCollidesWithTheConfiguredPort() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.baseURLString = "http://127.0.0.1:8787"
        let factory = FakeProcessFactory()
        var portCalls = 0
        let launcher = ServerLauncher(
            config: config,
            portProvider: {
                portCalls += 1
                return 8787
            },
            binaryLocator: { URL(fileURLWithPath: "/usr/local/bin/aglog") },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: { _, _ in true },
            maxStartAttempts: 1
        )

        await launcher.start()

        #expect(portCalls == 6, "the initial probe plus up to five re-rolls")
        #expect(factory.spawns.isEmpty)
        #expect(config.runtimeEndpoint == nil)
        guard case .failed(let message) = launcher.phase else {
            Issue.record("expected .failed, got \(launcher.phase)")
            return
        }
        #expect(message.contains("8787"))
        #expect(message.lowercased().contains("configured"))
    }

    // MARK: - Edge: stop/restart races

    @Test func stopDuringStartingPreventsTheSuspendedProbeFromPublishingOrRespawning() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8251)
        let second = FakeServerProcess(pid: 8252)
        factory.queued = [first, second]

        var probeCount = 0
        var probeEntered = false
        var releaseProbe: CheckedContinuation<Bool, Never>?
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48251, 48252],
            factory: factory,
            healthProbe: { _, _ in
                probeCount += 1
                if probeCount == 1 {
                    probeEntered = true
                    return await withCheckedContinuation { continuation in
                        releaseProbe = continuation
                    }
                }
                return true
            },
            maxStartAttempts: 2,
            readinessDeadline: .seconds(30)
        )
        launcher.onStopped = { stoppedCount += 1 }

        let startTask = Task { await launcher.start() }
        try await waitUntil { probeEntered }
        await launcher.stop()
        #expect(first.terminateCount == 1)
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)

        releaseProbe?.resume(returning: true)
        releaseProbe = nil
        await startTask.value

        #expect(factory.spawns.count == 1)
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)
        try await waitUntil { stoppedCount == 1 }
    }

    @Test func overlappingStartAfterStopRunsTheNewChildAndOldStartCannotClobberIt() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8261)
        let second = FakeServerProcess(pid: 8262)
        factory.queued = [first, second]

        var probeCount = 0
        var firstProbeEntered = false
        var releaseFirstProbe: CheckedContinuation<Bool, Never>?
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48261, 48262],
            factory: factory,
            healthProbe: { _, _ in
                probeCount += 1
                if probeCount == 1 {
                    firstProbeEntered = true
                    return await withCheckedContinuation { continuation in
                        releaseFirstProbe = continuation
                    }
                }
                return true
            },
            maxStartAttempts: 1,
            readinessDeadline: .seconds(30)
        )

        let oldStart = Task { await launcher.start() }
        try await waitUntil { firstProbeEntered }
        await launcher.stop()
        await launcher.start()

        #expect(factory.spawns.count == 2)
        #expect(launcher.phase == .running(pid: 8262, port: 48262))
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:48262"))

        releaseFirstProbe?.resume(returning: true)
        releaseFirstProbe = nil
        await oldStart.value

        #expect(launcher.phase == .running(pid: 8262, port: 48262),
                "the suspended pre-stop start must not clobber the new child")
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:48262"))
        #expect(first.terminateCount == 1)
        #expect(second.terminateCount == 0)
        await launcher.stop()
    }

    @Test func oldChildExitAfterRestartDoesNotClobberTheNewChildOrSuddenTerminationBracket() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8271)
        first.terminateLeavesRunning = true
        let second = FakeServerProcess(pid: 8272)
        factory.queued = [first, second]
        var suddenEvents: [Bool] = []
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48271, 48272],
            factory: factory,
            healthProbe: { _, _ in true },
            suddenTermination: { suddenEvents.append($0) },
            maxStartAttempts: 1
        )

        await launcher.start()
        await launcher.stop()
        #expect(first.isRunning, "the fake child outlives stop (TERM ignored)")
        await launcher.start()
        #expect(launcher.phase == .running(pid: 8272, port: 48272))
        #expect(suddenEvents == [true], "the old live child keeps the bracket held")

        first.simulateUnexpectedExit()

        #expect(launcher.phase == .running(pid: 8272, port: 48272))
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:48272"))
        #expect(second.terminateCount == 0)
        #expect(suddenEvents == [true], "the old child's exit must not release the bracket while the new child lives")

        await launcher.stop()
        try await waitUntil { suddenEvents == [true, false] }
    }

    @Test func restartAfterFailedStartWithALiveOldChildUsesTheNewChildAndIgnoresOldExit() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 8281)
        first.terminateLeavesRunning = true
        let second = FakeServerProcess(pid: 8282)
        factory.queued = [first, second]
        var shouldSucceed = false
        var suddenEvents: [Bool] = []
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48281, 48282],
            factory: factory,
            healthProbe: { _, _ in shouldSucceed },
            suddenTermination: { suddenEvents.append($0) },
            maxStartAttempts: 1,
            readinessDeadline: .milliseconds(50),
            pollInterval: .milliseconds(2)
        )

        await launcher.start()
        guard case .failed = launcher.phase else {
            Issue.record("expected the first start to fail, got \(launcher.phase)")
            return
        }
        #expect(first.isRunning)
        #expect(config.runtimeEndpoint == nil)

        shouldSucceed = true
        await launcher.start()

        #expect(factory.spawns.count == 2)
        #expect(launcher.phase == .running(pid: 8282, port: 48282))
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:48282"))

        first.simulateUnexpectedExit()
        #expect(launcher.phase == .running(pid: 8282, port: 48282))
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:48282"))
        #expect(suddenEvents == [true])

        await launcher.stop()
        try await waitUntil { suddenEvents == [true, false] }
    }

    @Test func duplicateTerminationCallbacksFireOnStoppedOnceAndDoNotReopenTheBracket() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let child = FakeServerProcess(pid: 8291)
        factory.queued = [child]
        var suddenEvents: [Bool] = []
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [48291],
            factory: factory,
            healthProbe: { _, _ in true },
            suddenTermination: { suddenEvents.append($0) },
            maxStartAttempts: 1
        )
        launcher.onStopped = { stoppedCount += 1 }

        await launcher.start()
        let callback = child.terminationHandler
        child.simulateUnexpectedExit()
        callback?()  // duplicate delivery of the same child exit
        callback?()

        try await waitUntil { stoppedCount == 1 }
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)
        #expect(suddenEvents == [true, false])

        await launcher.stop()
        #expect(stoppedCount == 1, "stop after an already-reaped child must not fire onStopped again")
    }

    // MARK: - FIX 8: short-token redaction guard

    /// Runs a real `/bin/sh` child that writes a known stderr line, then
    /// fails readiness so the launcher's failure message is observable.
    /// Real process (not a fake) so the production StderrProviding path is
    /// exercised without widening its private protocol.
    private func shellFailureMessage(token: String, stderrLine: String) async throws -> String {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.token = token
        let tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "aglog-launcher-redaction-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var spawned: ProcessServerProcess?
        defer {
            if let spawned, spawned.isRunning {
                spawned.forceKill()
            }
            try? FileManager.default.removeItem(at: tempDirectory)
        }

        let launcher = ServerLauncher(
            config: config,
            portProvider: { 48300 },
            binaryLocator: { URL(fileURLWithPath: "/bin/sh") },
            processFactory: { binary, _, environment in
                let process = ProcessServerProcess(
                    binary: binary,
                    arguments: ["-c", "printf 'diagnostic token=\(stderrLine)\\n' >&2; sleep 10"],
                    environment: environment,
                    currentDirectory: tempDirectory
                )
                spawned = process
                return process
            },
            healthProbe: { _, _ in false },
            maxStartAttempts: 1,
            readinessDeadline: .milliseconds(250),
            pollInterval: .milliseconds(10)
        )

        await launcher.start()
        guard case .failed(let message) = launcher.phase else {
            Issue.record("expected .failed, got \(launcher.phase)")
            return ""
        }
        return message
    }

    @Test func shortTokenIsNotRedactedFromFailureDiagnostics() async throws {
        let message = try await shellFailureMessage(token: "a", stderrLine: "a")
        #expect(message.contains("diagnostic token=a"),
                "a one-character token must not shred stderr: \(message)")
        #expect(!message.contains("<redacted>"))
    }

    @Test func sixCharacterTokenRemainsRedactedInFailureDiagnostics() async throws {
        let message = try await shellFailureMessage(token: "sekret", stderrLine: "sekret")
        #expect(message.contains("diagnostic token=<redacted>"),
                "the real secret must never appear in diagnostics: \(message)")
        #expect(!message.contains("sekret"))
    }
}