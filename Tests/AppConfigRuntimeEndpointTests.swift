import Testing
import Foundation
@testable import Aglog

/// FR-18: `runtimeEndpoint` is process-lifetime state, NEVER a persisted
/// setting. It shadows the user's Base URL while the private child runs and
/// must leave the UserDefaults suite byte-for-byte untouched.
@MainActor
@Suite("AppConfig runtime endpoint (FR-18)")
struct AppConfigRuntimeEndpointTests {
    private static func makeConfig() -> (config: AppConfig, defaults: UserDefaults, cleanup: () -> Void) {
        let suite = "aglog-runtime-endpoint-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.runtime.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        return (config, defaults, {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        })
    }

    @Test func runtimeEndpointDefaultsToNil() {
        let (config, _, cleanup) = Self.makeConfig()
        defer { cleanup() }
        #expect(config.runtimeEndpoint == nil)
        #expect(config.effectiveBaseURL == config.baseURL)
    }

    @Test func settingRuntimeEndpointPersistsNothing() {
        let (config, defaults, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let before = defaults.dictionaryRepresentation()
        config.runtimeEndpoint = URL(string: "http://127.0.0.1:51234")
        let after = defaults.dictionaryRepresentation()
        #expect(before.keys.sorted() == after.keys.sorted(), "runtimeEndpoint must not add a UserDefaults key")
        for key in before.keys {
            #expect(String(describing: before[key]) == String(describing: after[key]), "key \(key) changed")
        }
        // The persisted Base URL itself is untouched by the launcher.
        #expect(config.baseURLString == AppConfig.defaultBaseURL)
    }

    @Test func effectiveBaseURIPrefersRuntimeAndFallsBackToPersisted() {
        let (config, _, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.baseURLString = "http://127.0.0.1:9999"
        let runtime = URL(string: "http://127.0.0.1:51235")!
        #expect(config.effectiveBaseURL == URL(string: "http://127.0.0.1:9999"))
        config.runtimeEndpoint = runtime
        #expect(config.effectiveBaseURL == runtime)
        config.runtimeEndpoint = nil
        #expect(config.effectiveBaseURL == URL(string: "http://127.0.0.1:9999"))
    }

    @Test func settingRuntimeEndpointFiresTheExternalChangeCallback() {
        let (config, _, cleanup) = Self.makeConfig()
        defer { cleanup() }
        var changes = 0
        config.baseURLStringDidExternallyChange = { changes += 1 }
        config.runtimeEndpoint = URL(string: "http://127.0.0.1:51236")
        #expect(changes == 1)
        config.runtimeEndpoint = nil
        #expect(changes == 2)
    }
}