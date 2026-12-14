// swift-tools-version: 6.0
import PackageDescription

/// `refbin-mcp`: a stdio MCP server that lets AI assistants search and organise the library
/// open in Refbin, through Refbin's Local REST API. It is shipped in
/// Refbin.app/Contents/Helpers and has no dependency on the app's own code.
let package = Package(
    name: "RefbinMCP",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RefbinMCPKit", targets: ["RefbinMCPKit"]),
        .executable(name: "refbin-mcp", targets: ["refbin-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1"),
        // Tests only: a real Refbin REST API over a temporary library.
        .package(path: "../RefbinCore"),
    ],
    targets: [
        .target(
            name: "RefbinMCPKit",
            dependencies: [.product(name: "MCP", package: "swift-sdk")]
        ),
        .executableTarget(
            name: "refbin-mcp",
            dependencies: ["RefbinMCPKit", .product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "RefbinMCPTests",
            dependencies: [
                "RefbinMCPKit", "refbin-mcp",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "RefbinCore", package: "RefbinCore"),
            ]
        ),
    ]
)
