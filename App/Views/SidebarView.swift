import SwiftUI

/// FR-1 sidebar, M2.11 IA RESTRUCTURE (user-directed 2026-12-03: "we are
/// currently conflating dataset with views of the dataset, which is
/// confusing" — the user chose the toolbar-dropdown shape): the sidebar is
/// now PURE VIEW NAVIGATION — Library (Graph / Timeline / Knowledge) +
/// Curation (Review). The Projects section is GONE: dataset selection is
/// the toolbar's leading Dataset dropdown (declared in ContentView, on
/// every destination) plus the File-menu Dataset submenu (parent-sequenced
/// in AglogApp's `.commands`). One source of truth remains
/// `LibraryModel.selectedProjectID` / `selectProject`; "All Projects" is
/// the reset (one-action-way-back rule).
///
/// AVAILABILITY GREYING (the user's addition): each destination row
/// computes per-view availability from the FETCHED payload for the
/// selected dataset (`ViewAvailability` — the testable value type). An
/// unavailable row renders GREYED with a clickable notice icon whose
/// tooltip AND click-popover explain why — and REMAINS NAVIGABLE: the
/// FR-20 honest empty state at the destination is the explanation's
/// destination (the user's wording said greyed + explanation, not
/// disabled). Hard-disabling instead is a one-line change in
/// `destinationRow` if that is what they meant.
///
/// M3.1 — THE DESTINATION ROWS ARE EXPLICIT-ACTION ROWS (user-reported
/// 2026-12-02: "everything in the left sidebar except for the projects
/// category currently doesn't do anything"). The M2 construction — plain
/// tagged `Label`s in a selection-bound sidebar `List`, the canonical
/// documented shape (`List(selection:)` + `.tag()`, Apple's own
/// NavigationSplitView example) — never engaged live on this macOS 26
/// build: clicks on the destination rows changed nothing while the
/// Projects rows (explicit buttons) worked in the SAME list. Root cause
/// NOT convictable from code + docs: tag/binding types match exactly
/// (both `Destination?`), the row construction is canonical, no macOS 26
/// List-selection regression is documented, and the path had NEVER been
/// live-verified. Per the evidence-pass rule (three strikes → stop
/// hypothesizing), the fix took the pattern PROVEN in this very list on
/// this very build: each destination row is a button whose action writes
/// the selection binding. The `.tag` stays on the row so the list still
/// renders the selected-row highlight when the binding is set. The
/// `destination_change` trace event (ContentView) is the localization
/// instrument: a row click with no trace line means the click never
/// reached the binding at all.
struct SidebarView: View {
    @Environment(LibraryModel.self) private var library
    @Binding var selection: Destination?

    var body: some View {
        List(selection: $selection) {
            Section("Library") {
                ForEach(SidebarLayout.libraryDestinations) { destination in
                    destinationRow(destination, status: availability.status(for: destination))
                }
            }
            Section("Curation") {
                ForEach(SidebarLayout.curationDestinations) { destination in
                    destinationRow(destination, status: availability.status(for: destination))
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Aglog")
    }

    /// The selected dataset's per-view availability (`ViewAvailability`
    /// owns the rules; this is the payload wiring — `nil` counts mean no
    /// payload yet, which must never grey a row).
    private var availability: ViewAvailability {
        ViewAvailability.compute(
            hasSelectedProject: library.hasSelectedProject,
            timelineActivityCount: library.timeline.map { $0.activities.count },
            knowledgeEntryCount: library.timeline == nil ? nil : library.knowledgeEntries.count
        )
    }

    // MARK: - FR-1 destination rows (explicit-action; see the header's M3.1 note)

    /// A destination row: an explicit-action button that writes the
    /// selection binding, with the row-level `.tag` kept so the list
    /// highlights the active destination from the binding. An unavailable
    /// destination renders greyed (secondary foreground) with the notice
    /// affordance — still NAVIGABLE (see the header's greying note).
    private func destinationRow(
        _ destination: Destination,
        status: ViewAvailability.Status
    ) -> some View {
        Button {
            selection = destination
        } label: {
            HStack(spacing: 6) {
                Label(destination.title, systemImage: destination.systemImage)
                    .foregroundStyle(
                        status.isUnavailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
                    )
                if case .unavailable(let reason) = status {
                    AvailabilityNotice(destination: destination, reason: reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(Optional(destination))
        .accessibilityIdentifier("sidebar.destination.\(destination.rawValue)")
    }
}

/// The sidebar's pure-view-navigation layout — a pinned, testable value:
/// every `Destination` case renders exactly one row, nothing else does
/// (dataset selection is a toolbar/menu affordance; the old project rows
/// are gone by construction, and this type is the regression pin).
enum SidebarLayout {
    /// Library section (the dataset's views).
    static let libraryDestinations: [Destination] = [.graph, .timeline, .knowledge]
    /// Curation section (the explicit-action placeholder destination).
    static let curationDestinations: [Destination] = [.review]

    /// Every row the sidebar renders, in order.
    static var allDestinations: [Destination] {
        libraryDestinations + curationDestinations
    }
}

/// The clickable notice affordance (the user's addition): a small info icon
/// carrying the unavailability reason as its tooltip (`.help`) AND as a
/// click-presented popover — tooltips need a hover delay, and the mouse-
/// first rule wants the immediate path too. The popover attaches to the
/// small anchor view itself (the modifier-order rule: presentation
/// modifiers on the anchor, never on a filling parent).
private struct AvailabilityNotice: View {
    let destination: Destination
    let reason: String
    @State private var showingReason = false

    var body: some View {
        Button {
            showingReason.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(reason)
        .popover(isPresented: $showingReason) {
            // FIXED width, never `maxWidth` alone: a macOS popover sizes
            // itself to its content's IDEAL size, and Text's ideal width is
            // ONE LINE — a `maxWidth`-only frame never engages the wrap, so
            // the popover laid out at the single-line ideal and the message
            // truncated with "…" (user-reported 2026-12-03). A fixed 240pt
            // column (the sentence-length popover guidance is 220–260pt)
            // makes the wrap deterministic and lets the popover compute the
            // wrapped height. `textSelection` keeps the notice copyable
            // (the error-surface copyable rule). The reason string itself
            // is `ViewAvailability`'s, rendered verbatim — never shortened.
            Text(reason)
                .textSelection(.enabled)
                .padding(12)
                .frame(width: 240, alignment: .leading)
        }
        .accessibilityLabel("\(destination.title) unavailable — \(reason)")
        .accessibilityIdentifier("sidebar.notice.\(destination.rawValue)")
    }
}
