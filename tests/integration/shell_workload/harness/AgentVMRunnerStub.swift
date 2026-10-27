// Stand-in for ui/AIAgentUI/Services/Shell/AgentVMRunner.swift, which imports the AgentVM
// package (Virtualization.framework, the app's signed entitlement and the installed guest
// image). A bare swiftc build has none of those, so here the VM is always unavailable:
// `run` returns nil and ShellSession runs every command on the sandboxed host engine,
// exactly as the app does when the VM or its image is missing. Same API as the real actor.
import Foundation

actor AgentVMRunner {
    static let shared = AgentVMRunner()

    struct Output: Sendable, Equatable {
        let exitCode: Int32?
        let output: String
        let timedOut: Bool
        let stopped: Bool
        var signal: Int32? = nil
        var notice: String? = nil
        var changes: [WorkspaceChange] = []
        var changesOverflow: Bool = false
        var clones: [VMClone] = []
    }

    func runEdit(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]? = nil,
                 timeout: TimeInterval, workspace: VMEditRequest, proxy: VMProxySpec? = nil, tickets: [Data] = [],
                 onOutput: @escaping @Sendable (Data) -> Void) async -> Output? {
        nil
    }

    func run(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]? = nil,
             timeout: TimeInterval, proxy: VMProxySpec? = nil, install: Bool = false, tickets: [Data] = [],
             onOutput: @escaping @Sendable (Data) -> Void) async -> Output? {
        nil
    }

    func stop(runId: String) {}

    func applyGovernor(limit: Double) async {}
}
