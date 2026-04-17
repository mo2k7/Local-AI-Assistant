// swift-tools-version: 5.10
// Phase 1 of the Siri App Intents redesign — see
// docs/superpowers/specs/2026-04-16-siri-intents-design.md

import PackageDescription

let package = Package(
    name: "AIAgentCore",
    platforms: [
        .iOS(.v17)
    ],
    products: [
        .library(name: "AIAgentCore", targets: ["AIAgentCore"]),
    ],
    targets: [
        .target(
            name: "AIAgentCore",
            path: "Sources/AIAgentCore"
        ),
        .testTarget(
            name: "AIAgentCoreTests",
            dependencies: ["AIAgentCore"],
            path: "Tests/AIAgentCoreTests"
        ),
    ]
)
