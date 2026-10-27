import Foundation
import Testing
@testable import AIAgentApp

/// While an answer streams, only the text after the last finished block is parsed again; the
/// result is always exactly what parsing the whole text gives.
@Suite struct RichMarkdownIncrementalTests {
    private static let answer = """
        # Laptop prices

        Here is what I found, with the area $\\pi r^2$ for fun.

        - Apple Store: $1,599
        - Reseller A: $1,449

        1. Check stock
        2. Compare shipping

        | Shop | Price |
        |---|---|
        | A | $1,449 |

        > Prices change daily.

        ```swift
        let total = 1_449

        print(total)
        ```

        $$
        \\sum_{i=1}^{n} p_i
        $$

        ```mermaid
        graph TD
        A --> B
        ```

        Done. The cheapest is **Reseller A**.
        """

    @Test func streamingCharacterByCharacterMatchesAFullParseAtEveryLength() {
        let cache = RichMarkdownBlockCache()
        var text = ""
        for character in Self.answer {
            text.append(character)
            #expect(cache.blocks(for: text, streaming: true) == RichMarkdownParser.parse(text, streaming: true),
                     "differs after \(text.count) characters")
        }
        #expect(cache.blocks(for: text, streaming: false) == RichMarkdownParser.parse(text, streaming: false))
    }

    @Test func eachUpdateParsesOnlyTheTextAfterTheLastFinishedBlock() {
        let cache = RichMarkdownBlockCache()
        let finished = String(repeating: "A finished paragraph of the answer.\n\n", count: 200)
        _ = cache.blocks(for: finished + "The last", streaming: true)
        _ = cache.blocks(for: finished + "The last line", streaming: true)
        #expect(cache.lastParsedCharacters <= "\nThe last line".count + 1)
        #expect(cache.stableCharacters >= finished.count - 2)
    }

    @Test func aDifferentTextStartsOver() {
        let cache = RichMarkdownBlockCache()
        _ = cache.blocks(for: "First answer.\n\nMore", streaming: true)
        let other = "Another reply\n\n- one\n- two"
        #expect(cache.blocks(for: other, streaming: true) == RichMarkdownParser.parse(other, streaming: true))
    }

    @Test func randomMarkdownStreamsToTheSameBlocks() {
        let pieces = ["# T\n", "para $x$ y\n", "\n", "- a\n", "1. b\n", "| a | b |\n|---|---|\n| 1 | 2 |\n",
                      "> q\n", "```\ncode\n\nmore\n```\n", "$$\nx^2\n", "$$\n", "text $5 and $10\n", "\n\n",
                      "\\[ y \\]\n", "~~~\nz\n", "***\n", "end"]
        var seed: UInt64 = 7
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        for _ in 0..<60 {
            let text = (0..<(next() % 10 + 2)).map { _ in pieces[next() % pieces.count] }.joined()
            let cache = RichMarkdownBlockCache()
            var prefix = ""
            for character in text {
                prefix.append(character)
                #expect(cache.blocks(for: prefix, streaming: true) == RichMarkdownParser.parse(prefix, streaming: true),
                         "differs at \(prefix.debugDescription)")
            }
        }
    }
}
