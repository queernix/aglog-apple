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

    @Test func emptyPathFallsBackToHomeWhenNoCandidateExists() throws {
        let start = BinaryPickerStartDirectory.resolve(
            currentPath: "",
            home: home,
            fileExists: { _ in false }
        )
        #expect(start == home)
    }
}

/// Settings > Launch executables-only selection predicate: directories stay
/// selectable (navigation must keep working), files only when executable.
/// Fixtures are created under a fresh temporary directory via FileManager
/// (`setAttributes(.posixPermissions)`) and removed in every case — hermetic.
@Suite("Settings binary picker executables filter")
struct BinaryPickerExecutableFilterTests {
    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "aglog-picker-fixtures-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeFile(
        _ name: String,
        permissions: Int,
        in directory: URL
    ) throws -> URL {
        let url = directory.appending(path: name)
        FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
        return url
    }

    @Test func executableFileIsSelectable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = try makeFile("executable-tool", permissions: 0o755, in: directory)
        #expect(BinaryPickerExecutableFilter.isSelectable(executable))
    }

    @Test func nonExecutableFileIsNotSelectable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = try makeFile("plain-file", permissions: 0o644, in: directory)
        #expect(!BinaryPickerExecutableFilter.isSelectable(plain))
    }

    @Test func directoryIsSelectable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        #expect(BinaryPickerExecutableFilter.isSelectable(nested))
        #expect(BinaryPickerExecutableFilter.isSelectable(directory),
                "directory navigation keeps working")
    }

    @Test func symlinkToExecutableIsSelectable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = try makeFile("target-executable", permissions: 0o755, in: directory)
        let link = directory.appending(path: "link-to-executable")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        #expect(BinaryPickerExecutableFilter.isSelectable(link),
                "isExecutableFile(atPath:) follows symlinks, so the link stays selectable")
    }

    @Test func symlinkToNonExecutableIsNotSelectable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = try makeFile("target-plain", permissions: 0o644, in: directory)
        let link = directory.appending(path: "link-to-plain")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        #expect(!BinaryPickerExecutableFilter.isSelectable(link),
                "a symlink to a plain file is grayed out")
    }
}