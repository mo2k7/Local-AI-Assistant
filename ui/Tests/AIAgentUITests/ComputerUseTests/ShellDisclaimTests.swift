#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import AIAgentApp

// Ruling 99: every run_shell child is spawned with the TCC responsibility
// disclaimed, so it does not inherit this app's Accessibility / Screen
// Recording / Input Monitoring grants. Fail closed when that can't be done.

private func scratchMarker() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("disclaim-\(UUID().uuidString)")
}

@Test func runShellRefusedWhenDisclaimUnavailable() async throws {
    let marker = scratchMarker()
    defer { try? FileManager.default.removeItem(at: marker) }
    for failing: Int32 in [-1, 1, 22] {
        let err = await ShellRunner.run("touch '\(marker.path)'", disclaim: { _ in failing })
        #expect(err == ShellRunner.disclaimUnavailableError, "\(failing): \(err ?? "nil")")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "spawned without the disclaim")
    }
    #expect(ShellRunner.disclaimUnavailableError == "shell commands are disabled: could not drop inherited permissions")
}

@Test func runShellCallsDisclaimBeforeSpawn() async throws {
    let marker = scratchMarker()
    defer { try? FileManager.default.removeItem(at: marker) }
    let log = Calls()
    let err = await ShellRunner.run("touch '\(marker.path)'", disclaim: { attrs in
        log.add("disclaim(spawned:\(FileManager.default.fileExists(atPath: marker.path)))")
        return ShellRunner.systemDisclaim(&attrs)
    })
    #expect(err == nil, "\(err ?? "")")
    log.add("ran(spawned:\(FileManager.default.fileExists(atPath: marker.path)))")
    #expect(log.all == ["disclaim(spawned:false)", "ran(spawned:true)"])
}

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
/// even when this app is. Opt-in (compiles and runs a Swift snippet).
@Test(.enabled(if: ProcessInfo.processInfo.environment["AIAGENT_UI_AX_TESTS"] == "1"))
func disclaimedChildIsNotAXTrusted() async throws {
    let out = scratchMarker()
    defer { try? FileManager.default.removeItem(at: out) }
    let err = await ShellRunner.run(
        "/usr/bin/swift -e 'import ApplicationServices; print(AXIsProcessTrusted())' > '\(out.path)'", timeout: 120)
    #expect(err == nil, "\(err ?? "")")
    let text = try String(contentsOf: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(text == "false", "child reported \(text)")
}
#endif

#if os(macOS)
// MARK: Ruling 111 — a shell command never outlives its act

private func shellAct(_ command: String, expiresAtMs: Double) -> sending [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: ["op_id": "s1", "expires_at_ms": expiresAtMs,
                                                            "perceive_id": 1,
                                                            "action": ["type": "run_shell", "command": command]])
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@Test func shellTimeoutIsBoundedByActExpiry() {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let nowMs = now.timeIntervalSince1970 * 1000
    #expect(LiveActionExecutor.shellTimeout(now: now) == 60)                         // no act: the 60 s cap
    let soon = LiveActionExecutor.$actExpiryMs.withValue(nowMs + 5_000) { LiveActionExecutor.shellTimeout(now: now) }
    #expect(abs(soon - 5) < 0.001)
    let far = LiveActionExecutor.$actExpiryMs.withValue(nowMs + 600_000) { LiveActionExecutor.shellTimeout(now: now) }
    #expect(far == 60)
}

@Test @MainActor func shellKilledAtActExpiry() async throws {
    let marker = FileManager.default.temporaryDirectory.appendingPathComponent("r111-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: marker) }
    let command = "sleep 20; touch '\(marker.path)'"
    let scene = FakeScene()
    approveThroughOverlay(scene.latch, command, scope: .once)
    var ex = scene.executor()
    ex.runShell = LiveActionExecutor().runShell                 // the real runner (process group, disclaim)
    let expiry = Date().timeIntervalSince1970 * 1000 + 1_500
    let started = Date()
    let r = await ex.perform(shellAct(command, expiresAtMs: expiry), registry: scene.registry)
    let elapsed = Date().timeIntervalSince(started)
    #expect(!ok(r))
    #expect(elapsed < 6, "ran \(elapsed) s — the command outlived its act")
    #expect(errorText(r).contains("expired"), "\(errorText(r))")
    try await Task.sleep(nanoseconds: 300_000_000)
    #expect(!FileManager.default.fileExists(atPath: marker.path))   // the group was killed, nothing ran on
}
#endif
