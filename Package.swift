// swift-tools-version: 6.2

import PackageDescription

let swift62Settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "shikki-lsp-mcp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ShikkiLSPMCP", targets: ["ShikkiLSPMCP"]),
        .library(name: "ShikkiLSPMCPTestSupport", targets: ["ShikkiLSPMCPTestSupport"]),
        .executable(name: "shikki-lsp-mcp", targets: ["shikki-lsp-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/obyw-one/SwiftMCP.git", from: "0.11.0"),
        .package(url: "https://github.com/shikki-io/ShellKit", from: "0.15.0"),
        .package(url: "https://github.com/obyw-one/CoreKit.git", from: "0.23.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "ShikkiLSPMCP",
            dependencies: [
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
                .product(name: "ShellKit", package: "ShellKit"),
                .product(name: "CoreKit", package: "CoreKit"),
            ],
            swiftSettings: swift62Settings
        ),
        .target(
            name: "ShikkiLSPMCPTestSupport",
            dependencies: ["ShikkiLSPMCP"],
            swiftSettings: swift62Settings
        ),
        .executableTarget(
            name: "shikki-lsp-mcp",
            dependencies: [
                "ShikkiLSPMCP",
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
                .product(name: "SwiftMCPServer", package: "SwiftMCP"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: swift62Settings
        ),
        .testTarget(
            name: "ShikkiLSPMCPTests",
            dependencies: [
                "ShikkiLSPMCP",
                "ShikkiLSPMCPTestSupport",
                .product(name: "SwiftMCPCore", package: "SwiftMCP"),
                .product(name: "CoreKit", package: "CoreKit"),
                .product(name: "CoreKitTestSupport", package: "CoreKit"),
                .product(name: "Logging", package: "swift-log"),
            ],
            swiftSettings: swift62Settings
        ),
    ]
)
