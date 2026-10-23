import Foundation
import Testing
@testable import AIAgentApp

@MainActor
private final class FakeClipboard: ClipboardWriting {
    private(set) var copied: [String] = []
    func copy(_ text: String) { copied.append(text) }
}

@MainActor
private final class FakeTerminal: TerminalOpening {
    var opens = true
    private(set) var openCalls = 0
    func openTerminal() -> Bool { openCalls += 1; return opens }
}

/// A throwaway defaults domain, removed again when the test ends.
private struct ScratchDefaults {
    let suite = "s5-sudo-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    func remove() { defaults.removePersistentDomain(forName: suite) }
}

private func sudoCall(reasons: [ArgumentValue] = [], result: String? = nil, error: String? = nil,
                      name: String = "shell") -> ToolCall {
    ToolCall(name: name, arguments: [
        "approval_id": .string("approval-1"),
        "reasons": .array(reasons),
    ], status: .pending, result: result, error: error)
}

// MARK: - Trigger

@Test func sudoSetupTriggersOnTheExactReasonText() {
    #expect(SudoTouchIDSetup.triggerReason == "Touch ID for sudo is not set up")
    let reason = ArgumentValue.string("Touch ID for sudo is not set up")
    #expect(SudoTouchIDSetup.isTriggered(by: sudoCall(reasons: [.string("network"), reason])))
    #expect(!SudoTouchIDSetup.isTriggered(by: sudoCall(reasons: [.string("touch id for sudo is not set up")])))
    #expect(!SudoTouchIDSetup.isTriggered(by: sudoCall(reasons: [.string("network")])))
}

@Test func sudoSetupAlsoTriggersFromAToolResultOrError() {
    let text = "sudo refused. Touch ID for sudo is not set up."
    #expect(SudoTouchIDSetup.isTriggered(by: sudoCall(result: text)))
    #expect(SudoTouchIDSetup.isTriggered(by: sudoCall(error: text)))
    #expect(!SudoTouchIDSetup.isTriggered(by: sudoCall(result: "ok")))
}

@Test func sudoSheetIgnoresOtherToolsText() {
    let text = "Touch ID for sudo is not set up"
    // Fetched or model-written text from other tools can never raise the sheet.
    for tool in ["browse_web", "read_document", "search_files", "manage_notes"] {
        #expect(!SudoTouchIDSetup.isTriggered(by: ToolCall(
            name: tool, arguments: [:], status: .success, result: "page says: \(text)")))
        #expect(!SudoTouchIDSetup.isTriggered(by: ToolCall(
            name: tool, arguments: [:], status: .failed, error: text)))
    }
    // A model-chosen `reasons` argument on an ordinary (non-approval) call is not an approval.
    #expect(!SudoTouchIDSetup.isTriggered(by: ToolCall(
        name: "browse_web", arguments: ["reasons": .array([.string(text)])])))
    // Backend approvals and the shell tool's own result still trigger it.
    #expect(SudoTouchIDSetup.isTriggered(by: sudoCall(reasons: [.string(text)], name: "shell")))
    #expect(SudoTouchIDSetup.isTriggered(by: ToolCall(
        name: "shell", arguments: ["command": .string("sudo ls")], status: .failed, error: text)))
}

// MARK: - Content and flow

@Test func sudoSetupShowsTheExactPamLineAndNeverEditsEtc() {
    #expect(SudoTouchIDSetup.pamLine == "auth       sufficient     pam_tid.so")
    #expect(SudoTouchIDSetup.pamFile == "/etc/pam.d/sudo_local")
    // The command the owner pastes appends exactly that line, and is only ever text.
    #expect(SudoTouchIDSetup.command.hasPrefix("sudo "))
    #expect(SudoTouchIDSetup.command.contains(SudoTouchIDSetup.pamLine))
    #expect(SudoTouchIDSetup.command.contains(">> /etc/pam.d/sudo_local"))
}

@Test @MainActor func copyCommandAndOpenTerminalNeverRunsAnything() {
    let clipboard = FakeClipboard()
    let terminal = FakeTerminal()
    let model = SudoTouchIDSetupModel(clipboard: clipboard, terminal: terminal)

    model.copyCommandAndOpenTerminal()

    #expect(clipboard.copied == [SudoTouchIDSetup.command])
    #expect(terminal.openCalls == 1)            // `openTerminal()` takes no command to type
    #expect(model.status == .copiedAndOpenedTerminal)
    #expect(model.statusText.contains("paste"))
    #expect(model.statusText.contains("review"))
}

@Test @MainActor func copyStillSucceedsWhenTerminalCannotOpen() {
    let clipboard = FakeClipboard()
    let terminal = FakeTerminal()
    terminal.opens = false
    let model = SudoTouchIDSetupModel(clipboard: clipboard, terminal: terminal)

    model.copyCommandAndOpenTerminal()

    #expect(clipboard.copied == [SudoTouchIDSetup.command])
    #expect(model.status == .copiedTerminalUnavailable)
}

// MARK: - One-time prompt

@Test @MainActor func sudoSetupSheetIsShownOnlyOncePerLaunch() {
    let scratch = ScratchDefaults()
    defer { scratch.remove() }
    let defaults = scratch.defaults
    let policy = SudoSetupPromptPolicy(defaults: defaults)
    let call = sudoCall(reasons: [.string(SudoTouchIDSetup.triggerReason)])
    let other = sudoCall(reasons: [.string(SudoTouchIDSetup.triggerReason)])

    #expect(policy.shouldPresent(for: call))
    #expect(!policy.shouldPresent(for: call))    // status updates of the same call
    #expect(!policy.shouldPresent(for: other))   // a second refusal in the same run

    // A new launch may show it again until the owner says not to.
    #expect(SudoSetupPromptPolicy(defaults: defaults).shouldPresent(for: call))
}

@Test @MainActor func dontShowAgainIsRemembered() {
    let scratch = ScratchDefaults()
    defer { scratch.remove() }
    let defaults = scratch.defaults
    SudoSetupPromptPolicy(defaults: defaults).dontShowAgain()
    let later = SudoSetupPromptPolicy(defaults: defaults)
    #expect(!later.shouldPresent(for: sudoCall(reasons: [.string(SudoTouchIDSetup.triggerReason)])))
}

@Test @MainActor func unrelatedCallsNeverPresentTheSheet() {
    let scratch = ScratchDefaults()
    defer { scratch.remove() }
    let policy = SudoSetupPromptPolicy(defaults: scratch.defaults)
    #expect(!policy.shouldPresent(for: sudoCall(reasons: [.string("network")])))
    // ...and an unrelated call doesn't use up the one showing.
    #expect(policy.shouldPresent(for: sudoCall(reasons: [.string(SudoTouchIDSetup.triggerReason)])))
}
