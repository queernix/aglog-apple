import Testing
import Foundation
@testable import Aglog

/// FR-18: `AppModel` must route through `config.effectiveBaseURL` — the
/// private child's runtime endpoint shadows the persisted Base URL, and
/// Stop/child-death restores it. The production factory must never require a
/// valid persisted URL while a runtime endpoint is active.
@MainActor
@Suite("AppModel runtime endpoint (FR-18)")
struct AppModelRuntimeEndpointTests {
    private static func makeConfig() -> (config: AppConfig, cleanup: () -> Void) {
        let suite = "aglog-appmodel-runtime-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfig(
            defaults: defaults,
            keychainService: "edu.upenn.parcc.aglog.tests.appmodel-runtime.\(suite)",
            persist: { _ in },
            removeSecret: {}
        )
        return (config, {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        })
    }

    @Test func injectedFactorySeesTheRuntimeEndpointAndProbeConnects() async {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        let service = PreviewFixtureService()
        var factoryURLs: [URL?] = []
        let model = AppModel(config: config) { config in
            factoryURLs.append(config.effectiveBaseURL)
            return service
        }
        let runtime = URL(string: "http://127.0.0.1:54329")!
        #expect(factoryURLs == [URL(string: AppConfig.defaultBaseURL)!])

        config.runtimeEndpoint = runtime

        #expect(factoryURLs.last == runtime, "the runtime endpoint must rebuild the client through effectiveBaseURL")
        await model.probeOnce()
        #expect(model.state == .connected)
        #expect(model.meta != nil)
        #expect(model.lastError == nil)
    }

    @Test func productionClientUsesTheRuntimeEndpointEvenWithAMalformedPersistedBaseURL() throws {
        let (config, cleanup) = Self.makeConfig()
        defer { cleanup() }
        config.baseURLString = "http://["
        let model = AppModel(config: config) // production factory
        #expect(model.state == .disconnected)
        #expect(model.lastError == "Invalid base URL")

        let runtime = URL(string: "http://127.0.0.1:54330")!
        config.runtimeEndpoint = runtime

        let client = try #require(model.service as? ApiClient)
        #expect(client.baseURL == runtime, "productionClient must read config.effectiveBaseURL, not baseURL")
        #expect(model.lastError == nil)
        #expect(model.state == .idle)

        config.runtimeEndpoint = nil
        #expect(model.state == .disconnected)
        #expect(model.lastError == "Invalid base URL")
    }

    // MARK: - Source-structure gate (RecoveryResyncTests discipline)

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Tests/
        .deletingLastPathComponent() // repo root

    private static func code(_ relativePath: String) throws -> String {
        let source = try String(
            contentsOf: repoRoot.appending(path: relativePath),
            encoding: .utf8
        )
        return source
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("/") }
            .joined(separator: "\n")
    }

    private static func region(
        from startAnchor: String,
        to endAnchor: String,
        in source: String
    ) throws -> Substring {
        let start = try #require(source.range(of: startAnchor)).lowerBound
        let rest = source[start...]
        let end = try #require(rest.range(of: endAnchor)).upperBound
        return source[start..<end]
    }

    @Test func productionClientAndProbeGuardsReadEffectiveBaseURL() throws {
        let appModel = try Self.code("App/AppModel.swift")
        let production = try Self.region(
            from: "private static func productionClient",
            to: "private func rebuildClientAfterConfigurationChange",
            in: appModel
        )
        #expect(production.contains("config.effectiveBaseURL"),
                "productionClient must build from effectiveBaseURL so the runtime endpoint wins")

        let rebuild = try Self.region(
            from: "private func rebuildClientAfterConfigurationChange",
            to: "func probeOnce",
            in: appModel
        )
        #expect(rebuild.contains("config.effectiveBaseURL"),
                "the rebuild guard must accept a valid runtime endpoint even when the persisted URL is malformed")

        let probe = try Self.region(
            from: "func probeOnce",
            to: "func connect()",
            in: appModel
        )
        #expect(probe.contains("config.effectiveBaseURL"),
                "probeOnce must guard on effectiveBaseURL — the runtime URL is always valid")
    }
}