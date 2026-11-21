#if os(macOS)
import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp

// Session 4 binds Session 2's engines: `inbox.*` (the Inbox), `skill.*` (the Skills library)
// and `run.background` (New Run's Run in Background, the inspector's Move to Background).

/// Records every call with its workspace, unlike Session 2's own fake.
@MainActor
private final class RecordingSkillsInbox: SkillsInboxTransport {
    var skills: [SkillEntryWire] = []
    var inbox = InboxListWire(items: [], openCount: 0, runningBackground: 0)
    var failInbox = false
    var failBackground = false
    var preview: SkillImportPreviewWire?
    private(set) var calls: [String] = []
    private(set) var zips: [Data] = []

    struct Down: Error {}

    func listSkills() async throws -> [SkillEntryWire] { calls.append("skill.list"); return skills }
    func reviewSkill(key: String) async throws -> SkillReviewWire {
        calls.append("skill.get \(key)")
        return SkillReviewWire(key: key, name: key, contentHash: "h", skillMD: "", files: [], approvable: true, problem: nil)
    }
    func setSkillEnabled(key: String, enabled: Bool, workspaceID: String?) async throws -> SkillEntryWire {
        calls.append("skill.set_enabled \(key) \(enabled) \(workspaceID ?? "-")")
        guard let index = skills.firstIndex(where: { $0.key == key }) else { throw Down() }
        if let workspaceID { skills[index].workspaces[workspaceID] = enabled } else { skills[index].enabled = enabled }
        return skills[index]
    }
    func decideSkill(key: String, contentHash: String, approve: Bool) async throws -> SkillEntryWire { throw Down() }
    func previewSkillImport(githubURL: String) async throws -> SkillImportPreviewWire {
        calls.append("skill.import_preview github \(githubURL)")
        guard let preview else { throw Down() }
        return preview
    }
    func previewSkillImport(zip: Data) async throws -> SkillImportPreviewWire {
        calls.append("skill.import_preview zip")
        zips.append(zip)
        guard let preview else { throw Down() }
        return preview
    }
    func confirmSkillImport(stagingID: String, replace: Bool) async throws -> SkillEntryWire { throw Down() }
    func exportSkill(key: String) async throws -> (filename: String, data: Data) { throw Down() }
    func removeSkill(key: String) async throws { calls.append("skill.remove \(key)") }
    func listInbox() async throws -> InboxListWire {
        calls.append("inbox.list")
        if failInbox { throw Down() }
        return inbox
    }
    func actOnInbox(id: String, action: String, choice: String?) async throws -> String? {
        calls.append("inbox.act \(id) \(action) \(choice ?? "-")")
        inbox.items.removeAll { $0.id == id }
        return action == "run_again" ? "run-again-1" : action == "resume" ? "r2" : nil
    }
    func setRunBackground(id: String, on: Bool) async throws {
        calls.append("run.background \(id) \(on)")
        if failBackground { throw Down() }
    }
    // Session 2's Running group (cap and stop); recorded like the rest.
    func capBackgroundRun(id: String, budget: RunBudget) async throws {
        calls.append("run.budget \(id) \(budget.maxCostUSD.map { "\($0)" } ?? "nil")")
    }
    func stopBackgroundRun(id: String) async throws { calls.append("run.stop \(id)") }
}

@MainActor
private final class AllowAuth: OwnerAuthorizing {
    func authorize(reason: String) async -> Bool { true }
}

private let runA = "run-" + String(repeating: "a", count: 32)

@MainActor
private func snap(_ id: String, _ state: RunState, task: String = "Compare prices", ended: Int? = nil) -> RunSnapshot {
    var s = RunSnapshot(id: id, spec: RunSpec(task: task, workspaceID: "general"), state: state, step: "",
                        startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0, approvalsWaiting: 0)
    s.endedMs = ended
    return s
}

private func ev(_ id: String, _ seq: Int, _ kind: RunEventKind, _ payload: [String: RunPayloadValue]) -> AgentRunEvent {
    AgentRunEvent(id: id, seq: seq, kind: kind, payload: payload, atMs: 1_000 + seq)
}

private func item(_ id: String, _ kind: String, run: String = runA, created: Int = 10, background: Bool = false,
                  approvalID: String = "approval-1", tool: String = "shell", error: String? = nil) -> InboxItemWire {
    InboxItemWire(
        id: id, kind: kind, runID: run, workspaceID: "general", title: "Compare prices", createdMs: created,
        updatedMs: created, background: background,
        question: kind == "question" ? InboxQuestionWire(questionID: "q-1", text: "Budget reached", choices: ["Continue", "Stop"]) : nil,
        approval: kind == "approval" ? InboxApprovalWire(approvalID: approvalID, tool: tool, title: "Run command", detail: "npm test",
                                                         risk: "medium", requiresOwnerAuth: false, expiresAtMs: nil) : nil,
        result: kind == "result" ? InboxResultWire(outcome: error == nil ? "done" : "failed", state: nil, taskID: nil,
                                                   sentence: "Compared 4 prices.", error: error, retryOf: nil, retriedBy: nil,
                                                   costUSD: 0.01) : nil)
}

private func entry(_ key: String, status: String = "enabled", enabled: Bool = true, workspaces: [String: Bool] = [:]) -> SkillEntryWire {
    SkillEntryWire(key: key, name: key, description: "Use for \(key).", modes: ["code"], scope: "global", folder: "/tmp/\(key)",
                   rootLabel: "Global", contentHash: String(repeating: "a", count: 64), files: ["SKILL.md"], hasScripts: false,
                   source: nil, status: status, problem: nil, enabled: enabled, workspaces: workspaces, uses: 2, lastUsedMs: 5)
}

@MainActor
private func environment(store: RunStore = RunStore(), client: PreviewRunsClient = PreviewRunsClient(),
                         transport: RecordingSkillsInbox) -> WorkspaceEnvironment {
    let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth())
    _ = workspaces.addFolder("/Users/me/ledger-app")
    return WorkspaceEnvironment(store: store, client: client, workspaces: workspaces, grantFolder: { _ in }, mission: nil,
                                skillsInbox: transport,
                                inboxFeed: InboxModel(transport: transport, reloadDelay: .zero),
                                skillsLibrary: SkillsLibraryModel(transport: transport))
}

@Suite("Session 2 bindings: Inbox, Skills, background")
@MainActor
struct SkillsInboxBindingTests {
    // MARK: Inbox ids and merge

    @Test func localRowsUseTheBackendsInboxIDs() {
        let store = RunStore()
        store.upsert(snap(runA, .needsYou))
        store.apply(event: ev(runA, 1, .question, ["question_id": .string("q-1"), "text": .string("Budget reached"),
                                                  "choices": .array([.string("Continue")])]))
        // A run's question row waits while it has an approval open, so the approval is another run's.
        store.upsert(snap("run-b", .needsYou))
        store.apply(event: ev("run-b", 1, .approval, [
            "approval_id": .string("approval-1"), "tool": .string("request_permission"), "title": .string("Read Mail"),
            "detail": .string(""), "risk": .string("low"), "requires_owner_auth": .bool(false),
        ]))
        store.upsert(snap("run-done", .done, ended: 50))
        let ids = Set(RunInboxSource.rows(store: store).map(\.id))
        #expect(ids == ["inbox-question-\(runA)-q-1", "inbox-approval-approval-1", "inbox-result-run-done"])
    }

    @Test func withoutTheInboxEngineTheRunsAreTheInbox() {
        let local = [InboxRow.local(id: "inbox-result-r1", kind: .result, runID: "r1")]
        #expect(InboxFeed.rows(backend: nil, local: local).map(\.id) == ["inbox-result-r1"])
    }

    @Test func backendItemsBecomeRowsBackedByTheInbox() {
        let rows = InboxFeed.rows(backend: [
            item("inbox-question-\(runA)-q-1", "question", background: true),
            item("inbox-approval-approval-1", "approval"),
            item("inbox-approval-r.1", "approval", approvalID: "\(runA).1", tool: "request_permission"),
            item("inbox-result-\(runA)", "result", error: "Timed out. Not retried: it was stopped."),
        ], local: [])
        #expect(rows.allSatisfy { $0.inboxBacked })
        let question = rows.first { $0.kind == .question }
        #expect(question?.title == "Budget reached")
        #expect(question?.choices == ["Continue", "Stop"])
        #expect(question?.questionID == "q-1")
        #expect(question?.from == "Compare prices")
        #expect(question?.background == true)
        let card = rows.first { $0.id == "inbox-approval-approval-1" }
        #expect(card?.approvalCard?.approvalId == "approval-1")
        #expect(card?.approvalCard?.offersAlways == false)
        let note = rows.first { $0.id == "inbox-approval-r.1" }
        #expect(note?.approvalCard == nil)
        #expect(note?.approvalNote?.approvalID == "\(runA).1")
        #expect(note?.approvalNote?.boardCanAnswer == true)
        let result = rows.first { $0.kind == .result }
        #expect(result?.outcome == "failed")
        #expect(result?.sentence == "Compared 4 prices.")
        #expect(result?.error == "Timed out. Not retried: it was stopped.")
    }

    @Test func theBackendWinsAndLocalRowsFillOnlyItsGaps() {
        let local = [
            InboxRow.local(id: "inbox-approval-approval-1", kind: .approval, runID: runA),
            InboxRow.local(id: "inbox-approval-approval-9", kind: .approval, runID: runA),
            InboxRow.local(id: "inbox-question-\(runA)-q-7", kind: .question, runID: runA),
            InboxRow.local(id: "inbox-result-r-ended", kind: .result, runID: "r-ended"),
        ]
        let rows = InboxFeed.rows(backend: [item("inbox-approval-approval-1", "approval")], local: local)
        #expect(rows.map(\.id).sorted() == ["inbox-approval-approval-1", "inbox-approval-approval-9", "inbox-question-\(runA)-q-7"])
        #expect(rows.first { $0.id == "inbox-approval-approval-1" }?.inboxBacked == true)
        #expect(rows.first { $0.id == "inbox-approval-approval-9" }?.inboxBacked == false)
    }

    @Test func theRunsOwnCardKeepsItsDetailInTheInboxButNeverAlwaysAllow() {
        let store = RunStore()
        store.upsert(snap(runA, .needsYou))
        let call = ToolCall(name: "files", arguments: [
            "approval_id": .string("approval-1"), "title": .string("Move 48 files"), "detail": .string("files apply"),
            "risk": .string("high"), "reasons": .array([.string("Outside your folders")]), "offers_always": .bool(true),
            "requires_owner_auth": .bool(true),
        ], status: .pending)
        _ = store.receiveApproval(call, requestID: runA)
        let local = RunInboxSource.rows(store: store)
        #expect(local.first?.approvalCard?.offersAlways == false)
        let rows = InboxFeed.rows(backend: [item("inbox-approval-approval-1", "approval")], local: local)
        #expect(rows.first?.approvalCard?.reasons == ["Outside your folders"])
        #expect(rows.first?.approvalCard?.offersAlways == false)
        #expect(rows.first?.inboxBacked == true)
    }

    @Test func aDismissedRowStaysGoneUntilItsRunFinishesAgain() {
        let model = InboxListModel()
        let first = InboxRow.local(id: "inbox-result-r1", kind: .result, runID: "r1", createdMs: 50)
        model.update([first])
        model.dismiss(first)
        model.update([first])
        #expect(model.groups.isEmpty)
        model.update([InboxRow.local(id: "inbox-result-r1", kind: .result, runID: "r1", createdMs: 90)])
        #expect(model.groups.first?.rows.first?.createdMs == 90)
    }

    @Test func inboxCardsShareOneModelPerApproval() {
        let registry = ApprovalCardRegistry()
        let request = ApprovalCardModel.Request(approvalId: "approval-3", title: "Run", detail: "ls", reasons: [], risk: .low,
                                                offersAlways: false, requiresOwnerAuth: false)
        let responder = PreviewApprovalResponder()
        let inbox = WorkspaceApprovalCards.model(for: request, responder: responder, registry: registry)
        let inspector = WorkspaceApprovalCards.model(for: request, responder: responder, registry: registry)
        #expect(inbox === inspector)
    }

    @Test func workspaceViewsNeverHostAPrivateApprovalModel() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../AIAgentUI/Workspace/Views").standardized
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("ApprovalCardHost(request:"), "\(file.lastPathComponent)")
        }
    }

    // MARK: Environment: the Inbox engine

    @Test func connectFindsTheInboxEngineAndFillsTheInboxFromIt() async {
        let transport = RecordingSkillsInbox()
        transport.inbox.items = [item("inbox-question-\(runA)-q-1", "question", background: true)]
        let env = environment(transport: transport)
        await env.connect()
        #expect(env.skillsInboxAvailable)
        #expect(env.skillsEngineAvailable)
        #expect(env.inbox.groups.first?.rows.first?.inboxBacked == true)
        #expect(env.inbox.badgeCount == 1)
    }

    @Test func withoutTheEngineTheInboxStaysOnRuns() async {
        let transport = RecordingSkillsInbox()
        transport.failInbox = true
        let store = RunStore()
        store.upsert(snap("r-done", .done, ended: 5))
        let env = environment(store: store, transport: transport)
        await env.connect()
        #expect(!env.skillsInboxAvailable)
        #expect(env.inbox.groups.first?.rows.first?.id == "inbox-result-r-done")
    }

    @Test func inboxActionsGoThroughInboxActWhenBacked() async {
        let transport = RecordingSkillsInbox()
        transport.inbox.items = [item("inbox-question-\(runA)-q-1", "question"), item("inbox-result-r2", "result", run: "r2")]
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: transport)
        await env.connect()
        let rows = env.inbox.groups.flatMap(\.rows)
        let question = try! #require(rows.first { $0.kind == .question })
        let result = try! #require(rows.first { $0.kind == .result })
        await env.answerInbox(question, choice: "Continue")
        await env.runAgain(result)
        #expect(transport.calls.contains("inbox.act inbox-question-\(runA)-q-1 answer Continue"))
        #expect(transport.calls.contains("inbox.act inbox-result-r2 run_again -"))
        #expect(client.answers.isEmpty)
        #expect(env.toast == "Started again in the background. Its result lands here.")
    }

    @Test func dismissingABackedResultTellsTheInbox() async {
        let transport = RecordingSkillsInbox()
        transport.inbox.items = [item("inbox-result-r2", "result", run: "r2")]
        let env = environment(transport: transport)
        await env.connect()
        let row = try! #require(env.inbox.groups.first?.rows.first)
        await env.dismissInbox(row)
        #expect(transport.calls.contains("inbox.act inbox-result-r2 dismiss -"))
        #expect(env.inbox.groups.isEmpty)
    }

    @Test func localRowsKeepTheirRunPaths() async {
        let transport = RecordingSkillsInbox()
        transport.failInbox = true
        let client = PreviewRunsClient()
        let store = RunStore()
        store.upsert(snap("r9", .failed, ended: 5))
        let env = environment(store: store, client: client, transport: transport)
        await env.connect()
        let row = InboxRow.local(id: "inbox-question-r9-q-2", kind: .question, runID: "r9", questionID: "q-2")
        await env.answerInbox(row, choice: "Stop")
        let result = try! #require(env.inbox.groups.first?.rows.first)
        await env.runAgain(result)
        #expect(client.answers == ["q-2: Stop"])
        #expect(client.started.last?.retryOf == "r9")
        #expect(!transport.calls.contains { $0.hasPrefix("inbox.act") })
    }

    @Test func confirmingAnInboxNoteSendsItsApprovalID() async {
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: RecordingSkillsInbox())
        let note = RunApprovalNote(approvalID: "\(runA).1", tool: "request_permission", title: "Read Mail", detail: "",
                                   risk: "low", requiresOwnerAuth: false)
        let row = InboxRow(id: "inbox-approval-\(runA).1", kind: .approval, runID: runA, workspaceID: "general", title: "Read Mail",
                           from: "Task", createdMs: 1, choices: [], questionID: nil, approvalCard: nil, approvalNote: note,
                           outcome: nil, sentence: nil)
        await env.confirmInbox(row, approved: true)
        #expect(client.answers == ["\(runA).1: approved"])
    }

    @Test func aPushedInboxChangeReachesTheList() async {
        let transport = RecordingSkillsInbox()
        let feed = InboxModel(transport: transport, reloadDelay: .zero)
        let workspaces = WorkspaceStore(persistence: InMemoryWorkspacePersistence(), auth: AllowAuth())
        let env = WorkspaceEnvironment(store: RunStore(), client: PreviewRunsClient(), workspaces: workspaces, grantFolder: { _ in },
                                       mission: nil, skillsInbox: transport, inboxFeed: feed,
                                       skillsLibrary: SkillsLibraryModel(transport: transport))
        await env.connect()
        #expect(env.inbox.groups.isEmpty)
        transport.inbox.items = [item("inbox-approval-approval-1", "approval")]
        feed.handle(action: "upsert", payload: ["id": "inbox-approval-approval-1", "open_count": 1])
        await feed.waitForPendingReload()
        #expect(env.inbox.groups.first?.kind == .approval)
    }

    @Test func theMenusInboxAndSkillsOpenTheSidebarOnceRunsAnswer() async {
        let env = environment(transport: RecordingSkillsInbox())
        #expect(!env.open(.inbox))
        #expect(env.navigation.destination != .inbox)
        await env.connect()
        #expect(env.open(.skills))
        #expect(env.navigation.destination == .skills)
        #expect(env.open(.inbox))
        #expect(env.navigation.destination == .inbox)
    }

    // MARK: Background

    @Test func aBackgroundRunStartsThenMovesToTheBackground() async {
        let transport = RecordingSkillsInbox()
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: transport)
        await env.connect()
        var draft = NewRunDraft(task: "Watch the build")
        draft.background = true
        await env.startNewRun(draft)
        #expect(client.started.count == 1)
        #expect(transport.calls.last == "run.background run-preview-1 true")
    }

    @Test func aForegroundRunNeverCallsBackground() async {
        let transport = RecordingSkillsInbox()
        let env = environment(transport: transport)
        await env.connect()
        await env.startNewRun(NewRunDraft(task: "Watch the build"))
        #expect(!transport.calls.contains { $0.hasPrefix("run.background") })
    }

    @Test func failedRunStartKeepsTheSheetAndDraftForRetry() async {
        let transport = RecordingSkillsInbox()
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: transport)
        await env.connect()
        var draft = NewRunDraft(task: "Watch the build")
        draft.background = true
        env.newRunDraft = draft
        env.isNewRunSheetPresented = true
        client.onStart = { _ in throw RecordingSkillsInbox.Down() }

        await env.startNewRun(draft)

        #expect(env.isNewRunSheetPresented)
        #expect(env.newRunDraft == draft)
        #expect(env.newRunStartError != nil)
        #expect(!env.isStartingRun)
        #expect(env.navigation.selectedRunID == nil)
        #expect(!transport.calls.contains { $0.hasPrefix("run.background") })

        client.onStart = nil
        await env.startNewRun(draft)
        #expect(client.started.count == 2)
        #expect(env.newRunStartError == nil)
        #expect(!env.isNewRunSheetPresented)
        #expect(env.newRunDraft == NewRunDraft())
    }

    @Test func anotherStartWhileWaitingSendsOnlyOneRequest() async {
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: RecordingSkillsInbox())
        await env.connect()
        let draft = NewRunDraft(task: "Watch the build")
        env.newRunDraft = draft
        env.isNewRunSheetPresented = true
        client.onStart = { _ in
            client.onStart = nil
            #expect(env.isStartingRun)
            await Task { @MainActor in await env.startNewRun(draft) }.value
        }

        await env.startNewRun(draft)

        #expect(client.started.count == 1)
        #expect(!env.isStartingRun)
        #expect(!env.isNewRunSheetPresented)
    }

    @Test func backgroundFailureOffersRecoveryOnTheRunThatAlreadyStarted() async throws {
        let transport = RecordingSkillsInbox()
        let client = PreviewRunsClient()
        let env = environment(client: client, transport: transport)
        await env.connect()
        var draft = NewRunDraft(task: "Watch the build")
        draft.background = true
        env.newRunDraft = draft
        env.isNewRunSheetPresented = true
        transport.failBackground = true

        await env.startNewRun(draft)

        let id = try #require(env.navigation.selectedRunID)
        #expect(id == "run-preview-1")
        #expect(env.store.entry(id)?.snapshot.spec.task == draft.task)
        #expect(!env.isNewRunSheetPresented)
        #expect(env.newRunDraft == NewRunDraft())
        #expect(env.newRunStartError == nil)
        let message = try #require(env.toast)
        #expect(message.localizedCaseInsensitiveContains("background"))
        #expect(message.contains("Move to Background"))
        #expect(transport.calls.filter { $0.hasPrefix("run.background") } == ["run.background \(id) true"])

        transport.failBackground = false
        let beforeRetry = transport.calls.count
        await env.moveToBackground(id)
        #expect(Array(transport.calls.dropFirst(beforeRetry)) == ["run.background \(id) true"])
        #expect(client.started.count == 1)
    }

    @Test func moveToBackgroundSaysWhereItsResultGoes() async {
        let transport = RecordingSkillsInbox()
        let env = environment(transport: transport)
        await env.connect()
        await env.moveToBackground("r5")
        #expect(transport.calls.last == "run.background r5 true")
        #expect(env.toast == "Moved to the background. Its questions and result land in the Inbox.")
    }

    @Test func backgroundRunsWearAChip() {
        var s = snap("r1", .working)
        s.background = true
        #expect(RunCardFacts.make(s, nowMs: 0).chips.contains { $0.kind == .background && $0.text == "Background" })
        #expect(!RunCardFacts.make(snap("r2", .working), nowMs: 0).chips.contains { $0.kind == .background })
    }

    // MARK: Skills

    @Test func skillRowsFollowTheSkillsOwnToggleAndEachWorkspacesOverride() {
        let row = LibrarySkillSource.row(entry("csv", enabled: true, workspaces: ["ledger-app": false]),
                                         workspaceIDs: ["general", "ledger-app", "thesis"])
        #expect(row.enabledIn == ["general", "thesis"])
        let off = LibrarySkillSource.row(entry("pdf", status: "disabled", enabled: false, workspaces: ["thesis": true]),
                                         workspaceIDs: ["general", "thesis"])
        #expect(off.enabledIn == ["thesis"])
        let unreviewed = LibrarySkillSource.row(entry("new", status: "needs_review", enabled: false, workspaces: ["general": true]),
                                                workspaceIDs: ["general"])
        #expect(unreviewed.enabledIn.isEmpty)
        #expect(unreviewed.status == "needs_review")
        #expect(row.uses == 2 && row.lastUsedMs == 5 && row.modes == ["code"] && row.scope == "global")
    }

    @Test func togglingInTheLibrarySetsThatWorkspacesOverride() async {
        let transport = RecordingSkillsInbox()
        transport.skills = [entry("csv", enabled: true)]
        let env = environment(transport: transport)
        await env.connect()
        let id = try! #require(env.workspaces.workspaces.first { $0.id != Workspace.generalID }?.id)
        #expect(env.skills.rows.first?.enabledIn.contains(id) == true)
        await env.skills.toggle("csv", workspaceID: id)
        #expect(transport.calls.contains("skill.set_enabled csv false \(id)"))
        #expect(env.skills.rows.first?.enabledIn.contains(id) == false)
        #expect(env.skills.rows.first?.enabledIn.contains(Workspace.generalID) == true)
    }

    @Test func aChangedLibraryReachesTheShelf() async {
        let transport = RecordingSkillsInbox()
        let env = environment(transport: transport)
        await env.connect()
        #expect(env.skills.rows.isEmpty)
        transport.skills = [entry("lab-report")]
        await env.skillsLibrary?.reload()
        #expect(env.skills.rows.map(\.id) == ["lab-report"])
    }

    @Test func newSkillLinkAndResultRenderInBothThemes() throws {
        let inbox = InboxListModel()
        var failed = try #require(InboxFeed.row(item("inbox-result-r2", "result", run: "r2", background: true,
                                                     error: "Timed out. Not retried: the budget was used up.")))
        failed.background = true
        inbox.update([failed])
        let views: [(String, AnyView)] = [
            ("new-skill", AnyView(NewSkillSheet(draft: .constant(SkillDraft(name: "lab-report", description: "Lab reports",
                                                                             modes: ["research"], instructions: "Go.")),
                                                onCancel: {}, onPreview: {}))),
            ("skill-link", AnyView(SkillLinkSheet(link: .constant(""), onCancel: {}, onPreview: {}))),
            ("inbox-backed-result", AnyView(WorkspaceInboxView(model: inbox, responder: nil, actions: InboxActions())
                .frame(width: 900, height: 460))),
        ]
        for (name, view) in views {
            let shots = WorkspaceRender.allModes(view, name: name)
            let light = try #require(shots.light, "\(name)")
            let dark = try #require(shots.dark, "\(name)")
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(name)")
        }
        #expect(WorkspaceInboxView.offersRunAgain(failed))
        #expect(!WorkspaceInboxView.offersRunAgain(InboxRow.local(id: "inbox-result-x", kind: .question, runID: "x")))
    }

    @Test func aNewSkillIsPreviewedLikeAnyImport() async throws {
        let transport = RecordingSkillsInbox()
        transport.preview = SkillImportPreviewWire(stagingID: "s1", name: "lab-report", description: "d", modes: [], source: "zip",
                                                   files: [], skillMD: "", replaces: false, approvable: true, problem: nil)
        let env = environment(transport: transport)
        await env.connect()
        let draft = SkillDraft(name: "lab-report", description: "Write lab reports.", modes: ["research"],
                               instructions: "Use the template.")
        await env.previewNewSkill(draft)
        #expect(transport.calls.last == "skill.import_preview zip")
        #expect(env.skillsLibrary?.importPreview?.stagingID == "s1")
        let zip = try #require(transport.zips.last)
        #expect(try SkillDraftTests.unzip(zip, "SKILL.md") == draft.skillMarkdown)
    }

    // Session 2 · Resume (integrator for the owner, 2026-10-27).

    @Test func aResumableResultResumesTheSameRunUnderTheBackendsRowID() async throws {
        let transport = RecordingSkillsInbox()
        var stopped = item("inbox-result-r2", "result", run: "r2", background: true,
                           error: "The app quit before it finished.")
        stopped.result?.resumable = true
        stopped.result?.note = "Not resumed on its own: you quit the app."
        transport.inbox.items = [stopped, item("inbox-result-r3", "result", run: "r3", background: true)]
        let env = environment(transport: transport)
        await env.connect()
        let rows = env.inbox.groups.flatMap(\.rows)
        let row = try #require(rows.first { $0.id == "inbox-result-r2" })  // the backend's id
        #expect(row.resumable && row.note == "Not resumed on its own: you quit the app.")
        #expect(rows.first { $0.id == "inbox-result-r3" }?.resumable == false)
        await env.resumeInbox(row)
        #expect(transport.calls.contains("inbox.act inbox-result-r2 resume -"))
        #expect(env.toast == "Resumed. It's back in Running.")
        #expect(!transport.calls.contains { $0.contains("run_again") })
    }

    @Test func aResumableResultRendersInBothThemes() throws {
        let inbox = InboxListModel()
        var row = try #require(InboxFeed.row(item("inbox-result-r2", "result", run: "r2", background: true,
                                                  error: "The agent restarted before it finished.")))
        row.resumable = true
        row.note = "Not resumed on its own: an approval was denied or expired."
        inbox.update([row])
        let shots = WorkspaceRender.allModes(WorkspaceInboxView(model: inbox, responder: nil, actions: InboxActions())
            .frame(width: 900, height: 460), name: "inbox-resumable-result")
        let light = try #require(shots.light)
        let dark = try #require(shots.dark)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
    }
}

@Suite("New skill draft")
struct SkillDraftTests {
    /// Reads one entry back with the system's unzip (the backend reads it with zipfile).
    static func unzip(_ data: Data, _ name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("skill-\(UUID().uuidString).zip")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, name]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: out, as: UTF8.self)
    }

    @Test func crcMatchesTheStandardCheckValue() {
        #expect(SkillZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func skillMarkdownHasValidFrontmatter() {
        let draft = SkillDraft(name: "lab-report", description: "Write \"lab\" reports: fast.", modes: ["code", "research"],
                               instructions: "Step one.\nStep two.")
        #expect(draft.skillMarkdown == """
        ---
        name: lab-report
        description: "Write \\"lab\\" reports: fast."
        modes: [code, research]
        ---

        Step one.
        Step two.

        """)
        #expect(draft.problem == nil)
    }

    @Test func noModesMeansEveryMode() {
        let draft = SkillDraft(name: "notes", description: "Take notes.", modes: [], instructions: "")
        #expect(!draft.skillMarkdown.contains("modes:"))
    }

    @Test func namesAndDescriptionsFollowTheSkillRules() {
        #expect(SkillDraft(name: "Lab Report", description: "x", modes: [], instructions: "").problem
                == "Use lowercase letters, digits and hyphens for the name.")
        #expect(SkillDraft(name: "-lab", description: "x", modes: [], instructions: "").problem
                == "Use lowercase letters, digits and hyphens for the name.")
        #expect(SkillDraft(name: String(repeating: "a", count: 65), description: "x", modes: [], instructions: "").problem
                == "Use lowercase letters, digits and hyphens for the name.")
        #expect(SkillDraft(name: "lab", description: " ", modes: [], instructions: "").problem
                == "Say when the agent should use it.")
        #expect(SkillDraft(name: "lab", description: "Use <b>", modes: [], instructions: "").problem
                == "The description can't contain < or >.")
        #expect(SkillDraft(name: "lab", description: String(repeating: "d", count: 1_025), modes: [], instructions: "").problem
                == "Keep the description under 1,024 characters.")
    }

    @Test func descriptionLineBreaksBecomeSpaces() {
        let draft = SkillDraft(name: "lab", description: "Two\nlines\u{0007}", modes: [], instructions: "")
        #expect(draft.skillMarkdown.contains("description: \"Two lines\""))
    }

    @Test func theZipHoldsExactlyTheSkillFile() throws {
        let draft = SkillDraft(name: "lab-report", description: "Write lab reports.", modes: [], instructions: "Go.")
        let zip = draft.zip()
        #expect(zip.starts(with: [0x50, 0x4B, 0x03, 0x04]))
        #expect(try Self.unzip(zip, "SKILL.md") == draft.skillMarkdown)
    }
}

extension InboxRow {
    static func local(id: String, kind: InboxRowKind, runID: String, createdMs: Int = 10, questionID: String? = nil) -> InboxRow {
        InboxRow(id: id, kind: kind, runID: runID, workspaceID: "general", title: "T", from: "Task", createdMs: createdMs,
                 choices: [], questionID: questionID, approvalCard: nil, approvalNote: nil,
                 outcome: kind == .result ? "failed" : nil, sentence: nil)
    }
}
#endif
