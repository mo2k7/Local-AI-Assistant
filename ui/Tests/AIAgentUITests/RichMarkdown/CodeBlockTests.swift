import Foundation
import Testing
@testable import AIAgentApp

private func kinds(_ code: String, _ language: String) -> [(SyntaxToken.Kind, String)] {
    let chars = Array(code)
    return SyntaxHighlighter.tokens(code, language: language).map { ($0.kind, String(chars[$0.range])) }
}

@Suite struct SyntaxHighlighterTests {
    @Test func keywordsStringsCommentsAndNumbersAreFound() {
        let tokens = kinds("let x = \"hi\" // note\nreturn 42", "swift")
        #expect(tokens.contains { $0 == (.keyword, "let") })
        #expect(tokens.contains { $0 == (.string, "\"hi\"") })
        #expect(tokens.contains { $0 == (.comment, "// note") })
        #expect(tokens.contains { $0 == (.keyword, "return") })
        #expect(tokens.contains { $0 == (.number, "42") })
    }

    @Test func hashCommentsForScriptsAndKeywordsInsideStringsStayStrings() {
        let python = kinds("def f():  # if\n    return 'for'", "python")
        #expect(python.contains { $0 == (.comment, "# if") })
        #expect(python.contains { $0 == (.string, "'for'") })
        #expect(!python.contains { $0 == (.keyword, "for") })
        #expect(kinds("echo $HOME # path", "bash").contains { $0 == (.comment, "# path") })
    }

    @Test func unknownLanguageIsPlain() {
        #expect(SyntaxHighlighter.tokens("let x = 1 // y", language: "klingon").isEmpty)
    }

    @Test func aliasesResolve() {
        #expect(SyntaxHighlighter.family(for: "ts") == SyntaxHighlighter.family(for: "javascript"))
        #expect(SyntaxHighlighter.family(for: "zsh") == SyntaxHighlighter.family(for: "sh"))
        #expect(SyntaxHighlighter.family(for: "py") != nil)
    }
}

@Suite struct CodeBlockActionsTests {
    @Test func runOffersOnlyForShellLanguages() {
        for language in ["bash", "sh", "zsh", "shell", "console"] { #expect(CodeBlockActions.canRun(language: language)) }
        for language in ["python", "swift", "", "json"] { #expect(CodeBlockActions.canRun(language: language) == false) }
    }

    @Test func runStartsARunWithTheCommandVerbatim() {
        #expect(CodeBlockActions.runTask(language: "bash", code: "ls -la ~/Downloads") ==
                "Run this command in the shell and report what it printed:\n```bash\nls -la ~/Downloads\n```")
    }

    @Test func aConsolePromptIsNotPartOfTheCommand() {
        #expect(CodeBlockActions.command(language: "console", code: "$ git status\n$ git log -1") ==
                "git status\ngit log -1")
    }
}
