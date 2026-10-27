//
//  BackgroundPreviews.swift
//  AIAgentUI
//
//  Session 2 · Previews for Settings › Skills and the Inbox over an in-memory transport, in
//  light (primary), dark and Reduce Motion.
//

#if DEBUG
import SwiftUI

@MainActor
final class PreviewSkillsInboxTransport: SkillsInboxTransport {
    func listSkills() async throws -> [SkillEntryWire] {
        [
            SkillEntryWire(key: "global:lab-report", name: "lab-report",
                           description: "Use when writing a chemistry lab report.",
                           modes: ["research", "assistant"], scope: "global",
                           folder: "~/.aiagent/skills/lab-report", rootLabel: "Global",
                           contentHash: "", files: ["SKILL.md", "template.md"], hasScripts: false,
                           source: "zip", status: "enabled", problem: nil, enabled: true,
                           workspaces: [:], uses: 4, lastUsedMs: nil),
            SkillEntryWire(key: "project:1:deploy", name: "deploy",
                           description: "Our deploy steps.", modes: ["code"], scope: "project",
                           folder: "~/Projects/app/.aiagent/skills/deploy", rootLabel: "app",
                           contentHash: "", files: ["SKILL.md", "scripts/check.sh"],
                           hasScripts: true, source: nil, status: "needs_review", problem: nil,
                           enabled: true, workspaces: [:], uses: 0, lastUsedMs: nil),
        ]
    }

    func reviewSkill(key: String) async throws -> SkillReviewWire {
        SkillReviewWire(key: key, name: "deploy", contentHash: "h", skillMD: "---",
                        files: [SkillFileWire(path: "SKILL.md",
                                              text: "---\nname: deploy\ndescription: Our deploy steps.\n---\n1. Run scripts/check.sh",
                                              shown: true, note: nil),
                                SkillFileWire(path: "scripts/check.sh", text: "make test\n",
                                              shown: true, note: nil)],
                        approvable: true, problem: nil)
    }

    func setSkillEnabled(key: String, enabled: Bool, workspaceID: String?) async throws -> SkillEntryWire {
        try await listSkills()[0]
    }

    func decideSkill(key: String, contentHash: String, approve: Bool) async throws -> SkillEntryWire {
        try await listSkills()[1]
    }

    func previewSkillImport(githubURL: String) async throws -> SkillImportPreviewWire {
        throw SkillsInboxError.malformedReply(method: "preview")
    }

    func previewSkillImport(zip: Data) async throws -> SkillImportPreviewWire {
        throw SkillsInboxError.malformedReply(method: "preview")
    }

    func confirmSkillImport(stagingID: String, replace: Bool) async throws -> SkillEntryWire {
        try await listSkills()[0]
    }

    func exportSkill(key: String) async throws -> (filename: String, data: Data) { ("x.zip", Data()) }
    func removeSkill(key: String) async throws {}

    func listInbox() async throws -> InboxListWire {
        let run = "run-0123456789abcdef0123456789abcdef"
        return InboxListWire(items: [
            InboxItemWire(id: "q", kind: "question", runID: run, workspaceID: "general",
                          title: "Summarise this week's changes", createdMs: 3, updatedMs: 3,
                          background: true,
                          question: InboxQuestionWire(questionID: "q-1",
                                                      text: "Budget reached ($0.50 of $0.50).",
                                                      choices: ["Continue", "Stop"]),
                          approval: nil, result: nil),
            InboxItemWire(id: "a", kind: "approval", runID: run, workspaceID: "general",
                          title: "Tidy Downloads", createdMs: 2, updatedMs: 2, background: true,
                          question: nil,
                          approval: InboxApprovalWire(approvalID: "approval-1", tool: "shell",
                                                      title: "Run command",
                                                      detail: "mv ~/Downloads/*.pdf ~/Documents/PDFs",
                                                      risk: "medium", requiresOwnerAuth: false,
                                                      expiresAtMs: nil),
                          result: nil),
            InboxItemWire(id: "r", kind: "result", runID: run, workspaceID: "general",
                          title: "Compare M4 laptop prices", createdMs: 1, updatedMs: 1,
                          background: true, question: nil, approval: nil,
                          result: InboxResultWire(outcome: "done", state: "done", taskID: "t",
                                                  sentence: "Compared prices at 4 stores.",
                                                  error: nil, retryOf: nil, retriedBy: nil,
                                                  costUSD: 0.03)),
        ], openCount: 2, runningBackground: 2, running: [
            InboxRunningWire(runID: "run-1123456789abcdef0123456789abcdef",
                             title: "Find flights to Lisbon in May", state: "working",
                             startedMs: 5, costUSD: 0.18, budget: RunBudget(maxCostUSD: 0.5)),
            InboxRunningWire(runID: run, title: "Summarise this week's changes",
                             state: "needs_you", startedMs: 3, costUSD: 0.04, budget: RunBudget()),
        ])
    }

    func actOnInbox(id: String, action: String, choice: String?) async throws -> String? { nil }
    func setRunBackground(id: String, on: Bool) async throws {}
    func capBackgroundRun(id: String, budget: RunBudget) async throws {}
    func stopBackgroundRun(id: String) async throws {}
}

private struct SkillsPanePreview: View {
    @StateObject private var model = SkillsLibraryModel(transport: PreviewSkillsInboxTransport())

    var body: some View {
        ScrollView { SkillsPane(model: model).padding(Theme.Spacing.l) }
            .frame(width: 560, height: 640)
            .background(Theme.panelBackground)
    }
}

#Preview("Skills · Light") { SkillsPanePreview().preferredColorScheme(.light) }
#Preview("Skills · Dark") { SkillsPanePreview().preferredColorScheme(.dark) }
#Preview("Skills · Reduce Motion") { SkillsPanePreview().forceReducedMotion() }
#endif
