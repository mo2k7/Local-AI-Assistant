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
