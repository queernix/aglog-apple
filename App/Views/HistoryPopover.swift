import SwiftUI

/// M2.12 (plan Step 2f — USER-DIRECTED 2026-12-03: "a mechanism where I can
/// choose a specific revision to look at"): the History popover — the
/// revision list from `/revisions`, newest first.
///
/// Anchored to the toolbar's History button (and openable via the View
/// menu's "History…", which drives the SAME `popoverPresented` state — one
/// source of truth). Selecting a revision enters PINNED MODE (HistoryModel
/// owns the state; ContentView observes `pinnedRef` and refetches every
/// document-backed surface). The popover loads its list on present (the
/// history the user browses must be fresh), grows the window via Load More,
/// and sizes to a FIXED width — a macOS popover sizes to its content's
/// ideal, and a scrollable list's ideal is one row (the fixed-width
/// popover rule).
struct HistoryPopover: View {
    @Environment(HistoryModel.self) private var history

    var body: some View {
        VStack(spacing: 0) {
            pinnedHeader
            Divider()
            content
        }
        .frame(width: 360)
        .task {
            await history.loadRevisions()
        }
    }

    // MARK: Pinned-mode header (the popover's own one-action exit)

    @ViewBuilder
    private var pinnedHeader: some View {
        if history.isPinned, let text = history.pinnedBannerText {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Return to Latest") {
                    history.returnToLatest()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .help(text)
        }
    }

    // MARK: State matrix (loading / empty / failed / populated)

    @ViewBuilder
    private var content: some View {
        switch history.phase {
        case .loading:
            VStack(spacing: 12) {
                ProgressView("Loading revisions…")
                    .controlSize(.large)
            }
            .padding()
        case .failed(let message):
            VStack(spacing: 12) {
                CopyableMessageText(text: message)
                    .lineLimit(3)
                Button("Retry") {
                    Task { await history.retryRevisions() }
                }
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
            .frame(width: 360, alignment: .leading)
        case .populated:
            if history.revisions.isEmpty {
                // The empty history: an up server with no commits yet.
                ContentUnavailableView(
                    "No revisions yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("The database has no commits — history appears as agents log.")
                )
                .textSelection(.enabled)
                .frame(width: 360, height: 220)
            } else {
                revisionList
            }
        }
    }

    private var revisionList: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(history.revisions.enumerated()), id: \.element.id) { index, revision in
                        RevisionRow(
                            revision: revision,
                            isPinned: history.pinnedRef == revision.id,
                            isLatest: index == 0
                        ) {
                            history.pin(revision)
                        }
                        if index < history.revisions.count - 1 {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
            }
            // A ScrollView has no intrinsic content size: a maxHeight-ONLY
            // frame collapses the popover's ideal height toward zero (the
            // squat-popover bug — a macOS popover sizes to its content's
            // ideal). The minHeight pins the floor so the first listings
            // read in full; the maxHeight keeps long lists from eating the
            // screen.
            .frame(minHeight: 280, maxHeight: 420)
            if history.hasMore {
                Divider()
                Button {
                    Task { await history.loadMoreRevisions() }
                } label: {
                    Label("Load More", systemImage: "chevron.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 8)
                .accessibilityIdentifier("history.loadMore")
            }
        }
    }
}

/// One revision row: message, then a timestamp + author + short-id footer.
/// The newest row carries a "Latest" badge (what live mode shows); the
/// pinned row carries the checkmark. Selecting a row pins it.
private struct RevisionRow: View {
    let revision: RevisionInfo
    let isPinned: Bool
    let isLatest: Bool
    let pin: () -> Void

    var body: some View {
        Button(action: pin) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isPinned {
                        Image(systemName: "checkmark")
                            .font(.caption)
                            .foregroundStyle(.tint)
                    }
                    Text(revision.message)
                        .font(.callout)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isLatest {
                        Text("Latest")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quinary, in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text("\(revision.displayTimestamp) UTC")
                        .monospacedDigit()
                    Text("·")
                    Text(revision.author)
                    Text("·")
                    Text(revision.shortID)
                        .font(.system(.caption, design: .monospaced))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Revision \(revision.shortID), \(revision.displayTimestamp) UTC by \(revision.author) — \(revision.message)")
        .accessibilityIdentifier("history.row.\(revision.shortID)")
    }
}
