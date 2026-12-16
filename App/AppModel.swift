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

    /// The production factory is fallible because `baseURLString` is
    /// user-editable: `URL(string:)` legitimately rejects intermediate typing
    /// states ("http://[", a pasted space, a half-entered port). Modeling that
    /// as a `Result` lets the caller KEEP the previous working client instead
    /// of trapping. Injected test/preview factories stay infallible and are
    /// adapted to `.success` below.
    private enum ClientFactoryError: Error {
        case invalidBaseURL
    }
    private typealias ClientFactory = @MainActor (AppConfig) -> Result<any AglogServicing, ClientFactoryError>

    private static let invalidBaseURLError = "Invalid base URL"

    private let clientFactory: ClientFactory
    private var client: any AglogServicing

    /// True while the EFFECTIVE endpoint is invalid (the persisted Base URL
    /// is malformed and no FR-18 runtime endpoint shadows it). Used so the
    /// user-facing configuration error is cleared exactly once a valid edit
    /// lands, while unrelated connection errors keep their existing lifecycle.
    private var baseURLWasInvalid = false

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

    /// FR-18 follow-up (FIX 6): the launcher's Start/Stop changes the
    /// EFFECTIVE endpoint while the app may already be `.connected`, so the
    /// poll loop's state-transition resync never fires. These two hooks are
    /// wired by the app scene to the SAME in-place refresh paths
    /// ContentView's reconnect resync drives:
    ///   • `resyncGraphSurface` — `GraphModel.refreshInPlace(source:)` (the
    ///     generation-guarded graph fetch, no loading flip);
    ///   • `resyncLibrarySurfaces` — projects, then the selected timeline
    ///     and All-Projects corpus when those scopes are active.
    /// They are fired ONLY by the discrete `resyncAfterEndpointChange()`
    /// (launcher onReady/onStopped), never per keystroke.
    var resyncGraphSurface: (() async -> Void)?
    var resyncLibrarySurfaces: (() async -> Void)?

    /// Production construction path. Tests deliberately use this initializer
    /// (no injected factory) when proving malformed user input is harmless.
    convenience init(config: AppConfig) {
        self.init(config: config, resultFactory: Self.productionClient)
    }

    /// Test/preview construction path: injected factories stay infallible and
    /// are adapted onto the same `Result`-shaped rebuild path.
    convenience init(
        config: AppConfig,
        clientFactory: @MainActor @escaping (AppConfig) -> any AglogServicing
    ) {
        self.init(config: config, resultFactory: { config in
            .success(clientFactory(config))
        })
    }

    private init(config: AppConfig, resultFactory: @escaping ClientFactory) {
        self.config = config
        self.clientFactory = resultFactory
        switch resultFactory(config) {
        case .success(let client):
            self.client = client
        case .failure:
            // There is no previous client at launch. Use a client that fails
            // every request immediately; the visible/copyable error is the
            // same `lastError` surface the edit path uses, and the first
            // valid edit replaces it.
            self.client = InvalidBaseURLClient()
            self.state = .disconnected
            self.lastError = Self.invalidBaseURLError
            self.baseURLWasInvalid = true
        }
        config.baseURLStringDidExternallyChange = { [weak self] in
            self?.rebuildClientAfterConfigurationChange()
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
            self?.rebuildClientAfterConfigurationChange()
        }
    }

    private static func productionClient(
        config: AppConfig
    ) -> Result<any AglogServicing, ClientFactoryError> {
        guard let url = config.effectiveBaseURL else {
            return .failure(.invalidBaseURL)
        }
        return .success(ApiClient(
            baseURL: url,
            token: config.token.isEmpty ? nil : config.token
        ))
    }

    /// The shared setter-level invalidation path for URL and token edits.
    ///
    /// Invalid URL: do NOT call the factory and do NOT replace the client.
    /// Keep serving through the last working client, and surface the
    /// configuration error through `lastError` (the existing banner/error
    /// surface). Valid URL: rebuild exactly as before; if this edit is the
    /// recovery from an invalid URL, clear that error and return the
    /// connection state to the honest "unknown until probed" `.idle`.
    /// Valid-URL edits made while the URL was already valid retain their
    /// pre-existing behavior: rebuild only, no state/error side effects.
    private func rebuildClientAfterConfigurationChange() {
        guard config.effectiveBaseURL != nil else {
            baseURLWasInvalid = true
            state = .disconnected
            lastError = Self.invalidBaseURLError
            return
        }

        let recoveredFromInvalidBaseURL = baseURLWasInvalid
        baseURLWasInvalid = false
        switch clientFactory(config) {
        case .success(let rebuilt):
            client = rebuilt
            if recoveredFromInvalidBaseURL {
                state = .idle
                lastError = nil
            }
        case .failure:
            // Defensive: the only production failure is an invalid URL, which
            // the guard above already handled. Keep the previous client if a
            // future fallible factory ever reports another failure.
            baseURLWasInvalid = true
            state = .disconnected
            lastError = Self.invalidBaseURLError
        }
    }

    // MARK: FR-17 — polling

    /// One status probe. Public so the UI can offer a manual **Reconnect** and tests can
    /// drive single probes.
    func probeOnce() async {
        guard config.effectiveBaseURL != nil else {
            state = .disconnected
            lastError = Self.invalidBaseURLError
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

    /// FR-18 follow-up (FIX 6): the launcher's Start/Stop changes the
    /// EFFECTIVE endpoint (runtimeEndpoint shadowing the configured Base
    /// URL, or clearing it) while the app may already be `.connected`, so
    /// ContentView's state-transition resync never fires. Re-probe through
    /// the rebuilt client, then — only if the new endpoint is reachable —
    /// always refresh the graph summary (ContentView does not own that).
    /// The surface resync is only for reachable -> reachable switches:
    /// when this probe itself caused the `.connected` transition,
    /// ContentView's state-change resync owns the graph/library surfaces
    /// and firing them here would duplicate every fetch.
    /// This is a DISCRETE launcher event; it is never called per keystroke.
    func resyncAfterEndpointChange() async {
        let wasConnected = (state == .connected)
        await probeOnce()
        guard state == .connected else { return }
        await refreshGraphSummary()
        guard wasConnected else { return }
        if let resyncGraphSurface {
            await resyncGraphSurface()
        }
        if let resyncLibrarySurfaces {
            await resyncLibrarySurfaces()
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
        rebuildClientAfterConfigurationChange()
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

/// Launch-only placeholder for an already-invalid persisted Base URL, where
/// there is no previous working client to retain. Every request fails fast
/// with `.badURL`; the configuration error itself lives on `AppModel.lastError`
/// (not a fabricated network response). The first valid URL edit replaces it.
private struct InvalidBaseURLClient: AglogServicing {
    func meta() async throws -> Meta { throw URLError(.badURL) }
    func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { throw URLError(.badURL) }
    func document(id: String, ref: String?) async throws -> AglogDocument { throw URLError(.badURL) }
    func rawDocument(id: String, ref: String?) async throws -> Data { throw URLError(.badURL) }
    func projects(ref: String?) async throws -> [ProjectSummary] { throw URLError(.badURL) }
    func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline { throw URLError(.badURL) }
    func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] { throw URLError(.badURL) }
    func workstream(project: String, days: Int?, ref: String?) async throws -> Data { throw URLError(.badURL) }
    func review(days: Int?, ref: String?) async throws -> ReviewReport { throw URLError(.badURL) }
    func revisions(limit: Int?) async throws -> [RevisionInfo] { throw URLError(.badURL) }
    func cluster(k: Int?) async throws -> ClusterResponse { throw URLError(.badURL) }
    func link(_ request: LinkRequest) async throws -> LinkResponse { throw URLError(.badURL) }
}
