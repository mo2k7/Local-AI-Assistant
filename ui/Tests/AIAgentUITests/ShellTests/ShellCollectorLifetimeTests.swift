#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite struct ShellCollectorLifetimeTests {
    private final class ForwardOwner: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = 0
        func record(_ text: String) { lock.withLock { bytes += text.utf8.count } }
        var receivedBytes: Int { lock.withLock { bytes } }
    }

    private final class WeakOwner: @unchecked Sendable {
        weak var value: ForwardOwner?
        init(_ owner: ForwardOwner) { value = owner }
    }

    /// The forwarding closure is owned by the real collector. Its owner's lifetime
    /// observes the collector without adding a production hook or inspecting source.
    private func completeRun(in fixture: ShellFixture) async -> WeakOwner {
        let session = fixture.session()
        let owner = ForwardOwner()
        let weakOwner = WeakOwner(owner)
        let request = ShellRunRequest(
            runId: UUID().uuidString,
            command: "for i in {1..1000}; do printf 'ordinary output line\\n'; done",
            timeout: 60, extraWritePaths: [], allowNetwork: false, background: false)
        let result = await session.run(request, onOutput: owner.record)
        #expect(result.exitCode == 0)
        #expect(owner.receivedBytes > 10_000)
        await session.terminate()
        return weakOwner
    }

    @Test func completedRunReleasesItsForwardOwnerBeforeTheOriginalDeadline() async throws {
        let fixture = try ShellFixture()
        defer { fixture.cleanup() }
        let owner = await completeRun(in: fixture)
        // Let the final queue/continuation frames release; never wait for the 60s timer.
        try await Task.sleep(for: .milliseconds(500))
        #expect(owner.value == nil)
    }
}
#endif
