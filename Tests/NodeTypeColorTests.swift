import Testing
import Foundation
@testable import Aglog

/// Asset-catalog node-type colors (spec FR-4/§5/§6.2: 8 colors, light + dark
/// variants, consistent naming) — a pure file-presence + naming test; color
/// *rendering* is verified visually in the milestone checklists.
@Suite("Node type colors")
struct NodeTypeColorTests {
    /// Repo-root lookup mirrors `Tests/FixtureLoader.swift`'s depth convention.
    private static let assetsDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Tests/
        .deletingLastPathComponent()  // repo root
        .appending(path: "App/Resources/Assets.xcassets", directoryHint: .isDirectory)

    @Test func everyNodeTypeHasAColorsetWithDarkVariant() throws {
        for type in NodeType.allCases {
            let colorset = Self.assetsDirectory
                .appending(path: NodeTypeColor.assetName(for: type) + ".colorset", directoryHint: .isDirectory)
            #expect(FileManager.default.fileExists(atPath: colorset.path), "missing \(colorset.lastPathComponent)")

            // The colorset must define BOTH appearances (light default + dark).
            let contentsURL = colorset.appending(path: "Contents.json")
            let data = try Data(contentsOf: contentsURL)
            let contents = try #require(
                try JSONSerialization.jsonObject(with: data) as? [String: Any]
            )
            let colors = try #require(contents["colors"] as? [[String: Any]])
            let dark = colors.contains { entry in
                let appearances = entry["appearances"] as? [[String: Any]]
                return appearances?.contains { $0["value"] as? String == "dark" } == true
            }
            #expect(dark, "\(type.rawValue) colorset lacks a dark variant")
        }
    }

    @Test func assetNamesFollowTheStableConvention() {
        // Consistent app-wide naming: `NodeType` + the normative wire type name.
        for type in NodeType.allCases {
            #expect(NodeTypeColor.assetName(for: type) == "NodeType" + type.rawValue)
        }
        #expect(Set(NodeType.allCases.map { NodeTypeColor.assetName(for: $0) }).count == 8)
    }
}
