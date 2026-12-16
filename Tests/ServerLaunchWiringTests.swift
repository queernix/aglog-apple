import Testing
import Foundation
@testable import Aglog

/// FR-18 source-structure gates (the RecoveryResyncTests `region()`/`code()`
/// discipline): the SwiftUI surfaces cannot be mounted headlessly, so the
/// Start-server wiring is pinned at the source level. Comments are stripped —
/// a `/// …Start server…` note must never satisfy a gate.
@MainActor
@Suite("FR-18 Start-server wiring")
struct ServerLaunchWiringTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Tests/
        .deletingLastPathComponent() // repo root

    private static func source(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    private static func code(_ relativePath: String) throws -> String {
        try source(relativePath)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("/") }
            .joined(separator: "\n")
    }

    private static func region(
        from startAnchor: String,
        to endAnchor: String,
        in source: String
    ) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    // MARK: - Shared banner/error-state components

    @Test func stateBannerAndLibraryErrorStateExposeAnOptionalSecondaryAction() throws {
        let code = try Self.code("App/Views/EmptyErrorStates.swift")
        let banner = try Self.region(from: "struct StateBanner", to: "struct LibraryErrorState", in: code)
        #expect(banner.contains("secondaryActionTitle"))
        #expect(banner.contains("secondaryAction"))
        #expect(banner.contains(".bordered"), "the secondary action is a bordered button")
        let libraryError = try Self.region(from: "struct LibraryErrorState", to: "struct ListSkeleton", in: code)
        #expect(libraryError.contains("secondaryActionTitle"))
        #expect(libraryError.contains("secondaryAction"))
    }

    // MARK: - Library surfaces

    @Test func timelineDisconnectBannerAndFullScreenErrorWireStartServer() throws {
        let code = try Self.code("App/Views/TimelineView.swift")
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
        let banners = try Self.region(from: "private var banners", to: "private func dateText", in: code)
        #expect(banners.contains("secondaryActionTitle"))
        #expect(banners.contains("secondaryAction"))
        let fullScreen = try Self.region(from: "LibraryErrorState(", to: "private var needsProjectState", in: code)
        #expect(fullScreen.contains("secondaryActionTitle"))
        #expect(fullScreen.contains("secondaryAction"))
    }

    @Test func knowledgeDisconnectBannerAndFullScreenErrorsWireStartServer() throws {
        let code = try Self.code("App/Views/KnowledgeView.swift")
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
        let banners = try Self.region(from: "private var banners", to: "struct KnowledgeRow", in: code)
        #expect(banners.contains("secondaryActionTitle"))
        #expect(banners.contains("secondaryAction"))
        // Both full-screen LibraryErrorState sites (per-project + All Projects).
        let first = try Self.region(from: "LibraryErrorState(", to: "private var needsProjectState", in: code)
        #expect(first.contains("secondaryActionTitle"))
        let second = try Self.region(from: "LibraryErrorState(", to: "private var allKnowledgeFirstRunState", in: code)
        #expect(second.contains("secondaryActionTitle"))
    }

    // MARK: - Graph

    @Test func graphDisconnectBannerAndFullScreenErrorWireStartServer() throws {
        let code = try Self.code("App/Views/GraphView.swift")
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
        let banners = try Self.region(from: "private var banners", to: "private func banner(", in: code)
        #expect(banners.contains("secondaryActionTitle"))
        #expect(banners.contains("secondaryAction"))
        let errorState = try Self.region(from: "struct GraphErrorState", to: "struct GraphLoadingSkeleton", in: code)
        #expect(errorState.contains("secondaryActionTitle"))
        #expect(errorState.contains("secondaryAction"))
    }

    // MARK: - Connection + Settings

    @Test func connectionStatusOffersStartServerAlongsideReconnect() throws {
        let code = try Self.code("App/Views/ConnectionView.swift")
        let status = try Self.region(from: "private var statusSection", to: "private var graphSection", in: code)
        #expect(status.contains("Reconnect"))
        #expect(status.contains("startServerControl"))
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
    }

    @Test func settingsLaunchSectionShowsPhaseAndStartStopControls() throws {
        let code = try Self.code("App/Views/SettingsView.swift")
        let launch = try Self.region(from: "Section(\"Launch\")", to: "Section(\"Default time window\")", in: code)
        #expect(launch.contains("\"Start server\""))
        #expect(launch.contains("\"Stop\""))
        #expect(launch.contains("phase"))
        #expect(code.contains("CopyableMessageText"), "the failed message renders verbatim and copyable")
    }

    // MARK: - App scene + process lifecycle

    @Test func appSceneWiresTheLauncherEnvironmentAndCallbacks() throws {
        let code = try Self.code("App/AglogApp.swift")
        #expect(code.contains("onReady"))
        #expect(code.contains("onStopped"))
        #expect(code.contains(".environment(launcher)"))
        #expect(code.contains("willTerminateNotification"),
                "the launching app must terminate its child before exit (Apple-documented requirement)")
        #expect(code.contains("disableSuddenTermination()"))
        #expect(code.contains("enableSuddenTermination()"))
    }

    @Test func launcherOwnsTheChildLifecycleAndRuntimeEndpoint() throws {
        let code = try Self.code("App/Support/ServerLauncher.swift")
        #expect(code.contains("runtimeEndpoint"))
        #expect(code.contains("terminationHandler"))
        #expect(code.contains("ProcessInfo.processInfo.environment"))
        #expect(code.contains("--token"))
        #expect(code.contains("maxStartAttempts"))
        #expect(code.contains("readinessDeadline"))
        #expect(code.contains("SIGKILL"), "a child that ignores SIGTERM is escalated")
        #expect(code.contains("Application Support"), "the production factory owns the child's cwd")
    }

    @Test func appConfigDeclaresTheRuntimeEndpointWithoutPersistingIt() throws {
        let code = try Self.code("App/Support/AppConfig.swift")
        #expect(code.contains("var runtimeEndpoint: URL?"))
        #expect(code.contains("var effectiveBaseURL: URL?"))
        let runtime = try Self.region(from: "var runtimeEndpoint", to: "var effectiveBaseURL", in: code)
        #expect(!runtime.contains("UserDefaults"), "runtimeEndpoint must never be persisted")
        #expect(!runtime.contains("defaults.set"))
    }
}