import Foundation
import Testing
@testable import AIAgentApp

// "Copy output" and the drawer's display path must stay linear in the size of the output. Both
// used `String.UnicodeScalarView.append(contentsOf:)`, which costs O(n) per call (even for an
// empty argument), once per line and once per escaped character: on 1 MB of one repeated
// character that was 9 to 34 seconds on the main thread. These tests pin the output byte for
// byte against a straightforward reference, and put a time limit on the nasty inputs.

// MARK: - Reference (an independent, simple statement of the rules)

/// The escape rule, restated with `String(format:)`: control, format, line and paragraph
/// separators, except newline and tab, become `⟨U+XXXX⟩`.
private func referenceEscape(_ scalar: Unicode.Scalar) -> String? {
    if scalar == "\n" || scalar == "\t" { return nil }
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator:
        return String(format: "⟨U+%04X⟩", scalar.value)
    default:
        return nil
    }
}

/// The copy rules built on `String`s (what `ShellCopyText.sanitized` did before it was made linear).
private func referenceSanitized(_ raw: String) -> String {
    let scalars = Array(raw.unicodeScalars)
    var committed = ""
    var line = ""
    var pendingCR = false
    var index = 0

    func append(_ scalar: Unicode.Scalar) {
        if pendingCR {
            line = ""
            pendingCR = false
        }
        line += referenceEscape(scalar) ?? String(scalar)
    }
    func endOfCSI(_ start: Int) -> Int {
        var i = start
        while i < scalars.count, (0x20...0x3F).contains(scalars[i].value), i - start < 64 { i += 1 }
        if i < scalars.count, (0x40...0x7E).contains(scalars[i].value) { i += 1 }
        return i
    }
    func endOfString(_ start: Int) -> Int {
        var i = start
        while i < scalars.count {
            switch scalars[i].value {
            case 0x07, 0x9C, 0x18, 0x1A: return i + 1
            case 0x1B:
                if i + 1 < scalars.count, scalars[i + 1] == "\\" { return i + 2 }
                return i
            case 0x0A: return i
            default: i += 1
            }
        }
        return i
    }
    func endOfEscape(_ start: Int) -> Int {
        let next = start + 1
        guard next < scalars.count else { return next }
        switch scalars[next].value {
        case 0x5B: return endOfCSI(next + 1)
        case 0x5D, 0x50, 0x58, 0x5E, 0x5F: return endOfString(next + 1)
        case 0x20...0x2F:
            var i = next
            while i < scalars.count, (0x20...0x2F).contains(scalars[i].value) { i += 1 }
            if i < scalars.count, (0x30...0x7E).contains(scalars[i].value) { i += 1 }
            return i
        case 0x30...0x7E: return next + 1
        default: return next
        }
    }

    while index < scalars.count {
        let scalar = scalars[index]
        switch scalar.value {
        case 0x1B: index = endOfEscape(index)
        case 0x9B: index = endOfCSI(index + 1)
        case 0x9D, 0x90, 0x98, 0x9E, 0x9F: index = endOfString(index + 1)
        case 0x0A:
            pendingCR = false
            committed += line + "\n"
            line = ""
            index += 1
        case 0x0D:
            pendingCR = true
            index += 1
        case 0x09:
            append(scalar)
            index += 1
        case 0x00...0x1F, 0x7F...0x9F: index += 1
        default:
            append(scalar)
            index += 1
        }
    }
    return committed + line
}

// MARK: - Inputs

/// 1 MB-class inputs that were quadratic.
enum ShellNastyInput: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case zeroWidthSpaces, bidiPairs, tagCharacters, onlyNewlines, letterThenNewline, ansiLog

    var testDescription: String { rawValue }

    func build(bytes: Int = 1_048_576) -> String {
        switch self {
        case .zeroWidthSpaces: return String(repeating: "\u{200B}", count: bytes / 3 + 1)
        case .bidiPairs: return String(repeating: "a\u{202E}", count: bytes / 4 + 1)
        case .tagCharacters: return String(repeating: "\u{E0041}", count: bytes / 4 + 1)
        case .onlyNewlines: return String(repeating: "\n", count: bytes)
        case .letterThenNewline: return String(repeating: "a\n", count: bytes / 2)
        case .ansiLog:
            var out = ""
            var line = 0
            while out.utf8.count < bytes {
                line += 1
                out += "\u{1B}[1;3\(line % 8)m[\(line)]\u{1B}[0m \u{1B}[32mcompiling ✓\u{1B}[0m "
                out += "Sources/Fïle\(line % 97).swift \u{1B}[2K\r  \(line % 100)%\r\u{1B}[K  done\r\n"
            }
            return out
        }
    }
}

/// CPU time used by the calling thread.
private func threadCPUSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
}

@Suite struct ShellCopyTextTests {

    // MARK: Same bytes as before

    @Test func theEscapeRuleMatchesTheReferenceForEveryScalar() {
        var all = ""
        var expected = ""
        for value in 0...0x10FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }        // skips the surrogates
            all.unicodeScalars.append(scalar)
            expected += referenceEscape(scalar) ?? String(scalar)
        }
        #expect(ApprovalDisplayText.visible(all) == expected)
    }

    @Test func sanitizedMatchesTheReferenceOnAVariedCorpus() {
        let palette = ["\u{1B}", "\u{9B}", "\u{9D}", "\u{90}", "\u{98}", "\u{9E}", "\u{9F}", "\u{9C}", "\u{07}",
                       "\u{18}", "\u{1B}\\", "]", "[", "52;c;", "8m", "2K", "\r", "\r\n", "\n", "\t", "é", "\u{202E}",
                       "\u{FEFF}", "\u{2029}", "\u{200B}", "\u{E0041}", "\u{00AD}", "x", "\u{00}", "\u{7F}", "\u{85}",
                       "(", "P", "_", "^", "X", "c", "\u{1B}[8m", "\u{1B}]8;;http://x\u{07}", "\u{1B}]52;c;QQ==\u{1B}\\",
                       "10%", "日本語", "🙂", String(repeating: "1", count: 70), "\u{1B}[" + String(repeating: ";", count: 80)]
        var seed: UInt64 = 0xFEED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var corpus = ["", "\n", "plain\n", "a\u{1B}", "\u{1B}[31mred\u{1B}[0m\r\n", "ls\u{1B}[8m; rm -rf ~\u{1B}[0m",
                      "abc\r\r\n", "abc\r\u{1B}[0m\n", "a\u{1B}]52;c;AAAA\nnext", "echo \u{202E}gnp.txt\u{200B}\u{2028}"]
        for nasty in ShellNastyInput.allCases { corpus.append(nasty.build(bytes: 3_000)) }
        for _ in 0..<3_000 {
            var raw = ""
            for _ in 0..<(1 + next(60)) { raw += palette[next(palette.count)] }
            corpus.append(raw)
        }
        var mismatches: [String] = []
        for raw in corpus where ShellCopyText.sanitized(raw) != referenceSanitized(raw) {
            mismatches.append(raw.debugDescription)
        }
        #expect(mismatches.isEmpty, "\(mismatches.count) differ, first: \(mismatches.prefix(2))")
    }

    // MARK: Linear time

    /// Measured (debug build, thread CPU time, best of 3): 0.07 to 0.10 s for each 1 MB input, up to
    /// 0.27 s on a cold first run. Budget 0.35 s (about 3x). Before the fix these took 14 to 58 s.
    private static let copyBudgetSeconds = 0.35

    @Test(arguments: ShellNastyInput.allCases)
    func copyingOneMegabyteStaysFast(_ input: ShellNastyInput) {
        let raw = input.build()
        let before = threadCPUSeconds()
        let copied = ShellCopyText.sanitized(raw)
        let cpu = threadCPUSeconds() - before
        #expect(!copied.isEmpty)
        #expect(cpu < Self.copyBudgetSeconds, "\(input.rawValue): \(cpu) s of CPU")
    }

    @MainActor
    @Test(arguments: ShellNastyInput.allCases)
    func streamingOneMegabyteStaysFast(_ input: ShellNastyInput) {
        let state = ShellState(stop: nil)
        state.runStarted(runId: "r1", sessionId: "s1", command: "x")
        var chunks: [String] = []
        var view = String.UnicodeScalarView()
        var inChunk = 0
        for scalar in input.build().unicodeScalars {
            view.append(scalar)
            inChunk += 1
            if inChunk == 4_096 {
                chunks.append(String(view))
                view = String.UnicodeScalarView()
                inChunk = 0
            }
        }
        if inChunk > 0 { chunks.append(String(view)) }

        let before = threadCPUSeconds()
        for chunk in chunks { state.appendOutput(runId: "r1", text: chunk) }
        state.runFinished(runId: "r1", exitCode: 0, durationMs: 1)
        let cpu = threadCPUSeconds() - before
        #expect(state.run(id: "r1")?.displayTail.isEmpty == false)
        #expect(cpu < Self.streamBudgetSeconds, "\(input.rawValue): \(cpu) s of CPU")
    }

    /// The same inputs streamed through the drawer's display path in 4 KB chunks: 0.04 to 0.09 s
    /// measured; before the fix 0.8 to 1.7 s for the escaped-character cases.
    private static let streamBudgetSeconds = 0.35

    // MARK: Off the main actor

    @Test func copyingOffTheMainActorGivesTheSameText() async {
        let raw = ShellNastyInput.ansiLog.build(bytes: 20_000) + "a\u{1B}]52;c;AAAA\u{07}b\u{202E}"
        let text = await ShellCopyText.sanitizedOffMain(raw)
        #expect(text == ShellCopyText.sanitized(raw))
        // `sanitized` is a plain function: it can run on any thread.
        let detached = await Task.detached { ShellCopyText.sanitized(raw) }.value
        #expect(detached == text)
    }
}
