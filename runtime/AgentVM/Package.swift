// swift-tools-version:5.9
// The agent's hidden machines: one Linux VM (one kernel, many lanes; agent environment Phase B)
// and the hidden Mac with its guest agent (Phase H).
import PackageDescription

let package = Package(
    name: "AgentVM",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentVM", targets: ["AgentVM"]),
        .executable(name: "agentvm", targets: ["AgentVMCLI"]),
        .executable(name: "agentd-mac", targets: ["AgentdMac"]),
    ],
    dependencies: [
        .package(path: "../AIAgentHelper"),
    ],
    targets: [
        .target(name: "AgentVM"),
        .executableTarget(name: "AgentVMCLI", dependencies: ["AgentVM"]),
        // The hidden Mac's guest agent: agentd's protocol, run as a LaunchDaemon in the guest.
        .target(name: "AgentdMacCore", dependencies: [
            "AgentVM", .product(name: "HelperSpawn", package: "AIAgentHelper"),
        ]),
        .executableTarget(name: "AgentdMac", dependencies: ["AgentdMacCore"]),
        .testTarget(name: "AgentVMTests", dependencies: ["AgentVM", "AgentdMacCore"]),
    ]
)
