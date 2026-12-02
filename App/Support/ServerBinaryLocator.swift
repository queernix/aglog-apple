import Foundation

/// FR-18 — GUI-PATH probing for the `aglog serve` binary.
///
/// GUI-launched apps do not inherit the shell `PATH`, so when the user asks the app to
/// start a server (M4 affordance) and no explicit binary path is configured (FR-19),
/// the default resolves `aglog` by probing, in this order (spec §18, normative):
///
///   1. `~/.local/bin`
///   2. `/opt/homebrew/bin`
///   3. `/usr/local/bin`
///   4. `PATH` — each entry, in order
///
/// The probe is a pure, injectable function so it is unit-testable and portable;
/// the `Process`-based launch itself is the M4 `ServerLauncher` (isolated there because
/// process spawning is macOS-only in a universal codebase).
public enum ServerBinaryLocator {
    public static let binaryName = "aglog"

    /// Absolute directories probed before `PATH` (spec FR-18 order).
    public static var guiProbeDirectories: [String] {
        ["/opt/homebrew/bin", "/usr/local/bin"]
    }

    /// Resolves the `aglog` binary per the FR-18 order, or `nil` when nothing is found.
    ///
    /// - Parameters:
    ///   - homeDirectory: base for `~/.local/bin` (injectable for tests).
    ///   - environment: environment mapping (injectable for tests; reads `PATH` from it).
    ///   - isExecutable: predicate for "an executable file exists at this path"
    ///     (injectable for tests; default asks the file system).
    public static func locate(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) }
    ) -> URL? {
        // 1. ~/.local/bin/aglog
        let homeCandidate = homeDirectory
            .appending(path: ".local", directoryHint: .isDirectory)
            .appending(path: "bin", directoryHint: .isDirectory)
            .appending(path: binaryName)
        if isExecutable(homeCandidate) { return homeCandidate }

        // 2–3. /opt/homebrew/bin, /usr/local/bin
        for directory in guiProbeDirectories {
            let candidate = URL(fileURLWithPath: directory).appending(path: binaryName)
            if isExecutable(candidate) { return candidate }
        }

        // 4. PATH, in order
        for directory in pathEntries(from: environment) {
            let candidate = URL(fileURLWithPath: directory).appending(path: binaryName)
            if isExecutable(candidate) { return candidate }
        }

        return nil
    }

    static func pathEntries(from environment: [String: String]) -> [String] {
        environment["PATH"]?
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init) ?? []
    }
}
