import Foundation
import Observation

/// FR-18 "Start server": the child-process seam. The launcher drives this
/// protocol; the production wrapper owns a `Process`, tests inject a
/// controllable fake (no real spawn, no real Application Support directory).
@MainActor
protocol ServerProcess: AnyObject {
    var isRunning: Bool { get }
    var processIdentifier: Int32 { get }
    func run() throws
    func terminate()
    var terminationHandler: (() -> Void)? { get set }
}

/// `(binary, arguments, environment)` — the complete spawn description.
/// The production factory adds the child's working directory; tests record
/// these three values and never touch the real one.
typealias ServerProcessFactory = @MainActor (
    _ binary: URL,
    _ arguments: [String],
    _ environment: [String: String]
) -> any ServerProcess

#if os(macOS)
import AppKit
import Darwin

/// FR-18: launches the app's OWN private `aglog serve` child on demand.
///
/// - Dynamic loopback port (user-directed 2026-12-10): `PortProbe` asks the
///   OS for a free 127.0.0.1 port, so the child never collides with — and
///   never rewrites — the user's configured Base URL. The configured URL may
///   point at any other server; while the child runs it is shadowed by
///   `AppConfig.runtimeEndpoint`, and Stop/child-death restores it.
/// - Token mirrored at launch via the child environment: the configured
///   token is passed to the private serve child as `AGLOG_TOKEN` — never
///   argv, which is world-visible in `ps` (user-directed 2026-12-22). When
///   the configured token is empty (the spec §2 loopback default is
///   tokenless) any inherited `AGLOG_TOKEN` is explicitly REMOVED from the
///   child environment: the child inherits the user's shell environment, and
///   a stray `AGLOG_TOKEN` there would otherwise make the tokenless private
///   serve demand a token the app never sends (401s). Changing the token
///   while the private server runs requires Stop/Start (v1).
/// - The child inherits the user's normal environment, so it reads the same
///   aglog config/graph as their CLI — deliberate.
/// - Quit cleanup (Apple-documented requirement): the launching app must
///   terminate its child before exit. The launcher registers for
///   `NSApplication.willTerminateNotification` and brackets the child's
///   lifetime with sudden-termination suppression so the OS cannot kill the
///   app without notice and orphan the child.
@MainActor
@Observable
final class ServerLauncher {
    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case running(pid: Int32, port: Int)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    let config: AppConfig
    var isAvailable: Bool { true }

    // Injectable seams (tests replace every one of these).
    var portProvider: () throws -> Int
    var binaryLocator: () -> URL?
    var processFactory: ServerProcessFactory
    var healthProbe: (URL, String?) async -> Bool
    var onReady: (() async -> Void)?
    var onStopped: (() async -> Void)?
    var maxStartAttempts: Int
    var readinessDeadline: Duration
    var pollInterval: Duration
    /// The child's environment. Production inherits the user's normal aglog
    /// environment (same graph as their CLI); tests can point it at an
    /// isolated stack, mirroring LiveConnectionTests' childEnvironment.
    var childEnvironment: () -> [String: String]
    /// Injectable sudden-termination control: true = disable (suppress),
    /// false = enable. Defaults to AppProcessLifetime in production.
    var suddenTermination: (Bool) -> Void

    private var child: (any ServerProcess)?
    private var willTerminateObserver: NSObjectProtocol?
    private var suddenTerminationDisabled = false
    /// Identity set of spawned children whose exit has not yet been observed.
    private var liveChildren: Set<ObjectIdentifier> = []
    /// Strong ownership for the same live children (the monitor also captures
    /// its child strongly, so a wrapper cannot deallocate before escalation).
    private var liveChildProcesses: [ObjectIdentifier: any ServerProcess] = [:]
    /// Identity set preventing duplicate escalation monitors for one child.
    private var monitoredChildren: Set<ObjectIdentifier> = []
    /// Set when the current child's termination callback arrives during
    /// `.starting`; checked synchronously before publishing `.running`.
    private var childDidExit = false
    /// Bumped by stop() so an in-flight start() can abandon cleanly instead
    /// of spawning/retrying after the user asked for a stop.
    private var lifecycleEpoch = 0
    /// Set by quit cleanup. A start() suspended in a readiness probe must
    /// not resume into another spawn or publish `.running` after the app has
    /// begun terminating (the child has already been killed at that point).
    private var isTerminating = false
    /// The center the quit observer is registered on. Production uses
    /// `.default`; tests inject a private center so posting
    /// `NSApplication.willTerminateNotification` cannot disturb other
    /// launchers running concurrently in the same test process.
    private let notificationCenter: NotificationCenter

    init(
        config: AppConfig,
        portProvider: @escaping () throws -> Int = PortProbe.freeLoopbackPort,
        binaryLocator: @escaping () -> URL? = { ServerBinaryLocator.locate() },
        processFactory: ServerProcessFactory? = nil,
        healthProbe: ((URL, String?) async -> Bool)? = nil,
        suddenTermination: ((Bool) -> Void)? = nil,
        onReady: (() async -> Void)? = nil,
        onStopped: (() async -> Void)? = nil,
        maxStartAttempts: Int = 2,
        readinessDeadline: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(200),
        childEnvironment: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        notificationCenter: NotificationCenter = .default
    ) {
        self.config = config
        self.portProvider = portProvider
        self.binaryLocator = binaryLocator
        self.processFactory = processFactory ?? Self.productionProcessFactory
        self.healthProbe = healthProbe ?? Self.productionHealthProbe
        self.suddenTermination = suddenTermination ?? { disable in
            if disable {
                AppProcessLifetime.disableSuddenTermination()
            } else {
                AppProcessLifetime.enableSuddenTermination()
            }
        }
        self.onReady = onReady
        self.onStopped = onStopped
        self.maxStartAttempts = maxStartAttempts
        self.readinessDeadline = readinessDeadline
        self.pollInterval = pollInterval
        self.childEnvironment = childEnvironment
        self.notificationCenter = notificationCenter
        registerQuitCleanup()
    }

    // MARK: - Start / stop

    /// Single-flight: a second call while `.starting` (or a call while
    /// `.running`) is a no-op. Up to `maxStartAttempts` attempts, each with a
    /// FRESH dynamic port; a child that exits early or never answers `/meta`
    /// is terminated before the retry.
    func start() async {
        guard !isTerminating else { return }
        switch phase {
        case .idle, .failed:
            break
        case .starting, .running:
            return
        }
        lifecycleEpoch += 1
        let epoch = lifecycleEpoch
        phase = .starting

        // Binary resolution: configured path first, then the GUI-PATH probe.
        guard let binary = config.configuredBinaryURL ?? binaryLocator() else {
            config.runtimeEndpoint = nil
            phase = .failed("aglog binary not found — set the path in Settings > Launch")
            return
        }
        let token = config.token
        let attempts = max(1, maxStartAttempts)

        for attempt in 1...attempts {
            guard !isTerminating, epoch == lifecycleEpoch else { return }

            let port: Int
            do {
                guard let allocated = try allocatePortAvoidingConfiguredServer() else {
                    config.runtimeEndpoint = nil
                    let configuredPort = config.baseURL?.port.map(String.init) ?? "unknown"
                    phase = .failed("Could not allocate a loopback port different from the configured server port \(configuredPort) after 6 attempts")
                    return
                }
                port = allocated
            } catch {
                config.runtimeEndpoint = nil
                phase = .failed("Could not allocate a loopback port: \(error)")
                return
            }

            let arguments = ["serve", "--port", String(port)]
            // The token rides the child's environment, never argv (world-visible
            // in `ps`). An empty configured token must scrub any inherited
            // AGLOG_TOKEN: a stray one would make the tokenless private serve
            // demand a token the app never sends.
            var environment = childEnvironment()
            if token.isEmpty {
                environment.removeValue(forKey: "AGLOG_TOKEN")
            } else {
                environment["AGLOG_TOKEN"] = token
            }

            let child = processFactory(binary, arguments, environment)
            childDidExit = false
            self.child = child
            child.terminationHandler = { [weak self, weak child] in
                guard let self, let child else { return }
                self.noteChildExited(child)
            }
            registerLiveChild(child)
            do {
                try child.run()
            } catch {
                child.terminationHandler = nil
                self.child = nil
                removeLiveChild(child)
                let message = "aglog serve failed to launch: \(error.localizedDescription)"
                if attempt < attempts { continue }
                config.runtimeEndpoint = nil
                phase = .failed(message)
                return
            }

            let url = URL(string: "http://127.0.0.1:\(port)")!
            let probeToken = token.isEmpty ? nil : token
            let ready = await waitUntilReady(child: child, url: url, token: probeToken)
            guard !isTerminating, epoch == lifecycleEpoch else { return }

            if ready && child.isRunning && !childDidExit {
                config.runtimeEndpoint = url
                phase = .running(pid: child.processIdentifier, port: port)
                await onReady?()
                return
            }

            let reason = (child.isRunning && !childDidExit)
                ? "did not become ready within \(readinessDeadline)"
                : "exited before becoming ready"
            let message = failureMessage(reason: reason, port: port, token: token, child: child)
            if child.isRunning {
                child.terminate()
                monitorChild(child)
            } else {
                noteChildExited(child)
            }
            self.child = nil

            if attempt == attempts {
                config.runtimeEndpoint = nil
                phase = .failed(message)
                return
            }
            // Attempts remain: loop with a FRESH port (the close-then-spawn
            // race means the old port may already be gone).
        }
    }

    /// The dynamic port must never equal the configured server's port: the
    /// private child shadows the configured Base URL while it runs, and a
    /// matching port would make Stop/child-death restore the same endpoint
    /// instead of the user's server. Re-roll up to five times after the
    /// initial probe; nil means every candidate collided.
    private func allocatePortAvoidingConfiguredServer() throws -> Int? {
        let configuredPort = config.baseURL?.port
        var candidate = try portProvider()
        guard configuredPort != nil else { return candidate }
        if candidate != configuredPort { return candidate }
        for _ in 0..<5 {
            candidate = try portProvider()
            if candidate != configuredPort { return candidate }
        }
        return nil
    }

    /// Terminates the child (SIGTERM, escalating to SIGKILL after ~5 s),
    /// returns to `.idle`, and clears the runtime endpoint so the user's
    /// persisted Base URL resumes.
    func stop() async {
        lifecycleEpoch += 1
        let hadChild = self.child != nil
        let child = self.child
        self.child = nil
        if let child {
            if child.isRunning {
                child.terminate()
                monitorChild(child)
            } else {
                noteChildExited(child)
            }
        }
        config.runtimeEndpoint = nil
        phase = .idle
        if hadChild {
            await onStopped?()
        }
    }

    // MARK: - Child lifecycle

    private enum ProbeRaceResult: Sendable {
        case completed(Bool)
        case timedOut
        case cancelled
    }

    /// Race one health probe against the attempt's REMAINING deadline. The
    /// loser is cancelled; the production probe is URLSession-based and
    /// cancellation-cooperative, so a slow `/meta` cannot stretch the
    /// readiness deadline (URLSession's own default is 60 s).
    private func probeWithinDeadline(
        url: URL,
        token: String?,
        deadline: ContinuousClock.Instant
    ) async -> ProbeRaceResult {
        return await withTaskGroup(of: ProbeRaceResult.self) { group in
            let probeTask = Task { @MainActor in
                await self.healthProbe(url, token)
            }
            group.addTask {
                await withTaskCancellationHandler {
                    .completed(await probeTask.value)
                } onCancel: {
                    probeTask.cancel()
                }
            }
            group.addTask {
                do {
                    let remaining = ContinuousClock().now.duration(to: deadline)
                    if remaining > .zero {
                        try await Task.sleep(for: remaining)
                    }
                    return .timedOut
                } catch {
                    return .cancelled
                }
            }
            while let result = await group.next() {
                switch result {
                case .completed, .timedOut:
                    group.cancelAll()
                    return result
                case .cancelled:
                    group.cancelAll()
                    return .cancelled
                }
            }
            return .cancelled
        }
    }

    private func waitUntilReady(
        child: any ServerProcess,
        url: URL,
        token: String?
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: readinessDeadline)
        while !Task.isCancelled {
            if !child.isRunning { return false }
            let now = clock.now
            if now >= deadline { return false }
            switch await probeWithinDeadline(url: url, token: token, deadline: deadline) {
            case .completed(true):
                return true
            case .completed(false):
                break
            case .timedOut, .cancelled:
                return false
            }
            let remainingAfterProbe = clock.now.duration(to: deadline)
            if remainingAfterProbe <= .zero { return false }
            try? await Task.sleep(for: min(pollInterval, remainingAfterProbe))
        }
        return false
    }

    /// Unexpected child death while `.running`: return to `.idle` (the user
    /// can Start again; the configured Base URL resumes immediately) and
    /// notify the app so it re-probes. Documented choice: `.idle`, not
    /// `.failed` — the child is gone, there is nothing to retry automatically.
    private func handleUnexpectedTermination(of child: any ServerProcess) {
        guard self.child === child else { return }
        guard case .running = phase else { return }
        self.child = nil
        config.runtimeEndpoint = nil
        phase = .idle
        Task { await onStopped?() }
    }

    private func failureMessage(
        reason: String,
        port: Int,
        token: String,
        child: any ServerProcess
    ) -> String {
        var message = "aglog serve \(reason) (port \(port))"
        if let tail = (child as? StderrProviding)?.stderrTail {
            var text = tail.trimmingCharacters(in: .whitespacesAndNewlines)
            // The token is a secret: never echo it into a failure message,
            // even if the child wrote its argv to stderr. Very short
            // tokens are not redacted — replacing every "a" (for example)
            // would shred the diagnostic without protecting a real secret.
            if token.count >= 6 {
                text = text.replacingOccurrences(of: token, with: "<redacted>")
            }
            if !text.isEmpty {
                message += "\n" + text
            }
        }
        return message
    }

    /// Escalation monitor armed at a TERMINATE REQUEST (never at spawn, so a
    /// healthy long-running server is not killed). Captures the child
    /// STRONGLY, polls ~50 ms, sends SIGKILL to the real pid at ~5 s, and
    /// stops watching at ~6 s. A second arm for the same child while this
    /// monitor is active is ignored; the live-child registry keeps ownership
    /// until the termination callback arrives.
    private func monitorChild(_ child: any ServerProcess) {
        let id = ObjectIdentifier(child)
        guard monitoredChildren.insert(id).inserted else { return }
        Task { @MainActor [weak self, child] in
            defer { self?.monitoredChildren.remove(id) }
            let clock = ContinuousClock()
            let started = clock.now
            var sentKill = false
            while true {
                if !child.isRunning {
                    self?.noteChildExited(child)
                    return
                }
                let elapsed = started.duration(to: clock.now)
                if !sentKill && elapsed >= .seconds(5) {
                    (child as? ProcessServerProcess)?.forceKill()
                    sentKill = true
                }
                if elapsed >= .seconds(6) {
                    if !child.isRunning {
                        self?.noteChildExited(child)
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func registerLiveChild(_ child: any ServerProcess) {
        let id = ObjectIdentifier(child)
        liveChildren.insert(id)
        liveChildProcesses[id] = child
        updateSuddenTermination()
    }

    private func removeLiveChild(_ child: any ServerProcess) {
        let id = ObjectIdentifier(child)
        liveChildProcesses[id] = nil
        if liveChildren.remove(id) != nil {
            updateSuddenTermination()
        }
    }

    /// Idempotent exit observation used by both the termination handler and
    /// the monitor. A stale child exiting after a new child started must not
    /// disturb the new child's bracket or phase.
    private func noteChildExited(_ child: any ServerProcess) {
        guard !child.isRunning else { return }
        removeLiveChild(child)
        guard self.child === child else { return }
        childDidExit = true
        handleUnexpectedTermination(of: child)
    }

    // MARK: - Sudden termination bracket

    /// Suppression is driven by the live-child set, not by individual stop
    /// requests: it remains disabled while ANY child is alive and is enabled
    /// only when the last child's exit is observed.
    private func updateSuddenTermination() {
        if liveChildren.isEmpty {
            guard suddenTerminationDisabled else { return }
            suddenTermination(false)
            suddenTerminationDisabled = false
        } else {
            guard !suddenTerminationDisabled else { return }
            suddenTermination(true)
            suddenTerminationDisabled = true
        }
    }

    // MARK: - Quit cleanup

    private func registerQuitCleanup() {
        willTerminateObserver = AppProcessLifetime.observeWillTerminate(notificationCenter: notificationCenter) { [weak self] in
            self?.terminateChildForApplicationExit()
        }
    }

    /// Synchronous — `applicationWillTerminate` semantics: the child must be
    /// gone before this process exits, or it is orphaned. SIGTERM is followed
    /// by a bounded poll and a real SIGKILL for anything still alive.
    private func terminateChildForApplicationExit() {
        isTerminating = true
        lifecycleEpoch += 1
        config.runtimeEndpoint = nil
        let children = Array(liveChildProcesses.values)
        self.child = nil
        guard !children.isEmpty else { return }

        for child in children {
            child.terminationHandler = nil
        }
        for child in children where child.isRunning {
            child.terminate()
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            if !children.contains(where: { $0.isRunning }) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }

        for child in children where child.isRunning {
            (child as? ProcessServerProcess)?.forceKill()
        }
        for child in children {
            removeLiveChild(child)
        }
    }

    // MARK: - Production seams

    private static func productionHealthProbe(url: URL, token: String?) async -> Bool {
        (try? await ApiClient(baseURL: url, token: token).meta()) != nil
    }

    /// The ONLY place the child's working directory is created: tests inject a
    /// fake factory and must never touch the real Application Support tree.
    private static func productionProcessFactory(
        binary: URL,
        arguments: [String],
        environment: [String: String]
    ) -> any ServerProcess {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library", directoryHint: .isDirectory)
            .appending(path: "Application Support", directoryHint: .isDirectory)
            .appending(path: "Aglog", directoryHint: .isDirectory)
            .appending(path: "server", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ProcessServerProcess(
            binary: binary,
            arguments: arguments,
            environment: environment,
            currentDirectory: directory
        )
    }
}

/// Optional diagnostics surface: the production wrapper exposes its stderr
/// ring buffer; fakes do not (their failure messages simply have no tail).
@MainActor
private protocol StderrProviding: AnyObject {
    var stderrTail: String { get }
}

/// A small bounded stderr capture (last 4 KiB) for honest failure messages.
/// Lock-protected because `FileHandle.readabilityHandler` runs off-main.
private final class StderrRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var data = Data()

    init(capacity: Int = 4096) {
        self.capacity = capacity
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        if data.count > capacity {
            data.removeFirst(data.count - capacity)
        }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Production `ServerProcess`: one `Process` running `aglog serve`.
@MainActor
final class ProcessServerProcess: ServerProcess, StderrProviding {
    private let process = Process()
    private let stderrPipe = Pipe()
    private let stderrBuffer = StderrRingBuffer()
    var terminationHandler: (() -> Void)?

    init(binary: URL, arguments: [String], environment: [String: String], currentDirectory: URL) {
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = currentDirectory
        process.standardError = stderrPipe
    }

    var isRunning: Bool { process.isRunning }
    var processIdentifier: Int32 { process.processIdentifier }
    var stderrTail: String { stderrBuffer.text }

    func run() throws {
        let buffer = stderrBuffer
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            buffer.append(data)
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.terminationHandler?()
            }
        }
        try process.run()
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    func forceKill() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        kill(pid, SIGKILL)
    }
}
#else
/// Universal-target stub: same API, no process spawning. `isAvailable` is
/// false so every Start-server affordance hides itself.
@MainActor
@Observable
final class ServerLauncher {
    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case running(pid: Int32, port: Int)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    let config: AppConfig
    var isAvailable: Bool { false }

    var portProvider: () throws -> Int
    var binaryLocator: () -> URL?
    var processFactory: ServerProcessFactory
    var healthProbe: (URL, String?) async -> Bool
    var onReady: (() async -> Void)?
    var onStopped: (() async -> Void)?
    var maxStartAttempts: Int
    var readinessDeadline: Duration
    var pollInterval: Duration
    var childEnvironment: () -> [String: String]
    var suddenTermination: (Bool) -> Void

    init(
        config: AppConfig,
        portProvider: @escaping () throws -> Int = PortProbe.freeLoopbackPort,
        binaryLocator: @escaping () -> URL? = { ServerBinaryLocator.locate() },
        processFactory: ServerProcessFactory? = nil,
        healthProbe: ((URL, String?) async -> Bool)? = nil,
        suddenTermination: ((Bool) -> Void)? = nil,
        onReady: (() async -> Void)? = nil,
        onStopped: (() async -> Void)? = nil,
        maxStartAttempts: Int = 2,
        readinessDeadline: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(200),
        childEnvironment: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment },
        notificationCenter: NotificationCenter = .default
    ) {
        self.config = config
        self.portProvider = portProvider
        self.binaryLocator = binaryLocator
        self.processFactory = processFactory ?? { _, _, _ in StubServerProcess() }
        self.healthProbe = healthProbe ?? { _, _ in false }
        self.suddenTermination = suddenTermination ?? { _ in }
        self.onReady = onReady
        self.onStopped = onStopped
        self.maxStartAttempts = maxStartAttempts
        self.readinessDeadline = readinessDeadline
        self.pollInterval = pollInterval
        self.childEnvironment = childEnvironment
    }

    func start() async {}
    func stop() async {}
}

@MainActor
private final class StubServerProcess: ServerProcess {
    var isRunning = false
    var processIdentifier: Int32 = 0
    var terminationHandler: (() -> Void)?
    func run() throws {}
    func terminate() {}
}
#endif