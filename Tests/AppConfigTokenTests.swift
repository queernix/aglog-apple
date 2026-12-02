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
}
