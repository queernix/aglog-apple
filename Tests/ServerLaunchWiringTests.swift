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
        #expect(libraryError.contains("launchStatus"))
        #expect(libraryError.contains("ServerLaunchStatusView"))
    }

    @Test func sharedLauncherStatusViewRendersStartingAndFailedPhases() throws {
        let code = try Self.code("App/Views/EmptyErrorStates.swift")
        let status = try Self.region(
            from: "struct ServerLaunchStatusView",
            to: "struct StateBanner",
            in: code
        )
        #expect(status.contains("case .starting"))
        #expect(status.contains("ProgressView"))
        #expect(status.contains("case .failed"))
        #expect(status.contains("CopyableMessageText"))
        let banner = try Self.region(from: "struct StateBanner", to: "struct LibraryErrorState", in: code)
        #expect(banner.contains("launchStatus"))
        #expect(banner.contains("ServerLaunchStatusView"))
    }

    // MARK: - Library surfaces

    @Test func timelineDisconnectBannerAndFullScreenErrorWireStartServer() throws {
        let code = try Self.code("App/Views/TimelineView.swift")
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
        let banners = try Self.region(from: "private var banners", to: "private func dateText", in: code)
        #expect(banners.contains("secondaryActionTitle"))
        #expect(banners.contains("secondaryAction"))
        #expect(banners.contains("launchStatus"))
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
        #expect(banners.contains("launchStatus"))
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
        #expect(banners.contains("launchStatus"))
        let bannerHelper = try Self.region(from: "private func banner(", to: "private var canvasBody", in: code)
        #expect(bannerHelper.contains("launchStatus"))
        #expect(bannerHelper.contains("StateBanner("))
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
        #expect(status.contains("ServerLaunchStatusView"))
        #expect(code.contains("\"Start server\""))
        #expect(code.contains("launcher.phase"))
    }

    @Test func settingsLaunchSectionShowsPhaseAndStartStopControls() throws {
        let code = try Self.code("App/Views/SettingsView.swift")
        let launch = try Self.region(
            from: "TextField(\"Binary path",
            to: "Section(\"Default time window\")",
            in: code
        )
        #expect(launch.contains("\"Start server\""))
        #expect(launch.contains("\"Stop\""))
        #expect(launch.contains("phase"))
        #expect(launch.contains("canStopServer"))
        #expect(launch.contains(".disabled(!canStopServer)"))
        #expect(launch.contains("truncationMode(.middle)"),
                "long paths degrade head…tail instead of truncating the filename away")
        #expect(code.contains("CopyableMessageText"), "the failed message renders verbatim and copyable")
        let stopGate = try Self.region(
            from: "private var canStopServer",
            to: "private struct LaunchStatusRow",
            in: code
        )
        #expect(stopGate.contains("case .starting, .running"))
        #expect(stopGate.contains("return true"))
    }

    @Test func settingsLaunchWiresNativeBinaryPicker() throws {
        let code = try Self.code("App/Views/SettingsView.swift")
        let launch = try Self.region(
            from: "TextField(\"Binary path",
            to: "Section(\"Default time window\")",
            in: code
        )
        #expect(launch.contains("NSOpenPanel()"), "the picker is the native AppKit panel")
        #expect(launch.contains("canChooseFiles = true"))
        #expect(launch.contains("canChooseDirectories = false"))
        #expect(launch.contains("allowsMultipleSelection = false"))
        #expect(launch.contains("runModal()"))
        #expect(launch.contains("binaryPathOverride = url.path"),
                "the chosen file's path replaces the override")
        #expect(launch.contains("BinaryPickerStartDirectory.resolve"),
                "the panel opens at the helper's resolved start directory")
        #expect(launch.contains("panel.delegate"),
                "the panel delegates its enable decisions")
        #expect(launch.contains("BinaryPickerExecutableFilter"),
                "…to the executables-only filter type (directories navigable, files executable-only)")
        #expect(launch.contains("\"settings.binaryPathField\""))
        #expect(launch.contains("\"settings.binaryChooseButton\""))
        #expect(launch.contains("prompt: Text(\"auto-probe\")"),
                "the auto-probe hint rides the field prompt (macOS Form renders it as in-field placeholder), not a detached row")
        #expect(!launch.contains("Empty = auto-probe"),
                "the 'Empty = ' prefix is gone — the placeholder state itself says when auto-probe applies")
        #expect(code.contains("#if os(macOS)"), "the AppKit picker is macOS-only")
        let macGuard = try Self.region(from: "#if os(macOS)", to: "#endif", in: String(launch))
        #expect(macGuard.contains("Choose"), "the Choose button is inside the macOS guard")
        #expect(macGuard.contains("NSOpenPanel()"), "the panel code is inside the macOS guard")
    }

    @Test func settingsLaunchFooterDocumentsEnvironmentAndCrashOrphanRisk() throws {
        let code = try Self.code("App/Views/SettingsView.swift")
        let launch = try Self.region(from: "Text(\"Launch\")", to: "Section(\"Default time window\")", in: code)
        #expect(launch.contains("inherits the app's environment"))
        #expect(launch.contains("system environment"))
        #expect(launch.contains("shell profile"))
        #expect(launch.contains("force-quit"))
        #expect(launch.contains("may keep running"))
        #expect(launch.contains(".font(.caption)"))
    }

    // MARK: - App scene + process lifecycle

    @Test func appSceneWiresTheLauncherEnvironmentAndCallbacks() throws {
        let code = try Self.code("App/AglogApp.swift")
        #expect(code.contains("onReady"))
        #expect(code.contains("onStopped"))
        #expect(code.contains("resyncAfterEndpointChange()"))
        #expect(code.contains("resyncGraphSurface"))
        #expect(code.contains("resyncLibrarySurfaces"))
        #expect(!code.contains("await model?.probeOnce()"),
                "launcher callbacks must not be the bare probe that left reachable→reachable surfaces stale")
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
        #expect(code.contains("maxStartAttempts"))
        #expect(code.contains("readinessDeadline"))
        #expect(code.contains("SIGKILL"), "a child that ignores SIGTERM is escalated")
        #expect(code.contains("Application Support"), "the production factory owns the child's cwd")
    }

    /// The token must reach the private serve child through the AGLOG_TOKEN
    /// environment variable — never argv (`ps` makes argv world-visible).
    /// `code()` strips comment lines, so a doc comment mentioning `--token`
    /// can neither satisfy the env gates nor trip the argv-removal gate.
    @Test func launcherTransportsTheTokenViaTheEnvironmentAndNeverArgv() throws {
        let code = try Self.code("App/Support/ServerLauncher.swift")
        #expect(code.contains("environment[\"AGLOG_TOKEN\"] = token"),
                "the configured token is set on the child environment")
        #expect(code.contains("environment.removeValue(forKey: \"AGLOG_TOKEN\")"),
                "an empty configured token must scrub a stray inherited AGLOG_TOKEN")
        #expect(!code.contains("[\"--token\","),
                "the argv token append pattern must be gone from ServerLauncher.swift")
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