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

/// The standard banner (same construction as the graph's): icon + verbatim
/// message + a single prominent action, in a `regularMaterial` rounded rect.
struct StateBanner: View {
    let icon: String
    let text: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(text)
                .lineLimit(2)
                .accessibilityLabel(text)
            Spacer(minLength: 8)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        .frame(maxWidth: 640)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Full-screen failure state: the verbatim error message + ONE action that
/// re-probes the connection and retries the view's fetch (the same surface
/// the graph's connection-failure state uses).
struct LibraryErrorState: View {
    let title: String
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") { retry() }
                .buttonStyle(.borderedProminent)
        }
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
