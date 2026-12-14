// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RefbinCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RefbinCore", targets: ["RefbinCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "RefbinCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "RefbinCoreTests",
            dependencies: ["RefbinCore"],
            // Plugin fixtures are read from the source tree, not bundled.
            exclude: ["Fixtures"]
        ),
    ]
)
