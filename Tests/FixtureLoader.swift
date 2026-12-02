import Foundation

/// Locates the **vendored** conformance fixtures (spec §3.3) relative to this source
/// file: `Tests/FixtureLoader.swift` → repo root → `Vendor/aglog-spec/fixtures/v1`.
///
/// Per the vendoring decision (see `Vendor/README.md`), client tests decode ONLY the
/// vendored copies — there is zero build/test-time dependence on the core aglog repo.
///
/// If this file moves within the repo, adjust `repoRootDepth` accordingly.
enum Fixtures {
    private static let directory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root
        .appending(path: "Vendor/aglog-spec/fixtures/v1", directoryHint: .isDirectory)

    static var vendoredDirectory: URL { directory }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appending(path: name))
    }

    static func decode<T: Decodable>(_ type: T.Type, from name: String) throws -> T {
        try JSONDecoder().decode(type, from: data(name))
    }
}
