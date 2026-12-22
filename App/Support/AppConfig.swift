import Foundation
import Security

// Persisted connection configuration (FR-19).
//
// Storage decision (documented per the M1 plan):
// - Base URL, server binary path override, and default time window → `UserDefaults`
//   (non-secret, per-user settings; NFR-3: nothing leaves the machine).
// - Bearer token → Keychain (it is a secret; UserDefaults is plaintext on disk).
// Both stores are injectable so tests can use isolated suites/services.

enum KeychainStore {
    /// Stores a generic-password secret. Overwrites any existing item for the service/account.
    static func save(_ secret: String, service: String, account: String) throws {
        delete(service: service, account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(secret.utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Removes the secret if present; not an error when absent.
    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// User-facing connection + behavior settings (FR-19), persisted per the storage decision above.
@MainActor
@Observable
final class AppConfig {
    /// Default server for a local `aglog serve` (spec §2).
    static let defaultBaseURL = "http://127.0.0.1:8787"

    private let defaults: UserDefaults
    private let keychainService: String

    private enum Key {
        static let baseURL = "connection.baseURL"
        static let binaryPath = "server.binaryPath"
        static let defaultDays = "graph.defaultDays"
        static let semanticK = "graph.semanticK"
        static let distributionMethod = "graph.distributionMethod"
        static let layoutEngine = "graph.layoutEngine"
        static let updateInterval = "updates.interval"
    }

    private enum Days: Int {
        case all = 0
    }

    var baseURLString: String {
        didSet {
            defaults.set(baseURLString, forKey: Key.baseURL)
            // Trigger a client rebuild on the next probe (the model reads this through makeClient()).
            baseURLStringDidExternallyChange?()
        }
    }

    /// Optional override for the `aglog serve` binary path; empty string = auto-probe (FR-18/FR-19).
    var binaryPathOverride: String {
        didSet { defaults.set(binaryPathOverride, forKey: Key.binaryPath) }
    }

    /// Default time window: 0 = All time (spec §3.2 `days` semantics).
    var defaultDays: Int {
        didSet { defaults.set(defaultDays, forKey: Key.defaultDays) }
    }

    /// Semantic grouping neighbor count (M2.6): `0` = Default (omit `k` —
    /// the server's own default, spec §3.2); otherwise the chosen value from
    /// {2, 3, 5, 8} (any positive integer is sent as-is; the server clamps).
    /// Persisted so the k choice survives relaunches.
    var semanticK: Int {
        didSet { defaults.set(semanticK, forKey: Key.semanticK) }
    }

    /// Grouped-layout distribution method (M2.11, plan Step 2e): Strict
    /// Bands (default) / Force Only / Auto. Persisted so the choice
    /// survives relaunches; unknown stored values fall back to the default
    /// (forward-compat with future methods).
    var distributionMethod: DistributionMethod {
        didSet { defaults.set(distributionMethod.rawValue, forKey: Key.distributionMethod) }
    }

    /// UNGROUPED layout engine id (P2 of the layout redesign): "atlas"
    /// (the default — deterministic ForceAtlas2 model with anchored
    /// incremental updates) / "frGrid" (the legacy FR engine). Persisted
    /// so the choice survives relaunches; unknown stored values coerce
    /// to the default through `LayoutEngineSelection.coerce` (the
    /// forward-compat pattern of DistributionMethod/UpdateInterval — a
    /// future engine id stored by a newer build degrades to the default
    /// here, never to a crash). The P4 menu surface writes this; P2
    /// wires GraphModel's engine seam to it.
    var layoutEngine: String {
        didSet { defaults.set(layoutEngine, forKey: Key.layoutEngine) }
    }

    /// Live-update interval (M2.12, plan Step 2f — USER-DIRECTED:
    /// "Control of the update interval may also be useful"): Auto (the
    /// existing healthy-cadence poll) / Every 5 Seconds / Every 30 Seconds /
    /// Off (revision comparison paused; connection health polling
    /// continues). The Settings picker and the View-menu item drive this
    /// ONE stored property. Unknown stored values coerce to Auto
    /// (`UpdateInterval.coerce`).
    var updateInterval: UpdateInterval {
        didSet { defaults.set(updateInterval.rawValue, forKey: Key.updateInterval) }
    }

    /// Bearer token (secret — Keychain-backed). Not observed by the observation macro
    /// to keep the secret out of any observable storage; views re-read it on demand.
    ///
    /// Single normalization point for the token (first-user auth fix): values are
    /// trimmed (`.whitespacesAndNewlines`) BEFORE `_token`, the Keychain write, and
    /// any client rebuilt from this config — tokens pasted from chat/terminal carry
    /// trailing whitespace that the server's constant-time compare rejects.
    private var _token: String
    var token: String {
        get { _token }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            _token = trimmed
            if trimmed.isEmpty {
                removeSecret()
                tokenStoreError = nil
            } else {
                do {
                    try persist(trimmed)
                    tokenStoreError = nil
                } catch {
                    // The setter cannot throw; surface the failure (with the
                    // OSStatus) so the UI can tell the user persistence failed —
                    // previously `try?` made this permanently invisible.
                    let status = (error as NSError).code
                    tokenStoreError = "Keychain save failed (OSStatus \(status)) — the token is kept for this session only."
                }
            }
            tokenDidExternallyChange?()
        }
    }

    /// Non-nil when the last Keychain write failed: the token is usable in memory
    /// for this session but will not survive relaunch. Settings renders this inline
    /// under the token field; cleared by the next successful save (or deletion).
    private(set) var tokenStoreError: String?

    /// Fired when the token changes so the long-lived client is rebuilt with the
    /// fresh secret. WITHOUT this, a token typed in Settings never reached the
    /// client built at launch (first run: Keychain empty → tokenless client →
    /// 401 "missing or invalid bearer token" on every retry).
    var tokenDidExternallyChange: (() -> Void)?

    /// Fired when the base URL is edited so long-lived clients can be rebuilt. Internal plumbing.
    var baseURLStringDidExternallyChange: (() -> Void)?

    /// FR-18: the private `aglog serve` child's loopback endpoint while it
    /// runs. Process-lifetime state — NEVER persisted (no UserDefaults key);
    /// `ServerLauncher` sets it on readiness and clears it on Stop/child death,
    /// which restores the user's persisted Base URL through
    /// `effectiveBaseURL`. Setting it fires the same external-change callback
    /// as a Base URL edit so the long-lived client is rebuilt immediately.
    var runtimeEndpoint: URL? {
        didSet { baseURLStringDidExternallyChange?() }
    }

    /// FR-18: the endpoint clients should actually use — the private child
    /// while it runs (`runtimeEndpoint`), otherwise the user's persisted
    /// Base URL. The launcher never modifies `baseURLString`.
    var effectiveBaseURL: URL? { runtimeEndpoint ?? baseURL }

    private static let tokenAccount = "bearer-token"

    /// Injectable persistence so tests can exercise the Keychain-failure surface.
    /// Defaults to the real Keychain; `AppConfig` is `@MainActor` so the closures
    /// always run on main.
    private let persist: (String) throws -> Void
    private let removeSecret: () -> Void

    init(
        defaults: UserDefaults = .standard,
        keychainService: String = "edu.upenn.parcc.aglog",
        persist: ((String) throws -> Void)? = nil,
        removeSecret: (() -> Void)? = nil
    ) {
        self.defaults = defaults
        self.keychainService = keychainService
        self.persist = persist ?? { try KeychainStore.save($0, service: keychainService, account: Self.tokenAccount) }
        self.removeSecret = removeSecret ?? { KeychainStore.delete(service: keychainService, account: Self.tokenAccount) }
        if let stored = defaults.string(forKey: Key.baseURL), !stored.isEmpty {
            self.baseURLString = stored
        } else {
            self.baseURLString = Self.defaultBaseURL
        }
        self.binaryPathOverride = defaults.string(forKey: Key.binaryPath) ?? ""
        self.defaultDays = defaults.object(forKey: Key.defaultDays) as? Int ?? Days.all.rawValue
        self.semanticK = defaults.object(forKey: Key.semanticK) as? Int ?? 0
        self.distributionMethod = DistributionMethod(
            rawValue: defaults.string(forKey: Key.distributionMethod) ?? ""
        ) ?? .defaultMethod
        self.layoutEngine = LayoutEngineSelection.coerce(defaults.string(forKey: Key.layoutEngine))
        self.updateInterval = UpdateInterval.coerce(defaults.string(forKey: Key.updateInterval))
        self._token = KeychainStore.read(service: keychainService, account: Self.tokenAccount) ?? ""
    }

    var baseURL: URL? {
        var normalized = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.contains("://") { normalized = "http://" + normalized }
        return URL(string: normalized)
    }

    /// FR-18/FR-19: explicit binary path if configured, else `nil` (the caller auto-probes).
    var configuredBinaryURL: URL? {
        let trimmed = binaryPathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed)
    }
}
