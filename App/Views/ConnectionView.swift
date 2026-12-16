import SwiftUI

/// M1 "connection" milestone surface (spec §6.3): a human can enter URL + bearer token,
/// see the live `/meta` status, and see the graph summary — proof the typed client works
/// end-to-end from the UI layer. Visual polish (Liquid Glass pass) is M2+.
struct ConnectionView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(ServerLauncher.self) private var launcher: ServerLauncher?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                ServerConfigForm(config: appModel.config) {
                    Task {
                        // A fresh client picks up the new URL/token, then probe immediately.
                        appModel.clientDidReconfigure()
                        await appModel.probeOnce()
                        await appModel.refreshGraphSummary()
                    }
                }
                statusSection
                graphSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await appModel.refreshGraphSummary() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Connection")
                .font(.title2.weight(.semibold))
            Text("M1 scaffold — graph, timeline, knowledge and review views arrive in later milestones.")
                .foregroundStyle(.secondary)
        }
    }

    private var statusSection: some View {
        GroupBox("Status") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                    Text(statusText).font(.body.weight(.medium))
                }
                if let meta = appModel.meta {
                    LabeledContent("Product", value: "\(meta.product) \(meta.version)")
                    LabeledContent("API version", value: String(meta.api))
                    LabeledContent("Database", value: meta.database)
                    LabeledContent("Server up", value: meta.isUp ? "yes" : "no")
                }
                if let error = appModel.lastError {
                    // FR-17: non-blocking banner with a Reconnect action —
                    // the verbatim text rides the shared selectable
                    // component (the copyable-error rule, 2026-12-03 report).
                    CopyableMessageText(text: error)
                        .foregroundStyle(.red)
                    HStack(spacing: 8) {
                        Button("Reconnect") {
                            Task { await appModel.probeOnce() }
                        }
                        startServerControl
                    }
                }
                if appModel.state == .connecting {
                    ProgressView().controlSize(.small)
                }
                if let launcher, launcher.isAvailable {
                    ServerLaunchStatusView(phase: launcher.phase)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var graphSection: some View {
        GroupBox("Graph summary") {
            VStack(alignment: .leading, spacing: 8) {
                if let nodes = appModel.graphNodeCount, let links = appModel.graphLinkCount {
                    LabeledContent("Nodes", value: String(nodes))
                    LabeledContent("Links", value: String(links))
                } else if let error = appModel.graphFetchError {
                    CopyableMessageText(text: error).foregroundStyle(.red)
                } else {
                    Text("No graph data yet — agents log with `aglog session start`…")
                        .foregroundStyle(.secondary)
                }
                Button("Reload graph") {
                    Task { await appModel.refreshGraphSummary() }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var statusColor: Color {
        switch appModel.state {
        case .connected: .green
        case .connecting: .yellow
        case .disconnected: .red
        case .idle: .gray
        }
    }

    /// FR-18: Start server alongside Reconnect. Hidden when the launcher is
    /// unavailable or the private child already runs; the shared
    /// `ServerLaunchStatusView` in the status section shows progress while
    /// starting (and the failure text when it fails).
    @ViewBuilder
    private var startServerControl: some View {
        if let launcher, launcher.isAvailable {
            switch launcher.phase {
            case .starting:
                EmptyView()
            case .idle, .failed:
                Button("Start server") {
                    Task { await launcher.start() }
                }
            case .running:
                EmptyView()
            }
        }
    }

    private var statusText: String {
        switch appModel.state {
        case .idle: "Idle"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .disconnected: "Disconnected"
        }
    }
}

/// URL + bearer-token entry (the M1 connection surface) bound to the shared `AppConfig`.
private struct ServerConfigForm: View {
    @Bindable var config: AppConfig
    let apply: () -> Void

    init(config: AppConfig, apply: @escaping () -> Void) {
        self.config = config
        self.apply = apply
    }

    var body: some View {
        GroupBox("Server") {
            Form {
                TextField("Base URL", text: $config.baseURLString)
                    .textFieldStyle(.roundedBorder)
                SecureField("Bearer token (optional)", text: $config.token)
                    .textFieldStyle(.roundedBorder)
                Button("Apply & reconnect", action: apply)
            }
            .padding(8)
        }
    }
}
