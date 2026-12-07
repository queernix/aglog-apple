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

    /// The content-refetch seam the DISCRETE connect action drives — wired
    /// by the app scene (AglogApp) to `GraphModel.load()`, the SAME
    /// generation-guarded fetch() path every banner Retry drives: the fetch
    /// re-queries through the REBUILT client (the keystrokes already
    /// rebuilt it with the fresh token), a superseded in-flight fetch
    /// returns silently, and the newest fetch wins. Fired ONLY by
    /// `connect()` — never per keystroke.
    ///
    /// History: the 2026-12-04 wire fix (the tcpdump of the failing VM
    /// suite: the save rebuilt the client but NOTHING re-queried — zero
    /// /graph requests followed the Settings save, and the launch-401
    /// full-screen error state stayed until the user noticed Retry) fired
    /// this hook per KEYSTROKE. The 2026-12-07 redesign (user report:
    /// per-keystroke refreshing during password entry was "excessive and
    /// visually jarring") moved the probe + refetch into the one
    /// deliberate `connect()` event (see `connect()`).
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
        // First-user auth fix: token edits (Settings SecureField binds the
        // setter directly) must rebuild the client, or every retry probes with the
        // launch-time tokenless client → 401 "missing or invalid bearer token".
        //
        // 2026-12-07 REDESIGN (user report, verbatim: "in watching the
        // automated testing, it looks like the GUI client tries to refresh
        // the graph on every keystroke while the password is being entered.
        // This is excessive and visually jarring. There should either be a
        // discrete button or it should wait for some other discrete event").
        // This RETIRES the 2026-12-04 wire-fix rationale ("a typing sequence
        // is correct end to end" — functionally true, visually awful: a
        // /meta probe plus a full graph refetch answered EVERY keystroke of
        // password entry). The new split:
        //   • a KEYSTROKE (this handler — the SecureField binding fires it
        //     per write) persists + rebuilds the client ONLY: cheap and
        //     local, and the next probe (the poll loop's ≤5 s cadence, or
        //     the user's Connect) runs through the fresh secret — a
        //     mid-session credential edit settles within one cadence with
        //     zero jank;
        //   • CONNECT is the one discrete network event (`connect()` — the
        //     Settings Connect button / Return in the token field): ONE
        //     probe + ONE refetch for a non-empty token, the honest state
        //     reset for an empty one.
        config.tokenDidExternallyChange = { [weak self] in
            guard let self else { return }
            self.client = self.clientFactory(self.config)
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

    /// The DISCRETE connect action (2026-12-07 user report: the client
    /// "tries to refresh the graph on every keystroke while the password is
    /// being entered. This is excessive and visually jarring. There should
    /// either be a discrete button or it should wait for some other
    /// discrete event"). The one deliberate network event after a
    /// credential edit — wired to Settings' Connect button
    /// (`settings.connect`) and the token SecureField's onSubmit:
    ///   • NON-EMPTY token: exactly ONE `/meta` probe (the connection state
    ///     flips honestly through the fresh secret — the keystrokes already
    ///     rebuilt the client) followed by ONE `refetchGraph` (the graph
    ///     repopulates through the same generation-guarded path every
    ///     Retry drives);
    ///   • EMPTY token: the honest reset (meta=nil, .idle, no error) — zero
    ///     network calls (a tokenless client cannot authorize anything; a
    ///     fetch would be a doomed 401 round trip).
    /// Keystrokes themselves stay silent (see the `tokenDidExternallyChange`
    /// handler); the poll loop is the safety net — connection state
    /// re-reports on its own within one ≤5 s cadence, so a mid-session
    /// credential edit settles even if Connect is never pressed.
    /// Traced as `connect_pressed` (token=set/empty) so a UI run can prove
    /// the button/Return — not a keystroke — fired it.
    func connect() async {
        AglogTrace.event("connect_pressed", "token=\(config.token.isEmpty ? "empty" : "set")")
        guard !config.token.isEmpty else {
            meta = nil
            state = .idle
            lastError = nil
            return
        }
        await probeOnce()
        refetchGraph?()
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
