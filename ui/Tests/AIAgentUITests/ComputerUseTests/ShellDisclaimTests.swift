#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 99: every run_shell child is spawned with the TCC responsibility
// disclaimed, so it does not inherit this app's Accessibility / Screen
// Recording / Input Monitoring grants. Fail closed when that can't be done.

// The disclaim of a run_shell child (fail closed; before the spawn) is pinned
// against the real engine in ComputerUseShellTests (S7).

@Test func systemDisclaimSymbolResolves() {
    // The real symbol is exported by libquarantine on supported macOS.
    #expect(ShellRunner.disclaimFunction() != nil)
}

@Test func shellApprovalShowsPermissionNote() {
    let shell = ComputerUseApprovalRequest.from(payload: ["approval_id": "a", "kind": "action",
                                                         "action_type": "run_shell", "summary": "ls"])
    #expect(shell?.permissionNote == ShellRunner.permissionNote)
    #expect(ShellRunner.permissionNote == "Runs without this app's Accessibility or Screen Recording permission. "
            + "If macOS asks you to grant a permission for it, choose Don't Allow unless you expect it.")
    let click = ComputerUseApprovalRequest.from(payload: ["approval_id": "b", "kind": "action", "action_type": "click"])
    #expect(click?.permissionNote == nil)
}

/// T14 on-device check: a disclaimed child is NOT trusted for Accessibility
/// even when this app is. Opt-in (compiles and runs a Swift snippet), in the
/// computer-use shell (S7: the chat shell's sandboxed engine).
@Test(.enabled(if: ProcessInfo.processInfo.environment["AIAGENT_UI_AX_TESTS"] == "1"))
func disclaimedChildIsNotAXTrusted() async throws {
    let shells = try FixtureShells()
    let shell = shells.shell()
    let r = await shell.run(LiveShellRun(
        command: "/usr/bin/swift -e 'import ApplicationServices; print(AXIsProcessTrusted())'",
        sandbox: shells.sandbox, timeout: 120), isHalted: { false })
    #expect(r.error == nil, "\(r.error ?? "")")
    #expect(r.output?.trimmingCharacters(in: .whitespacesAndNewlines) == "false", "child reported \(r.output ?? "")")
    await shells.cleanup()
}
#endif

#if os(macOS)
// MARK: Ruling 111 — a shell command never outlives its act

@Test func shellTimeoutIsBoundedByActExpiry() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let nowMs = now.timeIntervalSince1970 * 1000
    #expect(LiveActionExecutor.shellTimeout(now: now) == 60)                         // no act: the 60 s cap
    let soon = LiveActionExecutor.$actExpiryMs.withValue(nowMs + 5_000) { LiveActionExecutor.shellTimeout(now: now) }
    #expect(abs(soon - 5) < 0.001)
    let far = LiveActionExecutor.$actExpiryMs.withValue(nowMs + 600_000) { LiveActionExecutor.shellTimeout(now: now) }
    #expect(far == 60)
}

// shellKilledAtActExpiry runs against the real engine in ComputerUseShellTests (S7).
#endif
