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

    // FR-17 backoff parameters (seconds).
    private let minimumPollInterval: TimeInterval = 5
    private let maximumPollInterval: TimeInterval = 30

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
        } catch {
            meta = nil
            state = .disconnected
            lastError = Self.describe(error)
        }
    }

    /// The persistent poll loop (FR-17): ≥ 5 s interval, backoff doubling to 30 s while
    /// down. Intended to run inside a SwiftUI `.task` so cancellation is structured.
    func run() async {
        var interval = minimumPollInterval
        while !Task.isCancelled {
            await probeOnce()
            interval = state == .connected ? minimumPollInterval : min(interval * 2, maximumPollInterval)
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    /// Rebuilds the client from the current config — called by the UI after the user
    /// edits the URL/token (base-URL edits also rebuild via the config callback).
    func clientDidReconfigure() {
        client = clientFactory(config)
    }

    // MARK: M1 connection proof — fetch the graph summary through the typed client

    func refreshGraphSummary() async {
        do {
            let graph = try await client.graph(days: config.defaultDays, project: nil)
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
        switch error {
        case let apiError as AglogAPIError:
            // Spec §3.1: render `message` verbatim.
            "\(apiError.code.rawValue): \(apiError.message)"
        case let httpError as AglogHTTPError:
            "HTTP \(httpError.httpStatusCode)"
        case let urlError as URLError:
            urlError.localizedDescription
        default:
            String(describing: error)
        }
    }
}
