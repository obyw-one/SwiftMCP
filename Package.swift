// swift-tools-version: 6.0

import PackageDescription

// NOTE: Official Swift MCP SDK exists at https://github.com/modelcontextprotocol/swift-sdk
// Decision: SwiftMCP is built self-contained (NOT depending on the official SDK) for two reasons:
//   1. Wire-format compatibility — ShikkiMCP uses protocolVersion "2024-11-05"; official SDK uses "2025-11-25"
//   2. Zero-dependency footprint — tools like shi-discovery benefit from a minimal runtime
// See packages/SwiftMCP/README.md for the full rationale.

let package = Package(
    name: "SwiftMCP",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v18),
        .visionOS(.v2),
        .watchOS(.v10),
    ],
    products: [
        .library(name: "SwiftMCPCore", targets: ["SwiftMCPCore"]),
        .library(name: "SwiftMCPHTTPServer", targets: ["SwiftMCPHTTPServer"]),
        .library(name: "SwiftMCPHTTPClientApple", targets: ["SwiftMCPHTTPClientApple"]),
        .library(name: "SwiftMCPHTTPClientNIO", targets: ["SwiftMCPHTTPClientNIO"]),
        .library(name: "SwiftMCPServer", targets: ["SwiftMCPServer"]),
        .library(name: "SwiftMCPTesting", targets: ["SwiftMCPTesting"]),
        .library(name: "SwiftMCPConfig", targets: ["SwiftMCPConfig"]),
        .library(name: "SwiftMCPClient", targets: ["SwiftMCPClient"]),
        .library(name: "SwiftMCPOutput", targets: ["SwiftMCPOutput"]),
        .library(name: "SwiftLSPMCP", targets: ["SwiftLSPMCP"]),
        .library(name: "SwiftLSPMCPTestSupport", targets: ["SwiftLSPMCPTestSupport"]),
        .executable(name: "swift-lsp-mcp", targets: ["swift-lsp-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.22.0"),
        .package(url: "https://github.com/obyw-one/NetKit.git", from: "3.5.0"),
        .package(url: "https://github.com/shikki-io/ShellKit.git", from: "0.16.0"),
        .package(url: "https://github.com/shikki-io/shikki-plugin-api.git", from: "0.31.0"),
        .package(url: "https://github.com/toon-format/toon-swift.git", from: "0.5.2"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.28.0"),
    ],
    targets: [
        // MARK: - SwiftMCPCore
        // JSON-RPC envelope types, MCP protocol structs, MCPTool protocol,
        // JSONValue, JSONSchema (manual dict approach — Codable generation deferred).
        .target(
            name: "SwiftMCPCore",
            dependencies: [
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),

        // MARK: - SwiftMCPServer
        // MCPServer actor: stdio transport + tool registry + dispatch + robustness.
        .target(
            name: "SwiftMCPServer",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "Logging", package: "swift-log"),
            ]
        ),

        // MARK: - SwiftMCPConfig
        // The `.mcp.json` CLIENT-configuration document: a typed Codable model
        // with a merging, idempotent writer. Foundation only, so it builds on
        // Linux; it deliberately links Core (for `JSONValue`) and NOT Server —
        // a consumer that writes a config file must not link an MCP server.
        // WHY: linkage is proven by building a consumer, not by reading the dependency graph.
        .target(name: "SwiftMCPConsumer", dependencies: ["SwiftMCPCore"]),

        // WHY: an HTTP server needs a process and a socket, so it exists on macOS and Linux only.
        .target(
            name: "SwiftMCPHTTPServer",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
            ]
        ),

        .target(
            name: "SwiftMCPConfig",
            dependencies: ["SwiftMCPCore"]
        ),

        // MARK: - SwiftMCPClient
        // The stdio CLIENT transport: an MCP server run as a child process over
        // pipes, with its reply mailbox and stderr tail. ShellKit owns the launch.
        .target(
            name: "SwiftMCPClient",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "NetKit", package: "NetKit"),
                // WHY: process spawning exists on macOS and Linux only; the rest of the client is portable.
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),

        // MARK: - SwiftMCPOutput
        .target(
            name: "SwiftMCPOutput",
            dependencies: [
                "SwiftMCPCore",
                "SwiftMCPServer",
                .product(name: "ShikkiPluginAPI", package: "shikki-plugin-api"),
                .product(name: "ToonFormat", package: "toon-swift"),
            ]
        ),

        // MARK: - StreamingProbe
        .target(
            name: "StreamingProbe",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "ShellKitTerminal", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
            ]
        ),

        // MARK: - StreamingProbeCLI
        .executableTarget(
            name: "StreamingProbeCLI",
            dependencies: ["StreamingProbe"]
        ),

        // MARK: - SwiftMCPTesting
        // Test helpers: synthetic stdin/stdout pipes, fixture loaders, timeout assertions.
        .target(
            name: "SwiftMCPTesting",
            dependencies: [
                "SwiftMCPCore",
                "SwiftMCPServer",
            ]
        ),

        // MARK: - Tests
        .testTarget(name: "SwiftMCPPlatformsTests", dependencies: ["SwiftMCPCore"]),
        // WHY: URLSession is present on every Apple platform, so the client half reaches tvOS and visionOS.
        .target(
            name: "SwiftMCPHTTPClientApple",
            dependencies: ["SwiftMCPCore"]
        ),
        // WHY: the Linux client rides the substrate the streaming probe measured.
        .target(
            name: "SwiftMCPHTTPClientNIO",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "AsyncHTTPClient", package: "async-http-client", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "NIOFoundationCompat", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.macOS, .linux])),
            ]
        ),
        .testTarget(name: "SwiftMCPStreamableServerTests", dependencies: ["SwiftMCPHTTPServer"]),
        .testTarget(
            name: "SwiftMCPStreamableClientTests",
            dependencies: [
                "SwiftMCPHTTPClientApple", "SwiftMCPHTTPClientNIO", "SwiftMCPHTTPServer",
                "SwiftMCPServer", "SwiftMCPOutput",
            ]
        ),

        .testTarget(
            name: "SwiftMCPCoreTests",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ]
        ),
        .testTarget(
            name: "SwiftMCPServerTests",
            dependencies: [
                "SwiftMCPCore",
                "SwiftMCPServer",
                "SwiftMCPTesting",
            ]
        ),
        .testTarget(
            name: "SwiftMCPClientTests",
            dependencies: [
                "SwiftMCPClient",
                "SwiftMCPCore",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "NetKit", package: "NetKit"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "SwiftMCPConfigTests",
            dependencies: ["SwiftMCPConfig"]
        ),
        .testTarget(
            name: "SwiftMCPOutputTests",
            dependencies: [
                "SwiftMCPCore",
                "SwiftMCPOutput",
                .product(name: "ShikkiPluginAPI", package: "shikki-plugin-api"),
                .product(name: "ToonFormat", package: "toon-swift"),
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "StreamingProbeTests",
            dependencies: [
                "StreamingProbe",
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
            ]
        ),
        .testTarget(
            name: "SwiftMCPTestingTests",
            dependencies: [
                "SwiftMCPCore",
                "SwiftMCPServer",
                "SwiftMCPTesting",
            ]
        ),

        // MARK: - SwiftLSPMCP
        .target(
            name: "SwiftLSPMCP",
            dependencies: [
                "SwiftMCPCore",
                .product(name: "ShellKit", package: "ShellKit", condition: .when(platforms: [.macOS, .linux])),
                .product(name: "CoreKit", package: "CoreKit"),
            ]
        ),
        .target(
            name: "SwiftLSPMCPTestSupport",
            dependencies: ["SwiftLSPMCP"]
        ),
        .executableTarget(
            name: "swift-lsp-mcp",
            dependencies: [
                "SwiftLSPMCP",
                "SwiftMCPCore",
                "SwiftMCPServer",
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "SwiftLSPMCPTests",
            dependencies: [
                "SwiftLSPMCP",
                "SwiftLSPMCPTestSupport",
                "SwiftMCPCore",
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
    ]
)
