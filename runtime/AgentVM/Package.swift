// swift-tools-version:5.9
// The agent's hidden Linux machine: one VM, one kernel, many lanes (agent environment Phase B).
import PackageDescription

let package = Package(
    name: "AgentVM",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentVM", targets: ["AgentVM"]),
        .executable(name: "agentvm", targets: ["AgentVMCLI"]),
    ],
    targets: [
        .target(name: "AgentVM"),
        .executableTarget(name: "AgentVMCLI", dependencies: ["AgentVM"]),
        .testTarget(name: "AgentVMTests", dependencies: ["AgentVM"]),
    ]
)
