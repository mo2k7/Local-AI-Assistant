import Foundation
import Testing
@testable import AIAgentApp

// MARK: - navigate URL policy (mirrors translate.normalize_navigate_url)

@Test(arguments: [
    "file:///etc/passwd",
    "file:/Users/me/secret.txt",
    "javascript:alert(1)",
    "JavaScript:alert(document.cookie)",
    "x-apple.systempreferences:com.apple.preference.security",
    "smb://fileserver/share",
    "zoommtg://zoom.us/join?confno=1",
    "data:text/html,hi",
    "mailto:a@b.com",
    "ftp://example.com",
    "https://",
    "http:/missing-slash",
    "localhost:8080",
    "",
    "   ",
])
func navigateRefusesNonWebURLs(_ raw: String) {
    #expect(MacActionExecutor.validatedNavigateURL(raw) == nil)
}

@Test func navigateAllowsWebURLs() {
    #expect(MacActionExecutor.validatedNavigateURL("https://en.wikipedia.org/wiki/Mouse")?.absoluteString
            == "https://en.wikipedia.org/wiki/Mouse")
    #expect(MacActionExecutor.validatedNavigateURL("http://example.com")?.host == "example.com")
    #expect(MacActionExecutor.validatedNavigateURL("HTTPS://Example.com")?.scheme?.lowercased() == "https")
    #expect(MacActionExecutor.validatedNavigateURL("  https://ok.example  ")?.host == "ok.example")
}

@Test func navigateBareHostGetsHTTPS() {
    let url = MacActionExecutor.validatedNavigateURL("example.com/path?q=1")
    #expect(url?.scheme == "https")
    #expect(url?.host == "example.com")
}

@Test func navigateRefusesControlCharacters() {
    #expect(MacActionExecutor.validatedNavigateURL("https://exa\nmple.com") == nil)
}

@Test func decodeRejectsNonWebNavigate() {
    #expect(ComputerAction.decode(["type": "navigate", "url": "file:///etc/passwd"]) == nil)
    #expect(ComputerAction.decode(["type": "navigate", "url": "x-apple.systempreferences:com.apple"]) == nil)
    #expect(ComputerAction.decode(["type": "navigate", "url": "https://example.com"])
            == .navigate(url: "https://example.com"))
}

@Test func executorRefusesNonWebNavigateWithoutOpening() async {
    // Constructed directly (bypassing decode) — the executor must still refuse.
    let result = await MacActionExecutor().execute(.navigate(url: "smb://fileserver/share"))
    switch result {
    case .success: Issue.record("smb:// must not be opened")
    case .failure: break
    }
}

// MARK: - approval request decoding

@Test func decodesShellApprovalRequest() {
    let req = ComputerUseApprovalRequest.from(payload: [
        "approval_id": "cu-approval-abc",
        "kind": "run_shell",
        "reasons": ["run_shell"],
        "action_type": "run_shell",
        "summary": "rm -rf ~/Downloads/tmp",
        "safety": [[String: Any]](),
        "timeout_seconds": 60.0,
    ])
    #expect(req?.approvalId == "cu-approval-abc")
    #expect(req?.summary == "rm -rf ~/Downloads/tmp")      // verbatim
    #expect(req?.isShellCommand == true)
    #expect(req?.headline == "Run this shell command?")
    #expect(req?.timeoutSeconds == 60)
}

@Test func decodesSafetyDecisionApprovalRequest() {
    let req = ComputerUseApprovalRequest.from(payload: [
        "approval_id": "cu-approval-def",
        "kind": "safety_decision",
        "reasons": ["safety_decision"],
        "action_type": "click",
        "summary": "left click x1 at (10, 20)",
        "safety": [["decision": "require_confirmation", "explanation": "This places an order."]],
        "timeout_seconds": 60,
    ])
    #expect(req?.hasSafetyDecision == true)
    #expect(req?.safety.first?.explanation == "This places an order.")
    #expect(req?.timeoutSeconds == 60)
}

@Test func decodesTaskApprovalRequest() {
    let req = ComputerUseApprovalRequest.from(payload: [
        "approval_id": "prompt-123",
        "kind": "task",
        "action_type": "computer_use",
        "summary": "Open Safari and read the weather",
    ])
    #expect(req?.isTask == true)
    #expect(req?.headline == "Allow the agent to operate your computer?")
}

@Test func approvalRequestWithoutIdIsIgnored() {
    #expect(ComputerUseApprovalRequest.from(payload: ["kind": "run_shell", "summary": "ls"]) == nil)
    #expect(ComputerUseApprovalRequest.from(payload: ["approval_id": "", "summary": "ls"]) == nil)
}

// MARK: - approval queue (isolated from AppState/ChatState)

@MainActor
@Test func approvalQueueShowsOneAtATimeAndDedupes() {
    let model = ComputerUseApprovalModel()
    let a = ComputerUseApprovalRequest.from(payload: ["approval_id": "a", "summary": "ls"])!
    let b = ComputerUseApprovalRequest.from(payload: ["approval_id": "b", "summary": "pwd"])!
    model.enqueue(a)
    model.enqueue(a)
    model.enqueue(b)
    #expect(model.queue.map(\.approvalId) == ["a", "b"])
    #expect(model.current?.approvalId == "a")
    #expect(model.remove("a"))
    #expect(model.current?.approvalId == "b")
    #expect(!model.remove("zzz"))
    model.removeAll()
    #expect(model.current == nil)
}
