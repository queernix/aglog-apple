import Foundation

// MARK: - Update interval (M2.12, plan Step 2f — USER-DIRECTED 2026-12-03:
// "Control of the update interval may also be useful.")

/// The persisted live-update cadence (Settings + View menu — ONE model path,
/// `AppConfig.updateInterval`):
/// - **auto** — the existing FR-17 healthy-cadence loop: 5 s while connected,
///   backoff doubling to a 30 s cap while the server is down (the shipped
///   behavior; revision comparison rides every healthy poll).
/// - **every5Seconds / every30Seconds** — a fixed cadence, backoff-free (the
///   user chose how often to look, including while the server flaps).
/// - **off** — revision comparison pauses; **connection health polling
///   CONTINUES unchanged** (state flips are orthogonal to data freshness —
///   the disconnect banner and Reconnect must never go quiet because the
///   user asked for static data).
enum UpdateInterval: String, CaseIterable, Hashable, Sendable {
    case auto = "auto"
    case every5Seconds = "5"
    case every30Seconds = "30"
    case off = "off"

    /// The shipped default: the pre-M2.12 loop, untouched.
    static let defaultInterval = UpdateInterval.auto

    /// Menu/Settings title.
    var title: String {
        switch self {
        case .auto: "Auto"
        case .every5Seconds: "Every 5 Seconds"
        case .every30Seconds: "Every 30 Seconds"
        case .off: "Off"
        }
    }

    /// The FIXED poll cadence, or `nil` when the healthy-cadence loop governs
    /// (auto — and off, whose health polling is the auto loop).
    var fixedInterval: TimeInterval? {
        switch self {
        case .auto, .off: nil
        case .every5Seconds: 5
        case .every30Seconds: 30
        }
    }

    /// False only for `off`: the poll loop still runs (health), but the
    /// revision comparison and the view refresh it triggers are paused.
    var comparesRevisions: Bool { self != .off }

    /// Coercion for persisted values: unknown/corrupt tokens fall back to the
    /// default (forward-compat with future cadences — same discipline as
    /// `DistributionMethod`).
    static func coerce(_ rawValue: String?) -> UpdateInterval {
        rawValue.flatMap(UpdateInterval.init(rawValue:)) ?? .defaultInterval
    }
}

// MARK: - Revision tracker (M2.12 — the FR-17 revision-comparison state machine)

/// Pure value type: compares the `revision` field across `/meta` polls and
/// decides whether the active view's payload went stale. All gating lives
/// here so the poll loop stays a thin driver.
///
/// Semantics (unit-pinned):
/// - First non-empty observation in live mode = **baseline** (no event —
///   the app just connected; there is nothing "changed" yet).
/// - A different non-empty revision = **changed** (from → to) — the client
///   refetches the active view in place.
/// - Same revision = **none**.
/// - An EMPTY revision (unreadable log / no commits, spec §3.2) is NO
///   SIGNAL: no event, and the last seen revision stands (the next real
///   revision compares against it — a blip in log readability must not
///   fabricate a change or lose the baseline).
/// - While comparison is PAUSED (pinned mode, or interval = Off), the
///   tracker keeps observing SILENTLY: `lastSeen` updates, no event fires.
///   This is what makes unpinning clean — the explicit Return-to-Latest
///   refresh already reloads at head, so the tracker must not ALSO fire a
///   stale "changed" event for revisions that landed while paused.
struct RevisionTracker: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        /// No action (no revision, no change, or comparison paused).
        case none
        /// First observation while comparison is enabled — establish the
        /// baseline, no refresh.
        case baseline(String)
        /// Head moved from one commit to another — refetch the active view.
        case changed(from: String, to: String)
    }

    /// The last non-empty revision observed, live or paused.
    private(set) var lastSeen: String?

    mutating func observe(_ revision: String, comparisonEnabled: Bool) -> Event {
        // Empty = no signal (spec §3.2: unreadable log or no commits yet) —
        // never an event, never a baseline reset.
        guard !revision.isEmpty else { return .none }
        defer { lastSeen = revision } // paused observation still tracks
        // Paused (pinned / Off): no event — but the defer above still
        // tracked the revision, so unpausing never fires a stale change.
        guard comparisonEnabled else { return .none }
        guard let lastSeen else { return .baseline(revision) }
        guard lastSeen != revision else { return .none }
        return .changed(from: lastSeen, to: revision)
    }
}

// MARK: - Revision display helpers (M2.12)

extension RevisionInfo {
    /// Short commit id for banners/rows (commit ids are ~32 chars; the first
    /// 8 disambiguate in any realistic history — git-short-id convention).
    var shortID: String { String(id.prefix(8)) }

    /// Human-presentable UTC timestamp: `2026-11-30T12:00:00Z` →
    /// `2026-11-30 12:00:00` (fractional seconds dropped — the live server
    /// stamps nanoseconds, which no eyeball needs). Pure string surgery, no
    /// locale, no Date parsing (the wire value stays verbatim in `timestamp`).
    var displayTimestamp: String {
        var text = timestamp
        if let dot = text.firstIndex(of: ".") {
            text = String(text[..<dot])
        }
        if text.hasSuffix("Z") { text.removeLast() }
        return text.replacingOccurrences(of: "T", with: " ")
    }
}

// MARK: - History banner copy (M2.12 — the BannerCopy discipline: banner
// text is a pure, headless-testable function)

/// The persistent pinned-mode banner and the transient live-update notice
/// are built here so their copy is unit-pinned exactly like the FR-17
/// banner payload (BannerCopyTests' discipline: whatever the banner renders,
/// the copy affordance must carry the full text — these builders ARE that
/// full text).
enum HistoryBanner {
    /// The persistent pinned-mode banner (spec wording: "Viewing history —
    /// <short id or timestamp>"), riding the app-level banner stack.
    static func pinnedText(for revision: RevisionInfo) -> String {
        "Viewing history — \(revision.shortID) (\(revision.displayTimestamp) UTC)"
    }

    /// The transient live-update notice (a revision change was detected and
    /// the active view refreshed in place): subtle, auto-dismissing.
    static func updatedNoticeText(forRevision revision: String) -> String {
        let short = String(revision.prefix(8))
        return "Updated — latest revision \(short)"
    }
}
