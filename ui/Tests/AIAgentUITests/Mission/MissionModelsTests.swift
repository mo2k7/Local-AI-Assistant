import Foundation
import Testing
@testable import AIAgentApp

/// The Swift mirrors decode the backend's fixtures (tests/fixtures/mission/, docs/mission-protocol.md).
func missionFixture(_ name: String) throws -> Data {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("tests/fixtures/mission/\(name).json"))
}

private func systemPayload(_ name: String) throws -> (domain: String, action: String, payload: Data) {
    let object = try JSONSerialization.jsonObject(with: missionFixture(name)) as! [String: Any]
    let system = object["system"] as! [String: Any]
    let payload = try JSONSerialization.data(withJSONObject: system["payload"]!)
    return (system["domain"] as! String, system["action"] as! String, payload)
}

@Test
func decodesTheMissionSnapshotFixture() throws {
    let snap = try JSONDecoder().decode(MissionSnapshot.self, from: missionFixture("mission_snapshot"))
    #expect(snap.version == 12 && snap.endedTotal == 1 && snap.endedCursor == nil)
    let live = try #require(snap.live.first)
    #expect(live.id == "run-0123456789abcdef0123456789abcdef" && live.state == .needsYou)
    #expect(live.intent == .research && live.approvalsWaiting == 1 && live.endedMs == nil)
    let ended = try #require(snap.ended.first)
    #expect(ended.groupID == "bestof-00112233445566778899aabbccddeeff")
    #expect(ended.variant == "B · Thorough" && ended.intent == .code && ended.state == .done)
    #expect(snap.totals.needsYou == 1 && snap.totals.tokens == 30_250)
    #expect(snap.spend.limitUSD == 5.0 && snap.spend.blocked == false)
}

@Test
func decodesTheSpendBestOfComparisonAndReportFixtures() throws {
    let spend = try JSONDecoder().decode(SpendStatus.self, from: missionFixture("spend_status"))
    #expect(spend.day == "2026-10-26" && spend.spentUSD == 1.234567 && spend.audit == nil)

    let group = try JSONDecoder().decode(BestOfGroup.self, from: missionFixture("best_of_group"))
    #expect(group.state == .comparing && group.mode == .direct && group.chosenRunID == nil)
    #expect(group.variants.map(\.label) == ["A · Direct", "B · Thorough"])
    #expect(group.variants[1].approach == .thorough)

    let comparison = try JSONDecoder().decode(RunComparison.self, from: missionFixture("run_comparison"))
    #expect(comparison.answerDiff.map(\.op) == [.same, .removed, .added])
    #expect(comparison.filesKnown && comparison.filesOnlyB == ["src/clock.ts"])
    #expect(comparison.a.durationMs == 30_000 && comparison.b.approvals == 1)

    let report = try JSONDecoder().decode(RunReportDocument.self, from: missionFixture("run_report"))
    #expect(report.filename == "Run report - Fix the flaky test.md")
    #expect(report.markdown.hasPrefix("# Fix the flaky test"))
}

@Test
func layoutNotificationDecodes() throws {
    let (domain, action, payload) = try systemPayload("run_layout_notification")
    guard case .layout(let layout)? = MissionNotification.decode(domain: domain, action: action,
                                                                payload: payload) else {
        Issue.record("expected a layout notification")
        return
    }
    #expect(layout.intent == .code && layout.layoutSeq == 2 && layout.canUndo)
    #expect(layout.panels.map(\.kind) == [.timeline, .terminal, .diff])
    #expect(layout.panels.first?.id == "run-0123456789abcdef0123456789abcdef.timeline")
    #expect(layout.panels.first?.role == .primary && layout.reason == .classified)
    #expect(layout.primary?.kind == .timeline)
}

@Test
func missionChangedNotificationDecodes() throws {
    let (domain, action, payload) = try systemPayload("mission_changed_notification")
    guard case .changed(let version, let totals, let spend)? =
            MissionNotification.decode(domain: domain, action: action, payload: payload) else {
        Issue.record("expected a mission.changed notification")
        return
    }
    #expect(version == 12 && totals.live == 1 && spend.limitUSD == 5.0 && !spend.blocked)
}

@Test
func otherNotificationsAreIgnored() {
    #expect(MissionNotification.decode(domain: "run", action: "state", payload: Data("{}".utf8)) == nil)
    #expect(MissionNotification.decode(domain: "run", action: "layout", payload: Data("[]".utf8)) == nil)
}

@Test
func layoutReasonDefaultDecodes() throws {
    let json = Data(#""default""#.utf8)
    #expect(try JSONDecoder().decode(LayoutReason.self, from: json) == .default)
}
