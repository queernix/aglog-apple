import Testing
import Foundation
@testable import Aglog

/// First-user auth regression: a bearer token pasted from chat/terminal commonly
/// carries trailing whitespace/newlines; the server's constant-time compare rejects
/// it with the verbatim 401 "missing or invalid bearer token". The setter is the
/// single normalization point: trimmed before `_token`, before the Keychain write,
/// and before any client rebuilt from `config.token` sees it.
///
/// Persistence is injected (recording closures) instead of hitting the real
/// Keychain: `SecItemAdd` fails headless over SSH (measured OSStatus -60008 —
/// no security session), so a real readback is not constructible here. The
/// recording closure still proves the TRIMMED value is what gets persisted,
/// which is what an app relaunch would read back in a GUI session.
/// Serialized: tests share the injected-stores fixture.
@MainActor
@Suite("AppConfig token normalization (paste-with-whitespace regression)", .serialized)
struct AppConfigTokenTests {
    static let suiteName = "aglog-token-trim-tests"
    static let keychainService = "edu.upenn.parcc.aglog.tests.token-trim"
    static let account = "bearer-token"

    /// Isolated stores per the existing test pattern (injected defaults suite +
    /// unique Keychain service), torn down on exit.
    static func freshConfig(
        persist: ((String) throws -> Void)? = nil,
        removeSecret: (() -> Void)? = nil
    ) -> AppConfig {
        AppConfig(
            defaults: UserDefaults(suiteName: suiteName)!,
            keychainService: keychainService,
            persist: persist,
            removeSecret: removeSecret
        )
    }

    static func cleanup() {
        KeychainStore.delete(service: keychainService, account: account)
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @Test func setterTrimsWhitespaceAndNewlinesBeforeStoringAndPersisting() {
        var persisted: [String] = []
        let config = Self.freshConfig(persist: { persisted.append($0) })
        config.token = " abc123 \n"
        #expect(config.token == "abc123") // in-memory truth is clean
        #expect(persisted == ["abc123"]) // so is the secret that gets persisted
        #expect(config.tokenStoreError == nil)
        Self.cleanup()
    }

    @Test func whitespaceOnlyTokenClearsTheStoredSecret() {
        var persisted: [String] = []
        var removals = 0
        let config = Self.freshConfig(
            persist: { persisted.append($0) },
            removeSecret: { removals += 1 }
        )
        config.token = "abc123"
        config.token = "  \n "
        #expect(config.token.isEmpty)
        #expect(persisted == ["abc123"]) // the whitespace-only value is NOT persisted
        #expect(removals == 1) // it clears the stored secret instead
        Self.cleanup()
    }

    @Test("Token edited in Settings rebuilds the AppModel client (Settings has no Apply button)")
    func tokenEditRebuildsAppModelClient() {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        let model = AppModel(config: config)
        // First-run state: no stored token → the launch-time client is tokenless.
        #expect((model.service as? ApiClient)?.token == nil)
        // The user pastes the token in Settings, then hits Retry in the error banner.
        // `service` is computed off the live client, so it must see the fresh secret.
        config.token = "tok2"
        #expect((model.service as? ApiClient)?.token == "tok2")
    }

    @Test("Settings token edit re-runs the client factory (the dead clientDidReconfigure path)")
    func tokenEditFiresClientReconfiguration() {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        // Recording factory: proves the reconfigure path re-constructs the client
        // with the CURRENT config (the token), not the launch-time snapshot.
        var constructedTokens: [String?] = []
        let model = AppModel(config: config) { config in
            let token = config.token.isEmpty ? nil : config.token
            constructedTokens.append(token)
            return ApiClient(baseURL: URL(string: "http://127.0.0.1:1")!, token: token)
        }
        #expect(constructedTokens == [nil]) // built exactly once at launch, tokenless
        config.token = "tok2" // simulates the Settings SecureField binding write
        #expect(constructedTokens.count == 2) // the reconfigure path fired
        #expect(constructedTokens.last == "tok2")
        #expect((model.service as? ApiClient)?.token == "tok2")
    }

    @Test("Keychain save failure is surfaced (not swallowed) and cleared on the next success")
    func keychainSaveFailureIsSurfacedAndClearedOnNextSuccess() {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        // Injected persistence: fail the first save with a realistic OSStatus,
        // succeed the second. The setter cannot throw, so the failure must be
        // observable on the config for the UI to render.
        var failFirstSave = true
        let wired = AppConfig(
            defaults: UserDefaults(suiteName: Self.suiteName)!,
            keychainService: Self.keychainService,
            persist: { _ in
                if failFirstSave {
                    throw NSError(domain: NSOSStatusErrorDomain, code: -34018) // errSecMissingEntitlement
                }
            }
        )
        wired.token = "abc123"
        #expect(wired.token == "abc123") // kept in memory for this session
        #expect(wired.tokenStoreError != nil) // the failure is surfaced, not `try?`-swallowed
        #expect(wired.tokenStoreError?.contains("-34018") == true) // the OSStatus is in the message
        failFirstSave = false
        wired.token = "abc123"
        #expect(wired.tokenStoreError == nil) // a successful save clears the warning
    }

    // MARK: - The wire-proven first-run refetch regression (2026-12-04;
    // 2026-12-07: driven by the discrete Connect, not the keystroke save)

    /// The tcpdump's unit-test form: a server that 401s every read until the
    /// expected token reaches the (rebuilt) client, then answers — recording
    /// every /meta and /graph call. `presentedToken` is set by the injected
    /// clientFactory on each rebuild, so it also proves the rebuild carried
    /// the config's CURRENT token.
    @MainActor
    final class TokenGatedService: AglogServicing {
        /// The token the server accepts (`nil` = nothing is accepted).
        var requiredToken: String? = "tok2"
        /// The token the current client presents (set per client rebuild).
        var presentedToken: String?
        private(set) var metaAttempts = 0
        private(set) var graphAttempts = 0

        private var authorized: Bool { presentedToken == requiredToken }

        private static let unauthorized = AglogAPIError(
            code: .unauthorized, message: "missing or invalid bearer token", httpStatusCode: 401
        )

        func meta() async throws -> Meta {
            metaAttempts += 1
            guard authorized else { throw Self.unauthorized }
            return try Fixtures.decode(Meta.self, from: "meta.json")
        }

        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            graphAttempts += 1
            guard authorized else { throw Self.unauthorized }
            return try Fixtures.decode(GraphPayload.self, from: "graph.json")
        }

        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }

        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
        }

        func projects(ref: String?) async throws -> [ProjectSummary] { [] }

        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            try Fixtures.decode(Timeline.self, from: "timeline.json")
        }

        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }

        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }

        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }

        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data(#"{"result": "linked"}"#.utf8))
        }
    }

    /// Bounded wait for the hook's unstructured refetch/probe task to land on
    /// the main actor (the test yields via sleep; the MainActor task runs).
    private func waitUntil(
        _ deadlineSeconds: TimeInterval = 5,
        _ poll: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(deadlineSeconds)
        while !poll() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// THE FIRST-USER AUTH BUG'S SECOND HALF (wire-proven 2026-12-04: the
    /// tcpdump of the failing VM suite showed ZERO /graph requests after
    /// the Settings token save — the save rebuilt the client but NOTHING
    /// re-queried, so the launch-401 full-screen error state was the only
    /// surface until the user noticed the Retry button). The scene's hook
    /// wiring (AglogApp's exact shape) is simulated here: AppModel exposes
    /// `refetchGraph`, the scene points it at `GraphModel.load()`, and the
    /// DISCRETE connect action must drive the refetch through the REBUILT
    /// client — the same generation-guarded fetch() path every Retry
    /// drives. 2026-12-07: the trigger moved from the per-keystroke save
    /// (the user report's jank) to `connect()` — the Settings Connect
    /// button / Return in the token field.
    @Test("Connect (not the keystroke save) refetches the graph after the launch-401 error state")
    func connectAfterFailedGraphPhaseRefetches() async throws {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        let service = TokenGatedService()
        let model = AppModel(config: config) { config in
            // The client-rebuild contract: every rebuilt client presents the
            // config's CURRENT token to the service.
            service.presentedToken = config.token.isEmpty ? nil : config.token
            return service
        }
        // The scene wiring under test — AglogApp's exact shape.
        let graph = GraphModel(service: { model.service })
        var refetches = 0
        model.refetchGraph = {
            refetches += 1
            Task { await graph.load() }
        }

        // Launch phase (tokenless): the graph fetch 401s into the
        // full-screen error state — payload nil + .failed (the wire-proven
        // surface).
        await graph.load()
        guard case .failed(let message) = graph.phase else {
            Issue.record("expected the tokenless fetch to fail, got \(graph.phase)")
            return
        }
        #expect(message.contains("missing or invalid bearer token"))
        #expect(graph.payload == nil)
        #expect(service.graphAttempts == 1)

        // The user types the token in Settings (the SecureField binding's
        // writes, per keystroke) — silent by the 2026-12-07 contract.
        config.token = "tok2"
        try await Task.sleep(for: .milliseconds(200)) // let any stray task land
        #expect(service.graphAttempts == 1, "the keystroke save must NOT refetch (2026-12-07 report)")
        #expect(refetches == 0, "the refetch hook must stay silent per keystroke")

        // The DISCRETE connect action — the one deliberate network event.
        await model.connect()

        // The refetch hook's task is unstructured (AglogApp's exact shape):
        // bounded wait for it to land on the main actor.
        try await waitUntil { graph.phase == .populated }
        #expect(refetches == 1, "Connect fires exactly ONE refetch")
        #expect(service.graphAttempts == 2, "exactly ONE /graph request follows Connect")
        #expect(service.presentedToken == "tok2", "the refetch ran through the REBUILT client")
        #expect(graph.phase == .populated, "Connect recovers the error state WITHOUT the Retry button")
        #expect(service.metaAttempts == 1, "Connect fires exactly ONE /meta probe")
        #expect(model.state == .connected, "the probe flips the connection state through the fresh token")
    }

    /// The CLEAR counterpart: Connect with an EMPTY token (the Settings
    /// SecureField cleared / the keychain item removed) must make ZERO
    /// network calls — the tokenless client cannot authorize anything, so
    /// a fetch would be a doomed 401 round trip. Connect performs the
    /// honest reset of the connection surface instead. The CLEAR KEYSTROKE
    /// itself stays fully silent (2026-12-07: keystrokes never touch state
    /// — not even the reset; state settles via the poll or Connect).
    @Test("Connect with an EMPTY token resets the connection surface and makes zero network calls")
    func connectWithClearedTokenResetsWithoutNetworkCalls() async throws {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        let service = TokenGatedService()
        let model = AppModel(config: config) { config in
            service.presentedToken = config.token.isEmpty ? nil : config.token
            return service
        }
        let graph = GraphModel(service: { model.service })
        var refetches = 0
        model.refetchGraph = {
            refetches += 1
            Task { await graph.load() }
        }

        await graph.load() // the launch 401 (tokenless)
        #expect(service.graphAttempts == 1)
        config.token = "tok2" // the typing is silent
        await model.connect() // Connect → the refetch → populated
        try await waitUntil { graph.phase == .populated }
        #expect(refetches == 1)
        #expect(model.state == .connected)

        // The clear KEYSTROKE: the client rebuilds tokenless and NOTHING
        // else may happen — no refetch, and no state reset either.
        config.token = ""
        try await Task.sleep(for: .milliseconds(200)) // let any stray task land
        #expect(model.state == .connected, "a keystroke — even a clear — must not touch connection state")
        #expect(refetches == 1)
        #expect(service.graphAttempts == 2)

        // Connect with the empty token: the honest reset, zero network calls.
        await model.connect()
        try await Task.sleep(for: .milliseconds(200)) // let any stray task land
        #expect(model.state == .idle, "Connect with no token resets the connection surface (unknown until probed)")
        #expect(model.meta == nil)
        #expect(model.lastError == nil)
        #expect(service.metaAttempts == 1, "zero probes beyond the first Connect")
        #expect(service.graphAttempts == 2, "zero fetches beyond the launch + first Connect")
        #expect(refetches == 1, "the refetch hook must not fire for an empty token")
    }

    /// Connect also PROBES /meta so the connection state flips honestly
    /// through the fresh token: the launch-time tokenless probe reported
    /// disconnected; the fresh token's own probe result is the truth now.
    /// The keystroke save between the two probes proves it stays silent.
    @Test("Connect probes /meta so the connection state flips honestly")
    func connectProbesConnectionState() async throws {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        let service = TokenGatedService()
        let model = AppModel(config: config) { config in
            service.presentedToken = config.token.isEmpty ? nil : config.token
            return service
        }
        #expect(model.state == .idle)
        await model.probeOnce() // the launch-time tokenless probe: 401
        #expect(model.state == .disconnected)
        #expect(service.metaAttempts == 1)

        config.token = "tok2" // the keystroke save: rebuild only, silent
        try await Task.sleep(for: .milliseconds(200)) // let any stray task land
        #expect(service.metaAttempts == 1, "the keystroke save must NOT probe")
        #expect(model.state == .disconnected, "the keystroke save must NOT touch state")

        await model.connect()
        #expect(service.metaAttempts == 2, "Connect probes /meta through the rebuilt client")
        #expect(model.state == .connected, "the connection state flips to connected through the fresh token")
    }

    // MARK: - The discrete Connect action (user report 2026-12-07)

    /// USER REPORT 2026-12-07, verbatim: "in watching the automated testing,
    /// it looks like the GUI client tries to refresh the graph on every
    /// keystroke while the password is being entered. This is excessive and
    /// visually jarring. There should either be a discrete button or it
    /// should wait for some other discrete event."
    ///
    /// The SecureField's binding writes the token PER KEYSTROKE, and the
    /// 2026-12-04 wire-fix answered EVERY write with a `/meta` probe plus a
    /// full graph refetch — a probe + refetch storm during password entry.
    /// The NEW contract (the approved design): a keystroke save persists +
    /// rebuilds the client (cheap, local — the next probe, whenever it
    /// fires, uses the fresh secret) and NOTHING else. The one deliberate
    /// network event is the discrete `connect()` action (the Settings
    /// Connect button / Return in the token field); the poll loop
    /// re-reports connection state on its own within one ≤5 s cadence.
    @Test("Keystroke token save fires NO probe and NO refetch (2026-12-07 report)")
    func keystrokeTokenSaveFiresNoProbeOrRefetch() async throws {
        let config = Self.freshConfig()
        defer { Self.cleanup() }
        let service = TokenGatedService()
        let model = AppModel(config: config) { config in
            service.presentedToken = config.token.isEmpty ? nil : config.token
            return service
        }
        let graph = GraphModel(service: { model.service })
        var refetches = 0
        model.refetchGraph = {
            refetches += 1
            Task { await graph.load() }
        }

        // The exact wire event under test: the SecureField binding's write,
        // once per keystroke of "tok2" being typed.
        config.token = "t"
        config.token = "to"
        config.token = "tok2"

        try await Task.sleep(for: .milliseconds(300)) // let any stray task land

        #expect(
            service.presentedToken == "tok2",
            "each keystroke still REBUILDS the client with the fresh secret (the cheap, local half stays)"
        )
        #expect(service.metaAttempts == 0, "a keystroke must NOT probe /meta (the 2026-12-07 jank)")
        #expect(service.graphAttempts == 0, "a keystroke must NOT refetch the graph")
        #expect(refetches == 0, "the refetch hook must stay silent per keystroke")
        #expect(model.state == .idle, "a keystroke must not touch the connection state")
        #expect(model.meta == nil)
        #expect(model.lastError == nil)
    }
}
