import SwiftUI

/// Shared state-matrix views for the Library surfaces (M3; the file the spec's
/// §6.2 layout reserves for reusable empty/error/loading states — M4 extends
/// it to the Review view).
///
/// The disconnected-state discipline (shipped M2 fix, standing rules):
/// - ONE surface per purpose — a full-screen error state OR a banner, never both.
/// - Every state view FILLS the space (`ContentUnavailableView` does NOT expand
///   on its own — each gets an explicit fill frame).
/// - Banners stack top-aligned with defined spacing; nothing z-fights.

/// The copyable-message text (2026-12-02 user report: "it would also be
/// great if that error banner was copyable" — the live incident surfaced
/// the serve daemon's upstream dial error in the FR-17 banner and the user
/// could not paste it into a bug report). The standard macOS pattern,
/// standard components only: selectable text (`.textSelection(.enabled)`)
/// plus a Copy context-menu action writing the FULL message via
/// `PasteboardWriter` (the same helper FR-20/21 copy affordances use).
/// The payload is always the VERBATIM message — never the truncated
/// two-line rendering (the `.lineLimit` is applied by the banner, and the
/// Copy action still carries the whole string).
struct CopyableMessageText: View {
    let text: String

    /// What a Copy lands on the pasteboard — the full verbatim message.
    var copyPayload: String { text }

    var body: some View {
        Text(text)
            .textSelection(.enabled)
            .contextMenu {
                Button {
                    PasteboardWriter.copy(copyPayload)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            .help("The full message is copyable — select the text, or right-click and choose Copy")
    }
}

/// FR-18: shared launcher-phase status for the surface that invoked Start
/// server. `.starting` shows progress; `.failed` keeps the launcher's full
/// message visible/copyable (stderr tail included) instead of silently
/// returning to a bare Start button. Idle/running add no extra chrome.
struct ServerLaunchStatusView: View {
    let phase: ServerLauncher.Phase

    var body: some View {
        switch phase {
        case .starting:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Starting private server…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("server.launch.starting")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("Private server failed", systemImage: "exclamationmark.triangle")
                    .font(.footnote.weight(.medium))
                CopyableMessageText(text: message)
                    .font(.footnote)
            }
            .foregroundStyle(.red)
            .accessibilityIdentifier("server.launch.failed")
        case .idle, .running:
            EmptyView()
        }
    }
}

/// The standard banner (same construction as the graph's): icon + verbatim
/// message + a single prominent action, in a `regularMaterial` rounded rect.
///
/// FR-18: an OPTIONAL secondary action ("Start server") renders as a second
/// bordered button; while the launcher is `.starting` the secondary slot
/// suppresses that button. `launchStatus` renders the shared launcher
/// status (spinner/failure text) on the surface that invoked Start; when
/// no `launchStatus` is supplied, `secondaryActionInProgress` keeps the
/// legacy spinner in the action row.
struct StateBanner: View {
    let icon: String
    let text: String
    let actionTitle: String
    let action: () -> Void
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var secondaryActionInProgress: Bool = false
    var launchStatus: ServerLauncher.Phase? = nil

    /// What the banner's Copy affordance lands on the pasteboard: the FULL
    /// verbatim message (including upstream serve-daemon error text), even
    /// where the visible rendering truncates at two lines.
    var copyPayload: String { text }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                CopyableMessageText(text: text)
                    .lineLimit(2)
                    .accessibilityLabel(text)
                Spacer(minLength: 8)
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                if secondaryActionInProgress {
                    if launchStatus == nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else if let secondaryActionTitle, let secondaryAction {
                    Button(secondaryActionTitle, action: secondaryAction)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            if let launchStatus {
                ServerLaunchStatusView(phase: launchStatus)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        .frame(maxWidth: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Full-screen failure state: the verbatim error message + ONE action that
/// re-probes the connection and retries the view's fetch (the same surface
/// the graph's connection-failure state uses).
///
/// FR-18: an OPTIONAL secondary action ("Start server") renders as a second
/// bordered button; while `.starting` the secondary slot suppresses it.
/// `launchStatus` renders the shared launcher status (spinner/failure text)
/// below the action row; without it, `secondaryActionInProgress` shows the
/// legacy spinner in the row.
struct LibraryErrorState: View {
    let title: String
    let message: String
    let retry: () -> Void
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var secondaryActionInProgress: Bool = false
    var launchStatus: ServerLauncher.Phase? = nil

    /// What the error state's Copy affordance lands on the pasteboard: the
    /// full verbatim message (Bug-report paste ready).
    var copyPayload: String { message }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            CopyableMessageText(text: message)
        } actions: {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Retry") { retry() }
                        .buttonStyle(.borderedProminent)
                    if secondaryActionInProgress {
                        if launchStatus == nil {
                            ProgressView()
                                .controlSize(.small)
                        }
                    } else if let secondaryActionTitle, let secondaryAction {
                        Button(secondaryActionTitle, action: secondaryAction)
                            .buttonStyle(.bordered)
                    }
                }
                if let launchStatus {
                    ServerLaunchStatusView(phase: launchStatus)
                }
            }
        }
        // State-level selection carries the TITLE copy too (the 2026-12-03
        // report named titles as well) — the description already rides
        // `CopyableMessageText`.
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A designed loading skeleton: content-shaped placeholder rows over a
/// centered progress indicator — never a blank canvas while fetching.
struct ListSkeleton: View {
    var title: String = "Loading"

    var body: some View {
        VStack(spacing: 16) {
            ProgressView(title)
                .controlSize(.large)
            VStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.quaternary)
                            .frame(width: 56, height: 12)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(.quaternary)
                            .frame(width: 160, height: 12)
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 40)
            .opacity(0.6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("StateBanner — secondary action") {
    StateBanner(
        icon: "wifi.slash",
        text: "Disconnected from server",
        actionTitle: "Reconnect",
        action: {},
        secondaryActionTitle: "Start server",
        secondaryAction: {}
    )
    .padding()
}
