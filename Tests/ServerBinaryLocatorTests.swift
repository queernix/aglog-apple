import Testing
import Foundation
@testable import Aglog

/// FR-18 GUI-PATH probing order, exercised with injected paths so the test never
/// touches the real file system: `~/.local/bin` → `/opt/homebrew/bin` →
/// `/usr/local/bin` → `PATH` entries in order.
@Suite("FR-18 server binary GUI-PATH probing")
struct ServerBinaryLocatorTests {
    private let home = URL(fileURLWithPath: "/fake/home")

    @Test func probesHomeLocalBinFirst() {
        let found = Set(["/fake/home/.local/bin/aglog"])
        let url = ServerBinaryLocator.locate(
            homeDirectory: home,
            environment: ["PATH": "/opt/homebrew/bin:/usr/local/bin"],
            isExecutable: { found.contains($0.path) }
        )
        #expect(url?.path == "/fake/home/.local/bin/aglog")
    }

    @Test func fallsThroughToOptHomebrewThenUsrLocal() {
        let found = Set(["/opt/homebrew/bin/aglog", "/usr/local/bin/aglog"])
        let url = ServerBinaryLocator.locate(
            homeDirectory: home,
            environment: ["PATH": ""],
            isExecutable: { found.contains($0.path) }
        )
        #expect(url?.path == "/opt/homebrew/bin/aglog")

        let foundOnlyUsrLocal = Set(["/usr/local/bin/aglog"])
        let url2 = ServerBinaryLocator.locate(
            homeDirectory: home,
            environment: ["PATH": ""],
            isExecutable: { foundOnlyUsrLocal.contains($0.path) }
        )
        #expect(url2?.path == "/usr/local/bin/aglog")
    }

    @Test func scansPathInOrderWhenNoFixedProbeHits() {
        let found = Set(["/custom/second/aglog"])
        let url = ServerBinaryLocator.locate(
            homeDirectory: home,
            environment: ["PATH": "/custom/first:/custom/second"],
            isExecutable: { found.contains($0.path) }
        )
        #expect(url?.path == "/custom/second/aglog")
    }

    @Test func returnsNilWhenNothingResolves() {
        let url = ServerBinaryLocator.locate(
            homeDirectory: home,
            environment: ["PATH": "/a:/b"],
            isExecutable: { _ in false }
        )
        #expect(url == nil)
    }

    @Test func pathEntriesAreParsedInOrderWithoutEmpties() {
        #expect(ServerBinaryLocator.pathEntries(from: ["PATH": "/a:/b::/c"]) == ["/a", "/b", "/c"])
        #expect(ServerBinaryLocator.pathEntries(from: [:]) == [])
    }
}
