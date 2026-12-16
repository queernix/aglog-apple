import Testing
import Foundation
import AppKit
import Darwin
@testable import Aglog

/// FR-18 live verification: the REAL launcher, REAL `PortProbe`, REAL
/// `Process` spawn, and REAL `/meta` readiness probe against a real
/// `aglog serve` on a dynamic loopback port. The child inherits the user's
/// normal aglog environment (the production default) and the test performs
/// NO graph writes — only `/meta` — so it is safe on a dev host. Skips
/// vacuously when no `aglog` binary is installed (CI-safe), matching the
/// LiveConnectionTests discipline.
@MainActor
@Suite("Live ServerLauncher", .serialized)
struct LiveServerLauncherTests {
    @Test func realLauncherSpawnsRealServerAndStopsIt() async throws {
        guard let binary = ServerBinaryLocator.locate() else {
            print("[live] SKIPPED: no aglog binary")
            return
        }

        let suiteName = "aglog-live-launcher-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.live-launcher.\(suiteName)",
            persist: { _ in },
            removeSecret: {}
        )

        var stoppedCount = 0
        let launcher = ServerLauncher(
            config: config,
            binaryLocator: { binary }
        )
        launcher.onStopped = { stoppedCount += 1 }

        await launcher.start()

        guard case .running(let pid, let port) = launcher.phase else {
            Issue.record("expected .running, got \(launcher.phase)")
            await launcher.stop()
            return
        }
        #expect(pid > 0)
        #expect(port > 1024)
        let endpoint = URL(string: "http://127.0.0.1:\(port)")!
        #expect(config.runtimeEndpoint == endpoint)

        do {
            let meta = try await ApiClient(baseURL: endpoint, token: nil).meta()
            #expect(meta.product == "aglog")
        } catch {
            await launcher.stop()
            throw error
        }

        await launcher.stop()
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)
        #expect(stoppedCount == 1)

        // The child must really be gone: poll kill(pid, 0) for ESRCH for up
        // to ~6 s (the launcher's SIGTERM→SIGKILL escalation window).
        var childGone = false
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            errno = 0
            let result = kill(pid, 0)
            if result != 0 && errno == ESRCH {
                childGone = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(childGone, "child pid \(pid) still exists after stop")
    }

    @Test func sigtermIgnoringChildIsKilledOnStop() async throws {
        let suiteName = "aglog-live-launcher-sigkill-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "aglog-launcher-sigkill-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var cleanupPID: Int32 = 0
        defer {
            if cleanupPID > 0 {
                errno = 0
                if kill(cleanupPID, 0) == 0 {
                    kill(cleanupPID, SIGKILL)
                }
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.live-launcher.\(suiteName)",
            persist: { _ in },
            removeSecret: {}
        )
        let launcher = ServerLauncher(
            config: config,
            binaryLocator: { URL(fileURLWithPath: "/bin/sh") },
            processFactory: { binary, _, environment in
                ProcessServerProcess(
                    binary: binary,
                    arguments: ["-c", "trap '' TERM; while :; do sleep 1; done"],
                    environment: environment,
                    currentDirectory: tempDirectory
                )
            },
            healthProbe: { _, _ in true },
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(10)
        )

        await launcher.start()
        guard case .running(let pid, _) = launcher.phase else {
            Issue.record("expected .running, got \(launcher.phase)")
            return
        }
        #expect(pid > 0)
        cleanupPID = pid

        // Give /bin/sh time to install its TERM trap before stop().
        try await Task.sleep(for: .milliseconds(500))
        await launcher.stop()
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)

        var childGone = false
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline {
            errno = 0
            let result = kill(pid, 0)
            if result != 0 && errno == ESRCH {
                childGone = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(childGone, "TERM-ignoring child pid \(pid) still exists after stop")
    }

    @Test func sigtermIgnoringChildIsKilledWhenStoppedAfterSpawnMonitorWindow() async throws {
        let suiteName = "aglog-live-launcher-late-sigkill-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "aglog-launcher-late-sigkill-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var cleanupPID: Int32 = 0
        defer {
            if cleanupPID > 0 {
                errno = 0
                if kill(cleanupPID, 0) == 0 {
                    kill(cleanupPID, SIGKILL)
                }
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.live-launcher.\(suiteName)",
            persist: { _ in },
            removeSecret: {}
        )
        let launcher = ServerLauncher(
            config: config,
            binaryLocator: { URL(fileURLWithPath: "/bin/sh") },
            processFactory: { binary, _, environment in
                ProcessServerProcess(
                    binary: binary,
                    arguments: ["-c", "trap '' TERM; while :; do sleep 1; done"],
                    environment: environment,
                    currentDirectory: tempDirectory
                )
            },
            healthProbe: { _, _ in true },
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(10)
        )

        await launcher.start()
        guard case .running(let pid, let port) = launcher.phase else {
            Issue.record("expected .running, got \(launcher.phase)")
            return
        }
        #expect(pid > 0)
        cleanupPID = pid

        // Outlast the old spawn-time monitor's 6-second window.
        try await Task.sleep(for: .seconds(7))
        #expect(launcher.phase == .running(pid: pid, port: port),
                "a healthy private server must not be killed while it is running")
        errno = 0
        #expect(kill(pid, 0) == 0, "child must still be alive before the terminate request")

        await launcher.stop()
        #expect(launcher.phase == .idle)
        #expect(config.runtimeEndpoint == nil)

        var childGone = false
        let deadline = Date().addingTimeInterval(7)
        while Date() < deadline {
            errno = 0
            let result = kill(pid, 0)
            if result != 0 && errno == ESRCH {
                childGone = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(childGone, "late-stopped TERM-ignoring child pid \(pid) still exists after stop")
    }

    /// FR-18 follow-up (FIX 1): quit cleanup must kill a real
    /// TERM-ignoring child even when the start/readiness path is not
    /// involved. A private notification center keeps the test isolated
    /// from other launchers in the same test process; the production
    /// observer still uses `NotificationCenter.default` (source-gated in
    /// ServerLaunchWiringTests).
    @Test func willTerminateNotificationKillsTermIgnoringChild() async throws {
        let suiteName = "aglog-live-launcher-will-terminate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appending(path: "aglog-launcher-will-terminate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        var cleanupPID: Int32 = 0
        defer {
            if cleanupPID > 0 {
                errno = 0
                if kill(cleanupPID, 0) == 0 {
                    kill(cleanupPID, SIGKILL)
                }
            }
            try? FileManager.default.removeItem(at: tempDirectory)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.live-launcher.\(suiteName)",
            persist: { _ in },
            removeSecret: {}
        )
        let notificationCenter = NotificationCenter()
        let launcher = ServerLauncher(
            config: config,
            binaryLocator: { URL(fileURLWithPath: "/bin/sh") },
            processFactory: { binary, _, environment in
                ProcessServerProcess(
                    binary: binary,
                    arguments: ["-c", "trap '' TERM; while :; do sleep 1; done"],
                    environment: environment,
                    currentDirectory: tempDirectory
                )
            },
            healthProbe: { _, _ in true },
            readinessDeadline: .seconds(30),
            pollInterval: .milliseconds(10),
            notificationCenter: notificationCenter
        )

        await launcher.start()
        guard case .running(let pid, _) = launcher.phase else {
            Issue.record("expected .running, got \(launcher.phase)")
            return
        }
        #expect(pid > 0)
        cleanupPID = pid

        // Let /bin/sh install its TERM trap before the quit notification.
        try await Task.sleep(for: .milliseconds(500))
        notificationCenter.post(
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        #expect(config.runtimeEndpoint == nil)

        var childGone = false
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            errno = 0
            let result = kill(pid, 0)
            if result != 0 && errno == ESRCH {
                childGone = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(childGone, "TERM-ignoring child pid \(pid) survived willTerminateNotification")
    }
}
