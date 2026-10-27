import Foundation
import Testing
@testable import AIAgentApp

/// The answer is model text: an untrusted principal. It renders as Markdown but can never
/// carry a clickable link or a hidden control character.
@Suite("Run answer text")
@MainActor
struct RunAnswerTextTests {
    @Test func linksAreNeverClickable() {
        let attributed = RunAnswerText.attributed("See [the file](file:///etc/passwd) and <https://evil.example> and [app](x-app://do)")
        #expect(attributed.runs.allSatisfy { $0.link == nil })
        #expect(String(attributed.characters).contains("the file"))
    }

    @Test func invisibleControlCharactersAreEscaped() {
        let attributed = RunAnswerText.attributed("safe\u{202E}txt.exe")
        #expect(!String(attributed.characters).contains("\u{202E}"))
    }

    @Test func newlinesAndEmphasisSurvive() {
        let attributed = RunAnswerText.attributed("line one\n**line two**")
        let text = String(attributed.characters)
        #expect(text.contains("line one\nline two"))
        #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @Test func paragraphsSplitOnBlankLines() {
        #expect(RunAnswerText.paragraphs("one") == ["one"])
        #expect(RunAnswerText.paragraphs("one\n\ntwo\n\nthr") == ["one", "two", "thr"])
        #expect(RunAnswerText.paragraphs("one\ntwo") == ["one\ntwo"])
    }

    @Test func manyParagraphsAreCappedInTotal() {
        let huge = Array(repeating: String(repeating: "b", count: 900), count: 400).joined(separator: "\n\n")
        let shown = RunAnswerText.displayParagraphs(huge)
        #expect(shown.reduce(0) { $0 + $1.count } <= RunAnswerText.maxCharacters + 1)
        #expect(shown.count <= RunAnswerText.maxParagraphs)
    }

    @Test func veryLongAnswersAreCapped() {
        let attributed = RunAnswerText.attributed(String(repeating: "a", count: RunAnswerText.maxCharacters + 500))
        #expect(attributed.characters.count <= RunAnswerText.maxCharacters + 1)
    }
}
