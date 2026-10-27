// swift-tools-version:5.9
// The Full Access helper (agent environment Phase G): a LaunchDaemon the app registers with
// SMAppService. It runs the agent's `mac` host commands, as the owner or as root, only for
// the signed app, and only while the owner's Touch ID-signed Full token is current.
import PackageDescription

let package = Package(
    name: "AIAgentHelper",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HelperCore", targets: ["HelperCore"]),
        // The hidden Mac's guest agent drops to its user with the same fork-and-drop.
        .library(name: "HelperSpawn", targets: ["HelperSpawn"]),
        .executable(name: "AIAgentHelper", targets: ["AIAgentHelper"]),
    ],
    targets: [
        .target(name: "HelperSpawn"),
        .target(name: "HelperCore", dependencies: ["HelperSpawn"]),
        .executableTarget(name: "AIAgentHelper", dependencies: ["HelperCore"]),
        .testTarget(name: "HelperCoreTests", dependencies: ["HelperCore"]),
    ]
)
