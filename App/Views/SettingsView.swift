import SwiftUI

/// FR-19 Settings scene: base URL, optional bearer token, server binary path
/// (auto-probed per FR-18 when empty), and the default time window.
struct SettingsView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        SettingsConfigForm(config: appModel.config)
            .formStyle(.grouped)
            .frame(width: 480, height: 320)
    }
}

private struct SettingsConfigForm: View {
    @Bindable var config: AppConfig

    init(config: AppConfig) {
        self.config = config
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
                SecureField("Bearer token (optional)", text: $config.token)
                    .accessibilityIdentifier("settings.token")
                if let warning = config.tokenStoreError {
                    CopyableMessageText(text: warning)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.tokenStoreError")
                }
            }
            Section("Launch") {
                TextField("aglog binary path (empty = auto-probe)", text: $config.binaryPathOverride)
                if let resolved = resolvedBinary {
                    LabeledContent("Auto-probe resolves", value: resolved.path)
                        .font(.system(.footnote, design: .monospaced))
                } else {
                    Text("Auto-probe found no `aglog` binary.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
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
}
