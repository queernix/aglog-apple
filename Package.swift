// swift-tools-version: 6.0
//
// Swift Package manifest for the SAME sources the Aglog.xcodeproj macOS target builds
// (universal-ready: the package is the shared-code surface; future iPadOS/iOS targets
// consume it unchanged). This lets `swift build` / `swift test` run the full M1 test
// suite (fixture conformance + live connection) without an app bundle — and is the
// CI path on hosts where the Xcode app runtime (CoreSimulator packages) is unavailable.
//
// NOTE: `xcodebuild -scheme Aglog test` is the primary acceptance command (spec plan
// Task 21); this manifest does not replace the Xcode project for GUI development.

import PackageDescription

let package = Package(
    name: "Aglog",
    platforms: [
        .macOS("26.0")
    ],
    targets: [
        .executableTarget(
            name: "Aglog",
            path: "App",
            // Asset catalogs are Xcode-project resources; SwiftPM does not compile them.
            exclude: ["Resources"]
        ),
        .testTarget(
            name: "AglogTests",
            dependencies: ["Aglog"],
            path: "Tests"
        )
    ]
)
