import Testing
import Foundation
@testable import Aglog

/// Settings > Launch native open-panel start directory. All cases inject `home`
/// and `fileExists` so the resolution order is exercised without touching the
/// real file system.
@Suite("Settings binary picker start directory")
struct BinaryPickerTests {
    private let home = URL(fileURLWithPath: "/fake/home")

    @Test func currentPathWithExistingParentStartsAtThatParent() {
        var probed: [String] = []
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "/fake/home/bin/aglog",
            home: home,
            fileExists: { path in
                probed.append(path)
                return path == "/fake/home/bin"
            }
        )
        #expect(start.path == "/fake/home/bin")
        #expect(probed == ["/fake/home/bin"], "the parent is the only existence check")
    }

    @Test func emptyPathPrefersHomeLocalBinWhenItExists() {
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "",
            home: home,
            fileExists: { $0 == "/fake/home/.local/bin" }
        )
        #expect(start.path == "/fake/home/.local/bin")
    }

    @Test func emptyPathFallsBackToUsrLocalBinWhenHomeLocalBinIsMissing() {
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "",
            home: home,
            fileExists: { $0 == "/usr/local/bin" }
        )
        #expect(start.path == "/usr/local/bin")
    }

    @Test func emptyPathPrefersHomeLocalBinWhenBothMiddleCandidatesExist() {
        let both = ["/fake/home/.local/bin", "/usr/local/bin"]
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "",
            home: home,
            fileExists: { both.contains($0) }
        )
        #expect(start.path == "/fake/home/.local/bin",
                "the documented order puts ~/.local/bin ahead of /usr/local/bin")
    }

    @Test func emptyPathFallsBackToHomeWhenNoCandidateExists() {
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "",
            home: home,
            fileExists: { _ in false }
        )
        #expect(start == home)
    }
}