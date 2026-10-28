import Foundation
import Testing
@testable import AIAgentApp

/// The card's countdown ticks once a second; only the countdown views may (Session 4's
/// finding: wrapping the whole card rebuilt and laid out its band, block, table, decisions and
/// footer every second while an approval waited).
@MainActor
@Suite struct ApprovalCountdownScopeTests {
    private static var source: String {
        get throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../AIAgentUI/Views/Approval/ApprovalCard.swift").standardized
            return try String(contentsOf: url, encoding: .utf8)
        }
    }

    @Test func onlyTheCountdownSitsInsideATimelineView() throws {
        let text = try Self.source
        let bodies = WorkspaceLiveWindowTests.timelineBodies(text)
        #expect(bodies.count == 1, "one ticking helper for every countdown: \(bodies.count)")
        for body in bodies {
            for whole in ["layout(", "card(", "inline("] {
                #expect(!body.contains(whole), "a TimelineView rebuilds the whole card: \(whole)")
            }
        }
        #expect(!text.contains("TimelineView(.periodic(from: .now"), "a schedule from .now restarts on every rebuild")
    }

    @Test func theTickAnchorIsFixedPastAndOnTheDeadlinesSecond() {
        let deadline = Date(timeIntervalSinceReferenceDate: 800_000_123.25)
        let anchor = ApprovalCountdown.tickAnchor(deadline)
        #expect(anchor == ApprovalCountdown.tickAnchor(deadline))  // the same schedule on every rebuild
        #expect(anchor < Date())
        let offset = deadline.timeIntervalSince(anchor)
        #expect(offset == offset.rounded())  // ticks land on whole seconds before the deadline
    }
}
