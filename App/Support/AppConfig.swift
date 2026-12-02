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

    /// Bearer token (secret — Keychain-backed). Not observed by the observation macro
    /// to keep the secret out of any observable storage; views re-read it on demand.
    private var _token: String
    var token: String {
        get { _token }
        set {
            _token = newValue
            if newValue.isEmpty {
                KeychainStore.delete(service: keychainService, account: Self.tokenAccount)
            } else {
                try? KeychainStore.save(newValue, service: keychainService, account: Self.tokenAccount)
            }
        }
    }

    /// Fired when the base URL is edited so long-lived clients can be rebuilt. Internal plumbing.
    var baseURLStringDidExternallyChange: (() -> Void)?

    private static let tokenAccount = "bearer-token"

    init(
        defaults: UserDefaults = .standard,
        keychainService: String = "edu.upenn.parcc.aglog"
    ) {
        self.defaults = defaults
        self.keychainService = keychainService
        if let stored = defaults.string(forKey: Key.baseURL), !stored.isEmpty {
            self.baseURLString = stored
        } else {
            self.baseURLString = Self.defaultBaseURL
        }
        self.binaryPathOverride = defaults.string(forKey: Key.binaryPath) ?? ""
        self.defaultDays = defaults.object(forKey: Key.defaultDays) as? Int ?? Days.all.rawValue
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
