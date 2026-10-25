#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

/// Interactive refusal must remain active even after the display/model cap.
@Suite struct ShellPromptBoundsTests {
    private final class Ends: @unchecked Sendable {
        let lock = NSLock()
        var values: [RunCollector.End] = []
        func record(_ end: RunCollector.End) { lock.withLock { values.append(end) } }
        var snapshot: [RunCollector.End] { lock.withLock { values } }
    }

    @Test(arguments: [0, 56, 64, 256])
    func detectsPromptBeforeAcrossAndAfterCap(prefixBytes: Int) async throws {
        let queue = DispatchQueue(label: "prompt-cap-test")
        let ends = Ends()
        let collector = RunCollector(cap: 64, forward: nil, detectPrompts: true,
                                     queue: queue, completion: ends.record)
        queue.sync {
            if prefixBytes > 0 { collector.ingest(Array((String(repeating: "x", count: prefixBytes) + "\n").utf8)[...]) }
            collector.ingest(Array("Password: ".utf8)[...])
        }
        try await Task.sleep(for: .milliseconds(500))
        queue.sync { collector.finish(.stopped) }
        #expect(ends.snapshot == [.prompt])
    }

    @Test func completedLinesAndNewOutputInvalidateOldPromptChecks() async throws {
        let queue = DispatchQueue(label: "prompt-generation-test")
        let ends = Ends()
        let collector = RunCollector(cap: 8, forward: nil, detectPrompts: true,
                                     queue: queue, completion: ends.record)
        queue.sync {
            collector.ingest(Array("Password: ".utf8)[...])
            collector.ingest(Array("not a prompt\nnoise after the cap\n".utf8)[...])
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(ends.snapshot.isEmpty)
        queue.sync { collector.finish(.exited) }
        #expect(ends.snapshot == [.exited])
    }

    @Test func stopWinsOverPendingPromptAfterCap() async throws {
        let queue = DispatchQueue(label: "prompt-stop-test")
        let ends = Ends()
        let collector = RunCollector(cap: 8, forward: nil, detectPrompts: true,
                                     queue: queue, completion: ends.record)
        queue.sync {
            collector.ingest(Array("ordinary noise\nPassword: ".utf8)[...])
            collector.finish(.stopped)
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(ends.snapshot == [.stopped])
    }

}
#endif
