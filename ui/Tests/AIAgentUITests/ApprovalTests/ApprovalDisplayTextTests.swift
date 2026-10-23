import Foundation
import Testing
@testable import AIAgentApp

// The card shows LLM-authored text next to buttons that approve it. Invisible
// and direction-changing characters must not be able to make what is shown
// differ from what runs, so they are drawn as visible escapes. Display only:
// the model's raw `detail` and the answer sent back are never altered.

@MainActor
private func model(title: String = "Run command", detail: String, reasons: [String] = [])
    -> ApprovalCardModel
{
    final class Responder: ApprovalResponding {
        func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {}
    }
    final class Auth: ApprovalOwnerAuthenticating {
        func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
        func cancel() {}
    }
    return ApprovalCardModel(
        request: .init(approvalId: "approval-1", title: title, detail: detail, reasons: reasons,
                       risk: .high, offersAlways: false, requiresOwnerAuth: false),
        authenticator: Auth(), responder: Responder())
}

@Test func bidiControlsRenderedVisibly() {
    // Right-to-left override: "rm -rf /tmp/x" could be dressed up to read differently.
    #expect(ApprovalDisplayText.visible("echo \u{202E}gnp.txt") == "echo ⟨U+202E⟩gnp.txt")
    for scalar in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
                   0x200E, 0x200F, 0x061C] {
        let raw = "a" + String(UnicodeScalar(scalar)!) + "b"
        let shown = ApprovalDisplayText.visible(raw)
        #expect(shown == "a⟨U+\(String(format: "%04X", scalar))⟩b", "U+\(String(scalar, radix: 16))")
        #expect(shown.unicodeScalars.allSatisfy { $0.value != UInt32(scalar) })
    }
}

@Test func zeroWidthCharactersRenderedVisibly() {
    #expect(ApprovalDisplayText.visible("ec\u{200B}ho") == "ec⟨U+200B⟩ho")
    #expect(ApprovalDisplayText.visible("a\u{200C}b\u{200D}c") == "a⟨U+200C⟩b⟨U+200D⟩c")
    #expect(ApprovalDisplayText.visible("x\u{2060}y") == "x⟨U+2060⟩y")
    #expect(ApprovalDisplayText.visible("\u{FEFF}ls") == "⟨U+FEFF⟩ls")
    // Other format (Cf) characters, e.g. a Unicode tag character (5 hex digits) and a soft hyphen.
    #expect(ApprovalDisplayText.visible("a\u{E0041}b") == "a⟨U+E0041⟩b")
    #expect(ApprovalDisplayText.visible("a\u{00AD}b") == "a⟨U+00AD⟩b")
    // Control characters other than newline and tab are visible too (C0 and C1).
    #expect(ApprovalDisplayText.visible("a\u{0007}b\u{001B}c") == "a⟨U+0007⟩b⟨U+001B⟩c")
    #expect(ApprovalDisplayText.visible("a\u{0085}b\u{009F}c") == "a⟨U+0085⟩b⟨U+009F⟩c")
    #expect(ApprovalDisplayText.visible("a\rb") == "a⟨U+000D⟩b")
    // Invisible line/paragraph separators would hide a second command on the "same" line.
    #expect(ApprovalDisplayText.visible("a\u{2028}b\u{2029}c") == "a⟨U+2028⟩b⟨U+2029⟩c")
}

@Test func plainCommandUnchanged() {
    let command = "git status && ls -la /tmp\n\t'quoted' \"double\" $HOME é 日本語 العربية 🙂"
    #expect(ApprovalDisplayText.visible(command) == command)   // newline and tab survive
    #expect(ApprovalDisplayText.visible("") == "")
}

@Test @MainActor func cardDisplaysEscapedTextButKeepsTheRawRequest() {
    let detail = "echo \u{202E}gnp.txt\u{200B}"
    let sut = model(title: "Run \u{202E}it", detail: detail, reasons: ["why\u{2066}"])
    #expect(sut.displayDetail == "echo ⟨U+202E⟩gnp.txt⟨U+200B⟩")
    #expect(sut.displayTitle == "Run ⟨U+202E⟩it")
    #expect(sut.displayReasons == ["why⟨U+2066⟩"])
    // Raw values (what the owner is really answering) are untouched.
    #expect(sut.detail == detail)
    #expect(sut.title == "Run \u{202E}it")
    #expect(sut.reasons == ["why\u{2066}"])
}
