import Foundation
import Observation

/// App state (spec §6.5): a single `@Observable` model, main-actor-isolated.
///
/// Owns the connection lifecycle (FR-17): `/meta` polling with reconnect-with-backoff,
/// a 5 s minimum interval, doubling to a 30 s cap while the server is down.
@MainActor
@Observable
final class AppModel {
    enum ConnectionState: Equatable, Sendable {
        case idle
        case connecting
        case connected
        case disconnected
    }

    // MARK: State

    private(set) var state: ConnectionState = .idle
    private(set) var meta: Meta?
    private(set) var lastError: String?

    // M1 connection-proof surface: graph summary after a successful fetch.
    private(set) var graphNodeCount: Int?
    private(set) var graphLinkCount: Int?
    private(set) var graphFetchError: String?

    let config: AppConfig

    private let clientFactory: @MainActor (AppConfig) -> any AglogServicing
    private var client: any AglogServicing

    // FR-17 healthy-cadence bounds (5 s connected; doubling backoff capped
    // at 30 s while down) — resolved per iteration by `nextPollInterval`
    // (M2.12: shared with the persisted update-interval setting).

    // MARK: M2.12 — revision-aware live updates (FR-17 extension)

    /// The revision-comparison state machine (pure value; see
    /// `RevisionTracker` for the paused/empty/baseline semantics).
    private var revisionTracker = RevisionTracker()

    /// Bumped on each poll-detected head-revision CHANGE (live mode only —
    /// pinned mode and interval Off pause comparison; connection health
    /// polling is unaffected). The view layer observes this to refetch the
    /// active view in place and show the transient "Updated" notice.
    private(set) var revisionEpoch = 0

    /// The revision the last change event carried (for the notice's short id).
    private(set) var latestRevision: String?

    /// Wired by the app to HistoryModel: true while a revision is pinned —
    /// comparison pauses (pinned reads are static by design; the explicit
    /// Return to Latest refreshes at head). Connection polling CONTINUES.
    var isRevisionComparisonPaused: (() -> Bool)?

    /// The content-refetch seam a credential SAVE drives — wired by the app
    /// scene (AglogApp) to `GraphModel.load()`, the SAME generation-guarded
    /// fetch() path every banner Retry drives: the fetch re-queries through
    /// the REBUILT client (the token just landed), a superseded in-flight
    /// fetch returns silently, and the newest fetch wins. Fires ONLY on a
    /// NON-EMPTY token change; a CLEAR resets state instead (see the
    /// `tokenDidExternallyChange` handler).
    ///
    /// WIREFIX 2026-12-04 (the tcpdump of the failing VM suite): the save
    /// rebuilt the client but NOTHING re-queried — zero /graph requests
    /// followed the Settings save, and the launch-401 full-screen error
    /// state ("Couldn't load the graph / unauthorized: missing or invalid
    /// bearer token / Retry") stayed until the user noticed the Retry
    /// button. This hook is the missing half: type credentials → close
    /// Settings → the graph refetches itself.
    var refetchGraph: (() -> Void)?

    init(
        config: AppConfig,
        clientFactory: @MainActor @escaping (AppConfig) -> any AglogServicing = { config in
            guard let url = config.baseURL else {
                fatalError("Invalid base URL: \(config.baseURLString)")
            }
            return ApiClient(baseURL: url, token: config.token.isEmpty ? nil : config.token)
        }
    ) {
        self.config = config
        self.clientFactory = clientFactory
        self.client = clientFactory(config)
        config.baseURLStringDidExternallyChange = { [weak self] in
            guard let self else { return }
            self.client = self.clientFactory(self.config)
        }
        // First-user auth fix: token edits (Settings SecureField binds the setter
        // directly) must rebuild the client, or every retry probes with the
        // launch-time tokenless client → 401 "missing or invalid bearer token".
        //
        // WIREFIX 2026-12-04 — the rebuild ALONE was only half the fix (the
        // tcpdump of the failing VM suite proved the dead end: launch tokenless
        // → /graph 401 → full-screen error state → the user types credentials
        // in Settings → the client rebuilds → ZERO /graph requests follow →
        // the graph stays blank until the user notices the Retry button):
        //   • a CLEAR (empty save / keychain removal) must NOT refetch — the
        //     tokenless client cannot authorize anything; reset the
        //     connection surface honestly and let the poll's next probe
        //     re-report the truth;
        //   • a SAVE must PROBE /meta (the connection state flips through the
        //     fresh token — and the .connected flip refreshes the projects
        //     list through ContentView's state observer) and FIRE the scene's
        //     `refetchGraph` hook (AglogApp wires it to GraphModel.load()).
        //     The SecureField fires the setter per keystroke; each fire
        //     rebuilds the client (the existing behavior — the Keychain write
        //     also runs per edit) and the fetch's generation guard keeps the
        //     LAST fetch the winner, so a typing sequence is correct end to
        //     end and only the completed token's fetch can land populated.
        config.tokenDidExternallyChange = { [weak self] in
            guard let self else { return }
            self.client = self.clientFactory(self.config)
            guard !self.config.token.isEmpty else {
                self.meta = nil
                self.state = .idle
                self.lastError = nil
                return
            }
            Task { await self.probeOnce() }
            self.refetchGraph?()
        }
    }

    // MARK: FR-17 — polling

    /// One status probe. Public so the UI can offer a manual **Reconnect** and tests can
    /// drive single probes.
    func probeOnce() async {
        guard config.baseURL != nil else {
            state = .disconnected
            lastError = "Invalid base URL"
            return
        }
        if state != .connected { state = .connecting }
        do {
            let m = try await client.meta()
            meta = m
            state = .connected
            lastError = nil
            observeRevision(m.revision)
        } catch {
            meta = nil
            state = .disconnected
            lastError = Self.describe(error)
        }
    }

    /// M2.12: one poll's revision comparison. Gating (all of it): interval
    /// Off pauses comparison; pinned mode pauses comparison (the
    /// `isRevisionComparisonPaused` wiring). A CHANGE bumps `revisionEpoch`
    /// — the view layer's signal to refetch the active view in place.
    private func observeRevision(_ revision: String) {
        let comparisonEnabled = config.updateInterval.comparesRevisions
            && !(isRevisionComparisonPaused?() ?? false)
        switch revisionTracker.observe(revision, comparisonEnabled: comparisonEnabled) {
        case .changed(let from, let to):
            latestRevision = to
            revisionEpoch += 1
            AglogTrace.event("revision_change", "from=\(from)", "to=\(to)")
        case .baseline, .none:
            break
        }
    }

    /// The next poll's sleep, per the persisted update-interval setting
    /// (pure + unit-tested): Auto/Off keep the shipped healthy-cadence loop
    /// (5 s connected, doubling backoff to the 30 s cap while down — Off
    /// only pauses revision COMPARISON, never health polling); the fixed
    /// cadences ignore backoff entirely (the user chose how often to look).
    static func nextPollInterval(
        setting: UpdateInterval,
        connected: Bool,
        previous: TimeInterval
    ) -> TimeInterval {
        if let fixed = setting.fixedInterval {
            return fixed
        }
        return connected
            ? 5
            : min(previous * 2, 30)
    }

    /// The persistent poll loop (FR-17): ≥ 5 s interval, backoff doubling to 30 s while
    /// down. Intended to run inside a SwiftUI `.task` so cancellation is structured.
    /// M2.12: the interval honors the persisted `updateInterval` setting
    /// (see `nextPollInterval`).
    func run() async {
        var interval: TimeInterval = 5
        while !Task.isCancelled {
            await probeOnce()
            interval = Self.nextPollInterval(
                setting: config.updateInterval,
                connected: state == .connected,
                previous: interval
            )
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    /// Rebuilds the client from the current config — "called by the UI after the user
    /// edits the URL/token", per its original intent. SHIPPED GAP (first-user auth
    /// bug): its only caller was `ConnectionView`'s "Apply & reconnect" button, and
    /// that view is not mounted anywhere — so this was dead code, and a token typed
    /// in Settings never took effect without an app relaunch. URL/token edits now
    /// invalidate via the config callbacks above (wired for EVERY edit surface,
    /// not just views that remember to call this); keep this method for explicit
    /// re-apply flows like ConnectionView's Apply button.
    func clientDidReconfigure() {
        client = clientFactory(config)
    }

    /// The live client for feature views/models (spec §6.5: views depend on the
    /// protocol). Computed so a config-triggered client rebuild is always visible.
    var service: any AglogServicing { client }

    // MARK: M1 connection proof — fetch the graph summary through the typed client

    func refreshGraphSummary() async {
        do {
            let graph = try await client.graph(days: config.defaultDays, project: nil, ref: nil)
            graphNodeCount = graph.nodes.count
            graphLinkCount = graph.links.count
            graphFetchError = nil
        } catch {
            graphNodeCount = nil
            graphLinkCount = nil
            graphFetchError = Self.describe(error)
        }
    }

    private static func describe(_ error: Error) -> String {
        AglogErrorDescription.describe(error)
    }
}
