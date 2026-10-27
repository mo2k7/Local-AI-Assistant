#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Suite("Project events")
@MainActor
struct ProjectEventsTests {
    @Test func onlyProjectChangedReachesTheWindow() {
        var reloads = 0
        ProjectEvents.sink = { reloads += 1 }
        defer { ProjectEvents.sink = nil }
        ProjectEvents.observe(IPCSystemEvent(domain: "project", action: "changed", payload: ["project_id": "ledger-app"], seq: 1))
        ProjectEvents.observe(IPCSystemEvent(domain: "skill", action: "changed", payload: [:], seq: 2))
        ProjectEvents.observe(IPCSystemEvent(domain: "project", action: "removed", payload: [:], seq: 3))
        #expect(reloads == 1)
    }
}
#endif
