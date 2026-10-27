import Foundation
import Testing
@testable import AgentVM

@Test
func buildStepsExtractModloopAndInstallAgent() {
    let names = GuestImageRecipe.steps().map(\.name)
    #expect(names.contains("modloop") && names.contains("agentd") && names.contains("init"))
    // Order: packages before modules, agent files before the parse check, pack last.
    #expect(names.firstIndex(of: "install")! < names.firstIndex(of: "modloop")!)
    #expect(names.firstIndex(of: "init")! < names.firstIndex(of: "verify")!)
    #expect(names.last == "pack")
    let modloop = GuestImageRecipe.steps().first { $0.name == "modloop" }!.command
    #expect(modloop.contains("for m in " + GuestImageRecipe.requiredModules.joined(separator: " ")))
    #expect(modloop.contains("missing module $m") && GuestImageRecipe.requiredModules.contains("virtio_rng"))
    for step in GuestImageRecipe.steps() { #expect(step.command.utf8.count < 2048, "\(step.name) fits a console line") }
    #expect(GuestImageRecipe.packages.contains("e2fsprogs"))
    let initStep = GuestImageRecipe.steps().first { $0.name == "init" }!.command
    #expect(initStep.contains("/sbin/agent-init") && initStep.contains("/build/root/init "))
    #expect(GuestImageRecipe.guestFiles == ["agentd.py", "agentd_protocol.py", "agent-init", "mac"])
}

@Test
func builderSharesOnlyTheFreshStagingFolder() {
    let staging = URL(fileURLWithPath: "/tmp/agentvm-build-x")
    let config = GuestImageRecipe.builderConfiguration(kernel: URL(fileURLWithPath: "/k"),
                                                       initramfs: URL(fileURLWithPath: "/i"), staging: staging)
    #expect(config.sharedFolders == ["build": staging])
    #expect(config.bootMode == .console && config.networkEnabled && !config.readOnlyShares)
}

@Test
func agentModeSharesAreValidated() throws {
    var config = LinuxMachine.Configuration(kernel: URL(fileURLWithPath: "/k"), initialRamdisk: URL(fileURLWithPath: "/i"))
    config.shares = [.init(tag: "root0", hostURL: URL(fileURLWithPath: "/Users/o/p"), guestPath: "/Users/o/p", readOnly: true)]
    #expect(try config.resolvedShares().count == 1)
    config.shares.append(.init(tag: "bad tag", hostURL: URL(fileURLWithPath: "/x"), guestPath: "/x", readOnly: true))
    #expect(throws: AgentVMError.self) { try config.resolvedShares() }
    config.shares = [.init(tag: "a", hostURL: URL(fileURLWithPath: "/etc"), guestPath: "/etc", readOnly: true)]
    #expect(throws: AgentVMError.self) { try config.resolvedShares() }
    config.shares = [.init(tag: "a", hostURL: URL(fileURLWithPath: "/x"), guestPath: "/x", readOnly: true),
                     .init(tag: "a", hostURL: URL(fileURLWithPath: "/y"), guestPath: "/y", readOnly: true)]
    #expect(throws: AgentVMError.self) { try config.resolvedShares() }
}

@Test
func legacySharedFoldersMapToHostPaths() throws {
    let dir = FileManager.default.temporaryDirectory
    var config = LinuxMachine.Configuration(kernel: URL(fileURLWithPath: "/k"), initialRamdisk: URL(fileURLWithPath: "/i"))
    config.sharedFolders = ["w": dir]
    config.mountAtHostPaths = true
    let share = try #require(try config.resolvedShares().first)
    #expect(share.guestPath == LaneProtocol.realPath(dir.path) && share.readOnly)
    config.mountAtHostPaths = false
    #expect(try config.resolvedShares().first?.guestPath == "/mac/w")
}
