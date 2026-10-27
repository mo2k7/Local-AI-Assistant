import Foundation
import Testing
@testable import AIAgentApp

/// Model-written answers are untrusted: only a web page may be one click away. A `file:` or
/// app-scheme link would open a file or launch an app, which only a carded shell `open` may do.
@MainActor
@Suite struct ModelTextLinksTests {
    private static let mixed = "[hosts](file:///etc/hosts), <x-apple.systempreferences:com.apple.preference.security>, "
        + "[run](javascript:alert(1)), [mail](mailto:a@b.c), [no host](https:/etc/passwd) and [docs](https://example.com/a)"

    private func links(_ value: AttributedString) -> [URL] {
        value.runs.compactMap(\.link)
    }

    @Test func onlyWebLinksWithAHostAreClickable() throws {
        #expect(ModelTextLinks.isClickable(try #require(URL(string: "https://example.com"))))
        #expect(ModelTextLinks.isClickable(try #require(URL(string: "HTTP://Example.com/x"))))
        for blocked in ["file:///etc/hosts", "x-apple.systempreferences:com.apple.preference.security",
                        "javascript:alert(1)", "mailto:a@b.c", "https:/etc/passwd", "aiagent://open", "notelink://n1"] {
            #expect(!ModelTextLinks.isClickable(try #require(URL(string: blocked))), "\(blocked) must not be clickable")
        }
    }

    @Test func theRichRendererKeepsOnlyTheWebLink() {
        let value = RichMarkdownText.attributed(Self.mixed + " (rich)")
        #expect(links(value) == [URL(string: "https://example.com/a")])
        #expect(String(value.characters).contains("hosts"))  // the words stay, only the click goes
    }

    @Test func theLegacyChatRendererKeepsOnlyTheWebLink() {
        let value = ResponseInlineMarkdownCache.parse(Self.mixed + " (legacy)")
        #expect(links(value) == [URL(string: "https://example.com/a")])
    }
}
