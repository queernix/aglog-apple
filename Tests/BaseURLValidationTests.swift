import Testing
import Foundation
@testable import Aglog

/// Regression: a malformed Base URL typed/pasted in Settings must never crash
/// the production app. The Settings field writes `AppConfig.baseURLString` per
/// edit, which fires AppModel's client-invalidation callback; the production
/// client factory used to `fatalError` when `URL(string:)` rejected the value.
///
/// The test deliberately constructs `AppModel(config:)` WITHOUT an injected
/// client factory: that is the production path the app itself uses.
@MainActor
@Suite("Malformed Base URL recovery (production client factory)", .serialized)
struct BaseURLValidationTests {
    private static let keychainService = "edu.upenn.parcc.aglog.tests.base-url-validation"

    private static func freshConfig() -> (config: AppConfig, cleanup: () -> Void) {
        // Parameterized cases can run concurrently; each gets its own defaults
        // suite so one case's malformed write cannot seed another case's launch.
        let suiteName = "aglog-base-url-validation-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: keychainService,
            persist: { _ in },
            removeSecret: {}
        )
        return (config, {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        })
    }

    @Test(arguments: ["http://[", "http://[::1", "http://foo bar", "http://localhost:abc"])
    func malformedBaseURLEditKeepsTheWorkingClientAndRecoversOnTheNextValidEdit(
        malformed: String
    ) throws {
        let (config, cleanup) = Self.freshConfig()
        defer { cleanup() }
        let model = AppModel(config: config)
        let originalClient = try #require(model.service as? ApiClient)
        #expect(originalClient.baseURL.absoluteString == AppConfig.defaultBaseURL)

        // The exact production callback path: the Settings TextField binding
        // writes baseURLString, which invalidates the client synchronously.
        config.baseURLString = malformed

        #expect(config.baseURL == nil)
        #expect(model.lastError == "Invalid base URL")
        #expect(model.state == .disconnected)
        // No factory replacement on invalid input: the last working client
        // stays in place, so a later valid edit has something to rebuild from.
        #expect((model.service as? ApiClient) === originalClient)

        // Recovery is setter-driven; no relaunch and no Connect required.
        config.baseURLString = "http://127.0.0.1:9876"

        let rebuiltClient = try #require(model.service as? ApiClient)
        #expect(rebuiltClient !== originalClient)
        #expect(rebuiltClient.baseURL.absoluteString == "http://127.0.0.1:9876")
        #expect(model.lastError == nil)
        #expect(model.state == .idle)
    }

    @Test func malformedStoredBaseURLAtLaunchSurfacesInsteadOfCrashing() throws {
        let (config, cleanup) = Self.freshConfig()
        defer { cleanup() }
        // Persist the malformed value through the public setter BEFORE the
        // model exists; construction then follows the launch-with-bad-config
        // path (no callback fires yet).
        config.baseURLString = "http://[::1"
        let model = AppModel(config: config)

        #expect(config.baseURL == nil)
        #expect(model.lastError == "Invalid base URL")
        #expect(model.state == .disconnected)

        config.baseURLString = AppConfig.defaultBaseURL
        let rebuiltClient = try #require(model.service as? ApiClient)
        #expect(rebuiltClient.baseURL.absoluteString == AppConfig.defaultBaseURL)
        #expect(model.lastError == nil)
        #expect(model.state == .idle)
    }
}