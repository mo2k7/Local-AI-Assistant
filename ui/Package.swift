// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "AIAgentUI",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .executable(
            name: "AIAgentApp",
            targets: ["AIAgentApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-testing.git", from: "0.6.0"),
        // Local shared package — Siri integration types + engine.  Must
        // also stay listed in project.yml for xcodegen-generated builds.
        .package(path: "AIAgentCore"),
        // The agent's Linux VM runtime (agent environment).
        .package(path: "../runtime/AgentVM"),
        // The Full Access helper's shared protocol (agent environment, Phase G).
        .package(path: "../runtime/AIAgentHelper"),
        // Rich chat (Session 1): native LaTeX typesetting, offline (SwiftMath 1.7.3, MIT; owner
        // approved 2026-10-27). Vendored with asserts compiled out: see Vendor/SwiftMath/VENDORED.md.
        .package(path: "Vendor/SwiftMath"),
    ],
    targets: [
        // Main executable target with all UI components
        .executableTarget(
            name: "AIAgentApp",
            dependencies: [
                .product(name: "AIAgentCore", package: "AIAgentCore"),
                .product(name: "AgentVM", package: "AgentVM", condition: .when(platforms: [.macOS])),
                .product(name: "HelperCore", package: "AIAgentHelper", condition: .when(platforms: [.macOS])),
                .product(name: "SwiftMath", package: "SwiftMath"),
            ],
            path: "AIAgentUI",
            exclude: [
                "App/Info.plist",
                "App/Info-iOS.plist",
                "App/AIAgent.entitlements",
                "App/LaunchDaemons",
            ],
            resources: [
                .process("Resources/Assets.xcassets"),
                // Shell output secret patterns (shared with the backend's tests/fixtures/shell/secrets.json).
                .copy("Services/Shell/Resources/secrets.json"),
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency=complete"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        
        // Test target
        .testTarget(
            name: "AIAgentUITests",
            dependencies: [
                "AIAgentApp",
                .product(name: "Testing", package: "swift-testing"),
            ],
            path: "Tests/AIAgentUITests",
            swiftSettings: [
                .unsafeFlags(["-suppress-warnings"]),
            ]
        )
    ]
)
