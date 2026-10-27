#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Stands in for the agent's VM: every run waits at a gate until `open()` or its stop.
private actor GatedVM: ShellVMRunner {
    private(set) var started: [String] = []
    private(set) var stopped: [String] = []
    private var gates: [String: CheckedContinuation<Void, Never>] = [:]
    private var opened = false

    private func gate(_ runId: String, _ command: String) async -> AgentVMRunner.Output? {
        started.append(runId)
        if !opened && !stopped.contains(runId) {
            await withCheckedContinuation { gates[runId] = $0 }
        }
        let wasStopped = stopped.contains(runId)
        return AgentVMRunner.Output(exitCode: wasStopped ? nil : 0, output: "vm:\(command)\n", timedOut: false,
                                    stopped: wasStopped)
    }

    func run(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]?,
             timeout: TimeInterval, proxy: VMProxySpec?, install: Bool, tickets: [Data],
             onOutput: @escaping @Sendable (Data) -> Void) async -> AgentVMRunner.Output? {
        await gate(runId, command)
    }

    func runEdit(runId: String, command: String, cwd: String, allowedRoots: [URL], visibleRoots: [String]?,
                 timeout: TimeInterval, workspace: VMEditRequest, proxy: VMProxySpec?, tickets: [Data],
                 onOutput: @escaping @Sendable (Data) -> Void) async -> AgentVMRunner.Output? {
        await gate(runId, command)
    }

    func stop(runId: String) {
        stopped.append(runId)
        gates.removeValue(forKey: runId)?.resume()
    }

    func open() {
        opened = true
        for gate in gates.values { gate.resume() }
        gates.removeAll()
    }

    func startedCount() -> Int { started.count }
}

private func vmRequest(_ runId: String, _ command: String) -> ShellRunRequest {
    var request = ShellRunRequest(runId: runId, command: command, timeout: 20, extraWritePaths: [],
                                  allowNetwork: false, background: false)
    request.vm = true
    return request
}

private func waitUntil(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(20)  // generous: the full suite runs in parallel
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

@Test
func vmRunsInOneShellOverlapAndLeaveTheHostShellFree() async throws {
    let fixture = try ShellFixture()
    defer { fixture.cleanup() }
    let session = fixture.session()
    let vm = GatedVM()
    await session.useVMRunner(vm)
    let first = Task { await session.run(vmRequest("vm-1", "cat a"), onOutput: { _ in }) }
    let second = Task { await session.run(vmRequest("vm-2", "cat b"), onOutput: { _ in }) }
    #expect(await waitUntil { await vm.startedCount() == 2 })  // both in the VM at once
    // The host shell isn't held by them: a host command runs to the end meanwhile.
    let (host, output) = await session.exec("echo host")
    #expect(host.exitCode == 0 && output.contains("host"))
    await vm.open()
    let (a, b) = (await first.value, await second.value)
    #expect(a.exitCode == 0 && b.exitCode == 0)
    #expect(a.refused == nil && b.refused == nil)
    await session.terminate()
}

@Test
func stopReachesEachVMRunAndEndingTheShellStopsThemAll() async throws {
    let fixture = try ShellFixture()
    defer { fixture.cleanup() }
    let session = fixture.session()
    let vm = GatedVM()
    await session.useVMRunner(vm)
    let first = Task { await session.run(vmRequest("vm-a", "sleep 9"), onOutput: { _ in }) }
    let second = Task { await session.run(vmRequest("vm-b", "sleep 9"), onOutput: { _ in }) }
    #expect(await waitUntil { await vm.startedCount() == 2 })
    await session.stop(runId: "vm-b")
    #expect((await second.value).stopped)
    await session.terminate()
    #expect((await first.value).stopped)
    #expect(await vm.stopped == ["vm-b", "vm-a"])
}
#endif
