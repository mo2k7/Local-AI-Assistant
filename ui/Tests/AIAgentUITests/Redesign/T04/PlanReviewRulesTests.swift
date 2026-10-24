import Foundation
import Testing
@testable import AIAgentApp

// T04: shared rules checked against the sources (equal buttons, Esc = Cancel/Deny, no default
// button, risk = colour + label + icon, stubs drawn as unavailable, no fixture on the live
// path, no disk writes, no second decision path).

@MainActor
@Suite("Plan review rules (T04)")
struct PlanReviewRulesTests {
    private static let directory: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()      // T04
        .deletingLastPathComponent()      // Redesign
        .deletingLastPathComponent()      // AIAgentUITests
        .deletingLastPathComponent()      // Tests
        .deletingLastPathComponent()      // ui
        .appendingPathComponent("AIAgentUI/Views/PlanReview")

    private static func sources() throws -> [(name: String, text: String)] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".swift") }.sorted()
        #expect(!names.isEmpty)
        return try names.map { ($0, try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)) }
    }

    private static func source(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }

    @Test func noDefaultButtonAndNoKeyboardApprove() throws {
        for (name, text) in try Self.sources() {
            #expect(!text.contains(".defaultAction"), "\(name)")
            #expect(!text.contains("allowsKeyboardActivation: true"), "\(name)")
            #expect(!text.contains(".keyboardShortcut(.return"), "\(name)")
        }
        let view = try Self.source("PlanReviewView.swift")
        #expect(view.contains("allowsKeyboardActivation: false"))
    }

    @Test func cancelAndApproveAreOneEqualRowWithCancelOnEsc() throws {
        let view = try Self.source("PlanReviewView.swift")
        #expect(view.contains("EqualButtonRow("))
        #expect(view.contains(#"id: "plan.cancel""#))
        #expect(view.contains("role: .deny"))
        #expect(view.contains(#"id: "plan.approve""#))
        #expect(view.contains("footerButtonWidth * 2 + PlanReviewMetrics.footerButtonGap"))
        // Only one Esc binding at a time: the footer gives it up while a sheet is up.
        #expect(view.contains("escapeTriggersDeny: model.sheet == nil"))
        // The row (via T00) binds Esc to the deny item only.
        let items: [EqualButtonRow.Item] = [
            .init(id: "plan.cancel", title: "Cancel Plan", role: .deny) {},
            .init(id: "plan.approve", title: "Approve 48 Changes") {},
        ]
        #expect(EqualButtonRow.keyBinding(for: items[0], in: items, escapeTriggersDeny: true) == .cancelAction)
        #expect(EqualButtonRow.keyBinding(for: items[1], in: items, escapeTriggersDeny: true) == nil)
        #expect(!EqualButtonRow.isFocusable(items[1], allowsKeyboardActivation: false))
    }

    @Test func riskIsColourLabelAndIcon() throws {
        let view = try Self.source("PlanReviewView.swift")
        #expect(view.contains("icon: model.isHighRisk ? .alert : .move, text: model.riskLabel"))
        #expect(view.contains("Theme.danger.tint(13) : Theme.warning.tint(15)"))
    }

    @Test func oneDecisionPathThroughTheCardModel() throws {
        for (name, text) in try Self.sources() where !name.contains("Fixtures") {
            #expect(!text.contains("sendRPC"), "\(name)")
            #expect(!text.contains(".confirmApproval("), "\(name)")
            #expect(!text.contains("LAContext"), "\(name)")
            #expect(!text.contains(#""apply""#) || name == "PlanReviewPlan.swift", "\(name)")
        }
        let model = try Self.source("PlanReviewModel.swift")
        #expect(model.contains("card.choose(.once)"))
        #expect(model.contains("card.choose(.deny)"))
    }

    @Test func neverWritesTheDisk() throws {
        let forbidden = ["createFile", "write(to", "moveItem", "removeItem", "trashItem", "copyItem",
                         "createDirectory", "Process(", "NSWorkspace", "setAttributes", "replaceItem"]
        for (name, text) in try Self.sources() {
            for word in forbidden { #expect(!text.contains(word), "\(name): \(word)") }
        }
    }

    @Test func fixturesAreDebugOnlyAndOffTheLivePath() throws {
        for (name, text) in try Self.sources() {
            if name == "PlanReviewFixtures.swift" || name == "PlanReviewPreviews.swift" {
                let code = text.components(separatedBy: "\n").filter { !$0.hasPrefix("//") }
                #expect(code.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } == "#if DEBUG", "\(name)")
                #expect(text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"), "\(name)")
            } else {
                #expect(!text.contains("PlanReviewFixture"), "\(name)")
                #expect(!text.contains("RedesignFixtures"), "\(name)")
            }
        }
        let model = try Self.source("PlanReviewModel.swift")
        #expect(model.contains("fileInspector: PlanReviewFileInspecting = LivePlanReviewFileInspector()"))
    }

    @Test func r4StubsAreMarkedAndUnavailable() throws {
        let all = try Self.sources().map(\.text).joined(separator: "\n")
        #expect(all.contains("STUB(T04): per-op reasons — BACKEND.md R4"))
        #expect(all.contains("STUB(T04): per-file and per-folder include/exclude — BACKEND.md R4"))
        #expect(all.contains("STUB(T04): revise the plan in words — BACKEND.md R4"))
        #expect(all.contains("STUB(T04): retarget a change to another folder — BACKEND.md R4"))
        #expect(all.contains("STUB(T04): rename a change — BACKEND.md R4"))
        // Stub controls carry the reason as help and never act.
        let panes = try Self.source("PlanReviewPanes.swift")
        #expect(panes.contains(".help(PlanReviewCopy.retargetUnavailable)"))
        #expect(panes.contains(".help(PlanReviewCopy.renameUnavailable)"))
        let view = try Self.source("PlanReviewView.swift")
        #expect(view.contains(".help(PlanReviewCopy.reviseUnavailable)"))
        // No "why" copy is ever invented by the live parser.
        let parser = try Self.source("PlanReviewPlan.swift")
        #expect(!parser.contains("why: \""))
    }
}
