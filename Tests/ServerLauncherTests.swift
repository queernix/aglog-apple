import Testing
import Foundation
import Darwin
@testable import Aglog

/// FR-18 "Start server": the launcher's behavioral contract, driven entirely
/// through its injectable seams — a controllable fake `ServerProcess`, a
/// recording process factory, scripted ports and health probes. No real
/// process is spawned and the production Application Support directory is
/// never touched (the fake factory ignores the production cwd path).
@MainActor
final class FakeServerProcess: ServerProcess {
    enum Behavior {
        case running
        case exitsImmediately
        case runThrows(any Error)
    }

    var isRunning = false
    let processIdentifier: Int32
    var terminationHandler: (() -> Void)?
    var behavior: Behavior

    private(set) var runCount = 0
    private(set) var terminateCount = 0
    /// When true, `terminate()` records the request but leaves `isRunning`
    /// true until the test explicitly flips it, modeling a child that has
    /// not exited yet.
    var terminateLeavesRunning = false

    init(pid: Int32, behavior: Behavior = .running) {
        self.processIdentifier = pid
        self.behavior = behavior
    }

    func run() throws {
        runCount += 1
        switch behavior {
        case .running:
            isRunning = true
        case .exitsImmediately:
            isRunning = false
        case .runThrows(let error):
            throw error
        }
    }

    func terminate() {
        terminateCount += 1
        if !terminateLeavesRunning {
            isRunning = false
        }
        terminationHandler?()
    }

    /// Simulates the child dying on its own (crash, external kill).
    func simulateUnexpectedExit() {
        isRunning = false
        terminationHandler?()
    }
}

@MainActor
final class FakeProcessFactory {
    struct Spawn {
        let binary: URL
        let arguments: [String]
        let environment: [String: String]
        let process: FakeServerProcess
    }

    var queued: [FakeServerProcess] = []
    private(set) var spawns: [Spawn] = []
    private var nextPID: Int32 = 4000

    func make(binary: URL, arguments: [String], environment: [String: String]) -> any ServerProcess {
        let process: FakeServerProcess
        if queued.isEmpty {
            process = FakeServerProcess(pid: nextPID)
            nextPID += 1
        } else {
            process = queued.removeFirst()
        }
        spawns.append(Spawn(binary: binary, arguments: arguments, environment: environment, process: process))
        return process
    }
}

@MainActor
@Suite("FR-18 ServerLauncher")
struct ServerLauncherTests {
    private static func makeConfig() -> (config: AppConfig, cleanup: () -> Void) {
        let suite = "aglog-server-launcher-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.launcher.\(suite)",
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
        binary: URL? = URL(fileURLWithPath: "/usr/local/bin/aglog"),
        onReady: (() async -> Void)? = nil,
        onStopped: (() async -> Void)? = nil,
        maxStartAttempts: Int = 2,
        readinessDeadline: Duration = .seconds(30),
        pollInterval: Duration = .milliseconds(5),
        childEnvironment: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment }
    ) -> ServerLauncher {
        var remainingPorts = ports
        return ServerLauncher(
            config: config,
            portProvider: {
                remainingPorts.isEmpty ? 49999 : remainingPorts.removeFirst()
            },
            binaryLocator: { binary },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: healthProbe,
            onReady: onReady,
            onStopped: onStopped,
            maxStartAttempts: maxStartAttempts,
            readinessDeadline: readinessDeadline,
            pollInterval: pollInterval,
            childEnvironment: childEnvironment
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

    @Test func startsTokenlessOnTheDynamicPortAndPublishesTheRuntimeEndpoint() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var readyCount = 0
        var probedURLs: [URL] = []
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41001],
            factory: factory,
            healthProbe: { url, token in
                probedURLs.append(url)
                #expect(token == nil, "empty token must not be sent to the health probe")
                return true
            },
            onReady: { readyCount += 1 }
        )
        #expect(launcher.phase == .idle)
        #expect(launcher.isAvailable)

        await launcher.start()

        let spawn = try #require(factory.spawns.first)
        #expect(factory.spawns.count == 1)
        #expect(spawn.binary == URL(fileURLWithPath: "/usr/local/bin/aglog"))
        #expect(spawn.arguments == ["serve", "--port", "41001"])
        #expect(spawn.environment == ProcessInfo.processInfo.environment)
        #expect(probedURLs == [URL(string: "http://127.0.0.1:41001")!])
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:41001"))
        #expect(launcher.phase == .running(pid: spawn.process.processIdentifier, port: 41001))
        #expect(readyCount == 1)
    }

    @Test func customChildEnvironmentReachesTheSpawn() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let environment = [
            "AGLOG_URL": "http://127.0.0.1:6363",
            "AGLOG_TEST_MARKER": "fr18-child-env",
        ]
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41005],
            factory: factory,
            healthProbe: { _, _ in true },
            childEnvironment: { environment }
        )

        await launcher.start()

        #expect(factory.spawns.first?.environment == environment)
    }

    @Test func nonEmptyTokenIsPassedViaTheChildEnvironmentNeverArgv() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.token = "sekret"
        let factory = FakeProcessFactory()
        var probedTokens: [String?] = []
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41002],
            factory: factory,
            healthProbe: { _, token in
                probedTokens.append(token)
                return true
            }
        )

        await launcher.start()

        let spawn = try #require(factory.spawns.first)
        #expect(spawn.arguments == ["serve", "--port", "41002"],
                "the token must never ride argv (world-visible in ps)")
        #expect(spawn.environment["AGLOG_TOKEN"] == "sekret",
                "the token travels to the private serve child via the AGLOG_TOKEN env var")
        #expect(probedTokens == ["sekret"])
    }

    @Test func emptyConfiguredTokenScrubsAStrayAGLOG_TOKENFromTheChildEnvironment() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let stray = [
            "AGLOG_URL": "http://127.0.0.1:6363",
            "AGLOG_TOKEN": "stray-shell-token",
        ]
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41006],
            factory: factory,
            healthProbe: { _, _ in true },
            childEnvironment: { stray }
        )

        await launcher.start()

        let spawn = try #require(factory.spawns.first)
        #expect(spawn.environment["AGLOG_TOKEN"] == nil,
                "an inherited stray AGLOG_TOKEN would make the tokenless serve demand a token the app never sends")
        #expect(!spawn.arguments.contains("--token"))
        #expect(spawn.environment["AGLOG_URL"] == "http://127.0.0.1:6363",
                "the scrub must remove only AGLOG_TOKEN, not the rest of the inherited environment")
    }

    @Test func nonEmptyConfiguredTokenOverridesAStrayAGLOG_TOKENFromTheChildEnvironment() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.token = "sekret"
        let factory = FakeProcessFactory()
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41007],
            factory: factory,
            healthProbe: { _, _ in true },
            childEnvironment: { ["AGLOG_TOKEN": "stray-shell-token"] }
        )

        await launcher.start()

        let spawn = try #require(factory.spawns.first)
        #expect(spawn.environment["AGLOG_TOKEN"] == "sekret",
                "the configured token must win over any stray inherited AGLOG_TOKEN")
        #expect(!spawn.arguments.contains("--token"))
    }

    @Test func configuredBinaryPathWinsOverTheLocator() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.binaryPathOverride = "/opt/aglog/bin/aglog"
        let factory = FakeProcessFactory()
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41003],
            factory: factory,
            healthProbe: { _, _ in true },
            binary: URL(fileURLWithPath: "/should/not/be/used/aglog")
        )

        await launcher.start()

        #expect(factory.spawns.first?.binary == URL(fileURLWithPath: "/opt/aglog/bin/aglog"))
    }

    @Test func missingBinaryFailsWithoutSpawning() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let launcher = Self.makeLauncher(
            config: config,
            ports: [41004],
            factory: factory,
            healthProbe: { _, _ in true },
            binary: nil
        )

        await launcher.start()

        #expect(factory.spawns.isEmpty)
        #expect(launcher.phase == .failed("aglog binary not found — set the path in Settings > Launch"))
        #expect(config.runtimeEndpoint == nil)
    }

    @Test func readinessTimeoutTerminatesAndRetriesWithAFreshPortThenFails() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let first = FakeServerProcess(pid: 501)
        let second = FakeServerProcess(pid: 502)
        factory.queued = [first, second]
        var readyCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [42001, 42002],
            factory: factory,
            healthProbe: { _, _ in false },
            onReady: { readyCount += 1 },
            maxStartAttempts: 2,
            readinessDeadline: .milliseconds(30),
            pollInterval: .milliseconds(2)
        )

        await launcher.start()

        #expect(factory.spawns.count == 2)
        #expect(factory.spawns.map(\.arguments) == [
            ["serve", "--port", "42001"],
            ["serve", "--port", "42002"],
        ])
        #expect(first.terminateCount == 1)
        #expect(second.terminateCount == 1)
        #expect(config.runtimeEndpoint == nil)
        #expect(readyCount == 0)
        guard case .failed(let message) = launcher.phase else {
            Issue.record("expected .failed, got \(launcher.phase)")
            return
        }
        #expect(message.contains("did not become ready"))
        #expect(message.contains("42002"))
    }

    @Test func earlyChildExitOnAttemptOneRetriesAndSucceeds() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        factory.queued = [
            FakeServerProcess(pid: 601, behavior: .exitsImmediately),
            FakeServerProcess(pid: 602, behavior: .running),
        ]
        var readyCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [43001, 43002],
            factory: factory,
            healthProbe: { _, _ in true },
            onReady: { readyCount += 1 }
        )

        await launcher.start()

        #expect(factory.spawns.count == 2)
        #expect(launcher.phase == .running(pid: 602, port: 43002))
        #expect(config.runtimeEndpoint == URL(string: "http://127.0.0.1:43002"))
        #expect(readyCount == 1)
    }

    @Test func stopTerminatesClearsTheEndpointAndAllowsRestart() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [44001, 44002],
            factory: factory,
            healthProbe: { _, _ in true },
            onStopped: { stoppedCount += 1 }
        )
        await launcher.start()
        let firstChild = try #require(factory.spawns.first?.process)

        await launcher.stop()

        #expect(firstChild.terminateCount == 1)
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)
        #expect(stoppedCount == 1)

        await launcher.start()
        #expect(factory.spawns.count == 2)
        #expect(launcher.phase == .running(pid: factory.spawns[1].process.processIdentifier, port: 44002))
    }

    @Test func doubleStopFiresOnStoppedOnlyOnce() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [44011],
            factory: factory,
            healthProbe: { _, _ in true },
            onStopped: { stoppedCount += 1 }
        )
        await launcher.start()

        await launcher.stop()
        await launcher.stop()

        #expect(stoppedCount == 1)
    }

    @Test func stopAfterUnexpectedDeathDoesNotFireOnStoppedAgain() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [44012],
            factory: factory,
            healthProbe: { _, _ in true },
            onStopped: { stoppedCount += 1 }
        )
        await launcher.start()
        let child = try #require(factory.spawns.first?.process)
        child.simulateUnexpectedExit()
        try await waitUntil { stoppedCount == 1 }

        await launcher.stop()

        #expect(stoppedCount == 1)
    }

    @Test func suddenTerminationRemainsDisabledUntilChildActuallyExits() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let child = FakeServerProcess(pid: 702)
        child.terminateLeavesRunning = true
        factory.queued = [child]
        var disableEvents: [Bool] = []
        let launcher = ServerLauncher(
            config: config,
            portProvider: { 47002 },
            binaryLocator: { URL(fileURLWithPath: "/usr/local/bin/aglog") },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: { _, _ in true },
            suddenTermination: { disable in disableEvents.append(disable) },
            maxStartAttempts: 1,
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(5)
        )

        await launcher.start()
        #expect(disableEvents == [true])

        await launcher.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(child.terminateCount == 1)
        #expect(disableEvents == [true], "suppression must not end at the terminate request")

        child.isRunning = false
        try await waitUntil { disableEvents == [true, false] }
    }

    @Test func doubleStartWhileStartingSpawnsOnce() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var healthProbeEntered = false
        var releaseProbe: CheckedContinuation<Bool, Never>?
        let launcher = ServerLauncher(
            config: config,
            portProvider: { 45001 },
            binaryLocator: { URL(fileURLWithPath: "/usr/local/bin/aglog") },
            processFactory: { factory.make(binary: $0, arguments: $1, environment: $2) },
            healthProbe: { _, _ in
                healthProbeEntered = true
                return await withCheckedContinuation { continuation in
                    releaseProbe = continuation
                }
            },
            maxStartAttempts: 2,
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(5)
        )

        let firstStart = Task { await launcher.start() }
        try await waitUntil { healthProbeEntered }
        await launcher.start() // single-flight: must return without spawning
        #expect(factory.spawns.count == 1)
        releaseProbe?.resume(returning: true)
        await firstStart.value

        #expect(factory.spawns.count == 1)
        #expect(launcher.phase == .running(pid: factory.spawns[0].process.processIdentifier, port: 45001))
    }

    @Test func unexpectedChildTerminationClearsTheEndpointAndNotifies() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        var stoppedCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [46001],
            factory: factory,
            healthProbe: { _, _ in true },
            onStopped: { stoppedCount += 1 }
        )
        await launcher.start()
        let child = try #require(factory.spawns.first?.process)

        child.simulateUnexpectedExit()
        try await waitUntil { stoppedCount == 1 }

        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)
        #expect(child.terminateCount == 0, "an already-dead child must not be terminated again")
    }

    @Test func childExitAfterSuccessfulProbeFailsInsteadOfPublishingDeadChild() async throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let factory = FakeProcessFactory()
        let child = FakeServerProcess(pid: 701)
        factory.queued = [child]
        var readyCount = 0
        let launcher = Self.makeLauncher(
            config: config,
            ports: [47001],
            factory: factory,
            healthProbe: { _, _ in
                child.simulateUnexpectedExit()
                return true
            },
            onReady: { readyCount += 1 },
            maxStartAttempts: 1,
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(5)
        )

        await launcher.start()

        #expect(readyCount == 0, "onReady must not fire for a child that exited")
        #expect(config.runtimeEndpoint == nil)
        guard case .failed(let message) = launcher.phase else {
            Issue.record("expected .failed, got \(launcher.phase)")
            return
        }
        #expect(message.contains("exited before becoming ready"))
    }

    @Test func portProbeReturnsARebindableLoopbackPort() throws {
        let port = try PortProbe.freeLoopbackPort()
        #expect(port > 1024)
        #expect(Self.canBindLoopback(port: port), "the returned port must be free and re-bindable")
    }

    private static func canBindLoopback(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                Darwin.bind(fd, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}