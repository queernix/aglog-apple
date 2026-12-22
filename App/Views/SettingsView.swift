import SwiftUI

#if os(macOS)
import AppKit

/// Start directory for the Settings > Launch native open panel.
///
/// Resolution order: the configured binary's parent when it exists, then
/// `~/.local/bin`, `/usr/local/bin`, and finally the home directory. `home`
/// and `fileExists` are injectable so the order is unit-testable without
/// touching the real file system.
enum BinaryPickerStartDirectory {
    static func resolve(
        currentPath: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        if !currentPath.isEmpty {
            let parent = URL(fileURLWithPath: currentPath).deletingLastPathComponent()
            if fileExists(parent.path) {
                return parent
            }
        }

        let homeLocalBin = home.appending(path: ".local/bin", directoryHint: .isDirectory)
        if fileExists(homeLocalBin.path) {
            return homeLocalBin
        }

        let usrLocalBin = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
        if fileExists(usrLocalBin.path) {
            return usrLocalBin
        }

        return home
    }
}
#endif

/// FR-19 Settings scene: base URL, optional bearer token, server binary path
/// (auto-probed per FR-18 when empty), and the default time window.
///
/// Credential semantics (2026-12-07 redesign — user report: the client
/// "tries to refresh the graph on every keystroke while the password is
/// being entered. This is excessive and visually jarring. There should
/// either be a discrete button or it should wait for some other discrete
/// event"): the token SecureField's binding writes PERSIST + rebuild the
/// client per keystroke (cheap, local — the setter-level invalidation the
/// first-user auth fix requires) and NOTHING else; the graph refresh is
/// the DISCRETE Connect event — the Connect button (`settings.connect`) or
/// Return in the token field (`.onSubmit`) — driving `AppModel.connect()`.
/// The poll loop re-reports connection state within one ≤5 s cadence on
/// its own, so a mid-session credential edit settles even without Connect.
struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(ServerLauncher.self) private var launcher: ServerLauncher?

    var body: some View {
        SettingsConfigForm(
            config: appModel.config,
            connectionError: appModel.lastError,
            launcher: launcher
        ) {
            Task { await appModel.connect() }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 480)
    }
}

private struct SettingsConfigForm: View {
    @Bindable var config: AppConfig
    /// AppModel's existing error surface, mirrored here while the URL is
    /// invalid so the failure is visible/copyable in the window where the
    /// user is editing it (the main window's banner shows the same string).
    let connectionError: String?
    /// FR-18: the private-server launcher (nil only in previews/universal
    /// contexts without one).
    let launcher: ServerLauncher?
    /// The DISCRETE connect action (2026-12-07): the one deliberate network
    /// event after a credential edit — the Connect button AND the token
    /// field's Return drive the SAME closure (one source of truth, like
    /// ConnectionView's Apply).
    let connect: () -> Void

    init(
        config: AppConfig,
        connectionError: String?,
        launcher: ServerLauncher?,
        connect: @escaping () -> Void
    ) {
        self.config = config
        self.connectionError = connectionError
        self.launcher = launcher
        self.connect = connect
    }

    private let dayChoices: [(label: String, value: Int)] = [
        ("All time", 0),
        ("7 days", 7),
        ("30 days", 30),
        ("90 days", 90),
    ]

    var body: some View {
        Form {
            Section("Server") {
                TextField("Base URL", text: $config.baseURLString)
                    .accessibilityIdentifier("settings.baseURL")
                if config.baseURL == nil, let connectionError {
                    // The malformed edit's error rides the same verbatim,
                    // selectable/copyable component as every other app error.
                    CopyableMessageText(text: connectionError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("settings.baseURLError")
                }
                SecureField("Bearer token (optional)", text: $config.token)
                    .accessibilityIdentifier("settings.token")
                    .onSubmit { connect() }
                // 2026-12-07: Connect is the discrete event the keystroke
                // refetch retired (the user report's "discrete button OR
                // some other discrete event" — this is both halves: the
                // button, and Return in the field above). Plain button per
                // the app's existing conventions (ConnectionView's
                // Reconnect/Apply); always available — with an empty token
                // it performs the honest connection-surface reset.
                Button("Connect", action: connect)
                    .accessibilityIdentifier("settings.connect")
                if let warning = config.tokenStoreError {
                    CopyableMessageText(text: warning)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.tokenStoreError")
                }
            }
            Section {
                HStack {
                    // Per the SwiftUI docs ("Text field prompts"), a macOS Form
                    // renders a TextField prompt as in-field placeholder text —
                    // so the auto-probe hint rides the prompt and is visible
                    // exactly when the field is empty (the only state where it
                    // matters) instead of as a detached row under the field.
                    TextField("Binary path", text: $config.binaryPathOverride, prompt: Text("Empty = auto-probe"))
                    .accessibilityIdentifier("settings.binaryPathField")
                    .truncationMode(.middle)
                    #if os(macOS)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.title = "Choose aglog Binary"
                        panel.prompt = "Choose"
                        panel.message = "Only executable files are selectable."
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = false
                        panel.directoryURL = BinaryPickerStartDirectory.resolve(
                            currentPath: config.binaryPathOverride
                        )
                        let executableFilter = BinaryPickerExecutableFilter()
                        panel.delegate = executableFilter
                        if panel.runModal() == .OK, let url = panel.url {
                            config.binaryPathOverride = url.path
                        }
                    }
                    .accessibilityIdentifier("settings.binaryChooseButton")
                    #endif
                }
                if let resolved = resolvedBinary {
                    LabeledContent("Auto-probe resolves", value: resolved.path)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Auto-probe found no `aglog` binary.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let launcher, launcher.isAvailable {
                    LaunchStatusRow(phase: launcher.phase)
                    HStack(spacing: 8) {
                        Button("Start server") {
                            Task { await launcher.start() }
                        }
                        .disabled(!canStartServer)
                        Button("Stop") {
                            Task { await launcher.stop() }
                        }
                        .disabled(!canStopServer)
                    }
                }
            } header: {
                Text("Launch")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The private server inherits the app's environment. Finder launches get the system environment, not your shell profile.")
                    Text("If the app is force-quit or crashes, the private server may keep running.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section("Default time window") {
                Picker("Window", selection: $config.defaultDays) {
                    ForEach(dayChoices, id: \.value) { choice in
                        Text(choice.label).tag(choice.value)
                    }
                }
                .pickerStyle(.segmented)
            }
            // M2.12 (plan Step 2f): the persisted live-update cadence — the
            // SAME `AppConfig.updateInterval` the View-menu Live Updates
            // picker drives (ONE model path; Settings persists it).
            Section("Live updates") {
                Picker("Interval", selection: $config.updateInterval) {
                    ForEach(UpdateInterval.allCases, id: \.self) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.updateInterval")
                Text("How often the app checks for database changes. Auto polls every 5 s while connected (with reconnect backoff); Off freezes the data at what you see — the connection indicator keeps monitoring.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var resolvedBinary: URL? {
        config.configuredBinaryURL ?? ServerBinaryLocator.locate()
    }

    private var canStartServer: Bool {
        guard let launcher, launcher.isAvailable else { return false }
        switch launcher.phase {
        case .idle, .failed: return true
        case .starting, .running: return false
        }
    }

    private var canStopServer: Bool {
        guard let launcher else { return false }
        switch launcher.phase {
        case .starting, .running: return true
        case .idle, .failed: return false
        }
    }
}

/// FR-18: the private server's phase, rendered in Settings > Launch.
/// `.failed` shows the launcher's message verbatim and copyable (it may
/// include the child's stderr tail).
private struct LaunchStatusRow: View {
    let phase: ServerLauncher.Phase

    var body: some View {
        switch phase {
        case .idle:
            LabeledContent("Private server", value: "idle")
        case .starting:
            LabeledContent("Private server") {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("starting")
                }
            }
        case .running(let pid, let port):
            LabeledContent(
                "Private server",
                value: "running on 127.0.0.1:\(port) (pid \(pid))"
            )
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Text("Private server failed")
                    .foregroundStyle(.red)
                CopyableMessageText(text: message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

#Preview("Launch status — states") {
    VStack(alignment: .leading, spacing: 12) {
        LaunchStatusRow(phase: .idle)
        LaunchStatusRow(phase: .starting)
        LaunchStatusRow(phase: .running(pid: 4242, port: 51234))
        LaunchStatusRow(phase: .failed(
            "aglog serve did not become ready within 10.0 seconds (port 51234)\nbind: address already in use"
        ))
    }
    .padding()
    .frame(width: 460)
}

#Preview("Settings — Launch") {
    let config = AppConfig(
        defaults: UserDefaults(suiteName: "aglog-preview-settings")!,
        keychainService: "edu.upenn.parcc.aglog.preview.settings",
        persist: { _ in },
        removeSecret: {}
    )
    let model = AppModel(config: config, clientFactory: { _ in PreviewFixtureService() })
    let launcher = ServerLauncher(config: config)
    return SettingsView()
        .environment(model)
        .environment(launcher)
}
