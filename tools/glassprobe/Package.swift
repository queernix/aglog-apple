// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "glassprobe",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "glassprobe", path: "Sources/glassprobe")
    ]
)
