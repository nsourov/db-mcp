// swift-tools-version: 6.2
import Foundation
import PackageDescription

let coreLib = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../core/target/release")
    .standardized.path

let package = Package(
    name: "DBMCP",
    platforms: [.macOS(.v26)],
    targets: [
        .systemLibrary(name: "CDbMcp", path: "Sources/CDbMcp"),
        .executableTarget(
            name: "DBMCP",
            dependencies: ["CDbMcp"],
            path: "Sources/DBMCP",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L\(coreLib)"]),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"),
                .linkedLibrary("iconv"),
            ]
        ),
    ]
)
