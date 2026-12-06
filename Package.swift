// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "subscription-audit-mcp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SubscriptionAudit", targets: ["SubscriptionAudit"]),
        .executable(name: "subscription-audit", targets: ["subscription-audit"]),
        .executable(name: "subscription-audit-mcp", targets: ["subscription-audit-mcp"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", .upToNextMinor(from: "0.12.1"))
    ],
    targets: [
        .target(name: "SubscriptionAudit"),
        .executableTarget(name: "subscription-audit", dependencies: ["SubscriptionAudit"]),
        .executableTarget(
            name: "subscription-audit-mcp",
            dependencies: [
                "SubscriptionAudit",
                .product(name: "MCP", package: "swift-sdk")
            ]
        ),
        .testTarget(name: "SubscriptionAuditTests", dependencies: ["SubscriptionAudit"], exclude: ["Fixtures"])
    ]
)
