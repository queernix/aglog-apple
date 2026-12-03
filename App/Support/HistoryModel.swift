import Foundation
import Observation

/// M2.12 (plan Step 2f — USER-DIRECTED 2026-12-03: "a mechanism where I can
/// choose a specific revision to look at"): revision history navigation.
///
/// Owns the `/revisions` list (the History popover's data) and the PINNED
/// MODE state — the one source of truth every document-backed read consults:
/// - `pinnedRef` is wired into `GraphModel` / `LibraryModel` /
///   `InspectorModel` as their revision-ref provider, so EVERY fetch a view
///   or surface makes carries the pin automatically (the "every view fetches
///   at that ref" invariant, by construction rather than per-call-site
///   discipline).
/// - PINNED MODE: live updates pause (`AppModel.isRevisionComparisonPaused`
///   reads `isPinned`), the persistent "Viewing history — …" banner shows,
///   and WRITE affordances disable honestly — the app is read-mostly
///   curation and v1 ships no write surfaces (Review + the link dialog are
///   M4); `isPinned` is the gate those M4 affordances MUST consult, and the
///   workstream export stays available at a ref deliberately (it is a
///   document-backed READ that happens to land on disk — exporting a
///   project's workstream AS OF a revision is a feature, not a leak; the
///   server's pinned reads are strictly read-only either way).
/// - `returnToLatest()` is the ONE unpin path (banner button + View menu +
///   re-pin to nil): restores live mode.
@MainActor
@Observable
final class HistoryModel {
    enum RevisionsPhase: Equatable {
        case loading
        case populated
        case failed(String)
    }

    /// The revisions list's page size (spec §3.2: `limit` coerces like `k` —
    /// missing/non-integer/<1 → 50, >500 clamps server-side to 500).
    static let initialLimit = 50
    static let limitStep = 50
    static let maximumLimit = 500

    private let service: @MainActor () -> any AglogServicing

    private(set) var revisions: [RevisionInfo] = []
    private(set) var phase: RevisionsPhase = .loading
    /// The current fetch window (grows by Load More; the server clamps at 500).
    private(set) var loadedLimit = HistoryModel.initialLimit

    /// The pinned revision (`nil` = live mode at head).
    private(set) var pinnedRevision: RevisionInfo?

    /// The History popover's presentation state — ONE flag the toolbar
    /// button AND the View menu's "History…" item drive (one source of
    /// truth; `.commands` cannot reach the environment, so the state lives
    /// here the same way `inspectorPresented` lives in GraphModel).
    var popoverPresented = false

    private var revisionsGeneration = 0

    init(service: @escaping @MainActor () -> any AglogServicing) {
        self.service = service
    }

    // MARK: Pinned mode

    var isPinned: Bool { pinnedRevision != nil }

    /// The `ref` every document-backed read carries while pinned; `nil` in
    /// live mode (head, no behavior change — spec §3.2 *Revision pinning*).
    var pinnedRef: String? { pinnedRevision?.id }

    /// The persistent banner's copy (the BannerCopy discipline: built by
    /// the pure `HistoryBanner.pinnedText`, unit-pinned).
    var pinnedBannerText: String? {
        pinnedRevision.map(HistoryBanner.pinnedText)
    }

    /// Enter pinned mode at `revision` (also the re-pin path — pinning a
    /// different revision while pinned switches the ref). The view layer
    /// observes `pinnedRef` and refetches every document-backed surface.
    func pin(_ revision: RevisionInfo) {
        guard revision.id != pinnedRevision?.id else { return }
        pinnedRevision = revision
        popoverPresented = false
        AglogTrace.event(
            "history_pin",
            "ref=\(revision.id)",
            "short=\(revision.shortID)",
            "ts=\(revision.timestamp)"
        )
    }

    /// Return to Latest — the ONE unpin path (banner button + View menu).
    /// No-op when already live (the one-action exit never dead-ends).
    func returnToLatest() {
        guard let previous = pinnedRevision else { return }
        pinnedRevision = nil
        AglogTrace.event("history_unpin", "ref=\(previous.id)", "short=\(previous.shortID)")
    }

    // MARK: Revisions list (the History popover's data)

    var hasMore: Bool {
        // A full page means the history may extend beyond the window; the
        // server clamps at 500, where the list ends regardless.
        loadedLimit < HistoryModel.maximumLimit && revisions.count >= loadedLimit
    }

    /// (Re)load the revision list at the current window size. Called when
    /// the popover presents — the list the user browses must be fresh.
    func loadRevisions() async {
        revisionsGeneration += 1
        let generation = revisionsGeneration
        phase = .loading
        do {
            let fetched = try await service().revisions(limit: loadedLimit)
            guard generation == revisionsGeneration else { return } // superseded
            revisions = fetched
            phase = .populated
        } catch {
            guard generation == revisionsGeneration else { return }
            phase = .failed(AglogErrorDescription.describe(error))
        }
    }

    /// Load More: widen the window one page and refetch (newest-first, so
    /// the top of the list never shifts — the user's scroll position stays
    /// meaningful).
    func loadMoreRevisions() async {
        guard hasMore else { return }
        loadedLimit = min(loadedLimit + HistoryModel.limitStep, HistoryModel.maximumLimit)
        await loadRevisions()
    }

    func retryRevisions() async {
        await loadRevisions()
    }
}
