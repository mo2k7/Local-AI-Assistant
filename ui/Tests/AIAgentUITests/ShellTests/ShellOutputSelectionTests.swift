#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite struct ShellOutputSelectionTests {
    @Test func longHeadAndTailCannotStarveDiagnosticContext() {
        var lines = (0..<1_000).map { "progress \($0): " + String(repeating: ".", count: 230) + "\n" }
        for i in [400, 403] { lines[i] = "broken.c:\(i):5: error: missing_symbol_\(i)\n" }
        let selected = ShellOutputSelector.select(lines.joined(), byteCap: 30_000)
        #expect(selected.text.utf8.count <= 30_000)
        #expect(selected.text.contains("progress 0:") && selected.text.contains("progress 999:"))
        for i in [400, 403] { #expect(selected.text.contains(lines[(i - 2)...(i + 2)].joined())) }
    }

    @Test func errorsBeyondTheDrawerCapSurviveTheWireBudget() throws {
        var lines = (1...50_000).map { "building object \($0) " + String(repeating: "x", count: 80) + "\n" }
        for i in [4_000, 25_000, 45_000] { lines[i - 1] = "src/part\(i).c:17:3: error: missing declaration\n" }
        let selected = ShellOutputSelector.select(lines.joined(), byteCap: 30_000)
        #expect(selected.text.utf8.count <= 30_000)
        #expect(selected.hasGaps)
        #expect(selected.omittedBytes > 4_000_000)
        #expect(selected.text.hasPrefix(lines.prefix(40).joined()))
        #expect(selected.text.hasSuffix(lines.suffix(120).joined()))
        for i in [4_000, 25_000, 45_000] {
            #expect(selected.text.contains(lines[(i - 3)...(i + 1)].joined()))
        }
    }

    @Test func collectorRedactsWholeCaptureBeforeSelecting() throws {
        let queue = DispatchQueue(label: "selection-redaction")
        let token = "ghp_" + String(repeating: "A", count: 36)
        let input = String(repeating: "ordinary progress line\n", count: 60_000)
            + "src/main.c:7: error: token \(token)\n"
            + String(repeating: "ordinary progress line\n", count: 60_000)
        let collector = RunCollector(cap: 1_048_576, modelCaptureCap: 4_000_000, wireCap: 30_000,
                                     forward: nil, detectPrompts: false, queue: queue) { _ in }
        queue.sync {
            let bytes = Array(input.utf8)
            for start in stride(from: 0, to: bytes.count, by: 4096) {
                collector.ingest(bytes[start..<min(start + 4096, bytes.count)])
            }
            collector.finish(.exited)
        }
        #expect(collector.modelOutput.contains("src/main.c:7: error: token [REDACTED:"))
        #expect(!collector.modelOutput.contains(token))
        #expect(collector.truncated == 0) // rolling drawer no longer drops at 1 MiB
        #expect(collector.modelOutputTruncatedBytes == 0)
        #expect(collector.modelOutputHasGaps)
        #expect(collector.modelOutputOmittedBytes > 1_000_000)
        #expect(collector.modelOutput.utf8.count <= 30_000)
    }

    @Test func excessiveErrorsAndUnicodeStayWithinTheByteBudget() {
        let lines = (0..<10_000).map { "src/\($0).c:2: error: 🌍 invalid\n" }
        let selected = ShellOutputSelector.select(lines.joined(), byteCap: 30_000)
        #expect(selected.text.utf8.count <= 30_000)
        #expect(!selected.text.contains("�"))
        #expect(selected.text.hasPrefix(lines.prefix(40).joined()))
        #expect(selected.text.hasSuffix(lines.suffix(120).joined()))
    }

    @Test(arguments: [0, 1, 10, 30, 160, 1_000])
    func oversizedLinesAreBounded(cap: Int) {
        let text = String(repeating: String(repeating: "🌍", count: 1000) + "\n", count: 200)
        let selected = ShellOutputSelector.select(text, byteCap: cap)
        #expect(selected.text.utf8.count <= cap)
        #expect(!selected.text.contains("�"))
        #expect(selected.hasGaps)
    }

    @Test func shortTextAndWireMetadata() {
        let text = "short\noutput\n"
        let selected = ShellOutputSelector.select(text, byteCap: 100)
        #expect(selected.text == text && !selected.hasGaps && selected.omittedBytes == 0)
        var result = ShellRunResult(exitCode: 0, durationMs: 1, cwd: "/tmp", timedOut: false,
                                    stopped: false, refused: nil, truncatedBytes: 5)
        result.modelOutputHasGaps = true
        result.modelOutputOmittedBytes = 321
        let wire = ShellWire.doneParams(runId: "selection", result: result, path: nil,
                                        background: false, logPath: nil)
        #expect(wire["output_has_gaps"] as? Bool == true)
        #expect(wire["output_omitted_bytes"] as? Int == 321)
    }

    @Test func exceptionNamesAndBoundaryContextSurviveSelection() {
        var lines = (0..<5_000).map { "building object \($0)\n" }
        for i in [39, 2_000, 4_880] { lines[i] = "ModuleNotFoundError: No module named fixture\(i)\n" }
        let selected = ShellOutputSelector.select(lines.joined(), byteCap: 10_000)
        for i in [39, 2_000, 4_880] {
            #expect(selected.text.contains(lines[(i - 2)...(i + 2)].joined()))
        }
    }
}
#endif
