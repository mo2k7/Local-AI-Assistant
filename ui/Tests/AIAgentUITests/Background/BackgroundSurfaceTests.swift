#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct InboxNotifierTests {
    final class Recorder {
        var posted: [(id: String, title: String, body: String)] = []
        var removals: [(id: String, after: Duration)] = []
    }

    private func notifier(_ recorder: Recorder, shouldPost: Bool = true,
                          launchedAtMs: Int = 0) -> InboxNotifier {
        InboxNotifier(shouldPost: { shouldPost }, isAuthorized: { true },
                      post: { recorder.posted.append(($0, $1, $2)) },
                      scheduleRemoval: { recorder.removals.append(($0, $1)) },
                      launchedAtMs: launchedAtMs)
    }

    @Test func itemsFromBeforeThisLaunchNeverNotify() async {
        let recorder = Recorder()
        let inbox = notifier(recorder, launchedAtMs: 100)
        let old = InboxItemWire.sample(id: "old", kind: "result", created: 50)
        let fresh = InboxItemWire.sample(id: "new", kind: "approval", created: 150)
        await inbox.observe([old])          // the first reload: an old result only
        await inbox.observe([old, fresh])   // a new approval arrives
        #expect(recorder.posted.map(\.id) == ["com.aiagent.inbox.new"])
    }

    @Test func postsOnlyForNewBackgroundItems() async {
        let recorder = Recorder()
        let inbox = notifier(recorder)
        let mine = InboxItemWire.sample(id: "a1", kind: "approval", created: 1)
        let board = InboxItemWire.sample(id: "a2", kind: "approval", created: 2, background: false)
        await inbox.observe([mine, board])
        await inbox.observe([mine, board])  // nothing new
        #expect(recorder.posted.map(\.id) == ["com.aiagent.inbox.a1"])
        #expect(recorder.posted.first?.title == "Compare prices needs you")
        #expect(recorder.posted.first?.body == "Run command")
    }

    @Test func successHidesAfterEightSecondsProblemsStay() async {
        let recorder = Recorder()
        let inbox = notifier(recorder)
        var failed = InboxItemWire.sample(id: "r2", kind: "result", created: 2)
        failed.result?.outcome = "failed"
        failed.result?.error = "pytest: 3 failed"
        await inbox.observe([.sample(id: "r1", kind: "result", created: 1), failed])
        #expect(recorder.posted.map(\.title) == ["Compare prices · Done", "Compare prices · Failed"])
        #expect(recorder.posted.map(\.body) == ["Compared 4 prices.", "pytest: 3 failed"])
        #expect(recorder.removals.map(\.id) == ["com.aiagent.inbox.r1"])
        #expect(recorder.removals.first?.after == .seconds(8))
    }

    @Test func staysQuietWhenItShouldntPost() async {
        let recorder = Recorder()
        await notifier(recorder, shouldPost: false).observe([.sample(id: "q", kind: "question", created: 1)])
        #expect(recorder.posted.isEmpty)
    }
}

@MainActor
@Suite struct QuitGuardTests {
    @Test func copyForOneAndMany() {
        #expect(QuitGuard.message(running: 1) == "1 background task is running — Quit anyway?")
        #expect(QuitGuard.message(running: 3) == "3 background tasks are running — Quit anyway?")
    }

    @Test func zeroQuitsImmediatelyOthersAsk() {
        var asked = 0
        #expect(QuitGuard.decide(running: 0) { _ in asked += 1; return false } == .terminateNow)
        #expect(asked == 0)
        #expect(QuitGuard.decide(running: 2) { _ in asked += 1; return true } == .terminateNow)
        #expect(QuitGuard.decide(running: 2) { _ in false } == .terminateCancel)
        #expect(asked == 1)
    }
}

@Suite struct ApprovalCountdownHoursTests {
    @Test func formatsHoursFromOneHour() {
        #expect(ApprovalCountdown.mmss(3600) == "1:00:00")
        #expect(ApprovalCountdown.mmss(86_399) == "23:59:59")
        #expect(ApprovalCountdown.mmss(86_400) == "24:00:00")
    }

    @Test func keepsMinutesBelowOneHour() {
        #expect(ApprovalCountdown.mmss(125) == "2:05")
        #expect(ApprovalCountdown.mmss(3599) == "59:59")
    }
}

@MainActor
@Suite struct RunInBackgroundTests {
    @Test func commandOptionReturnSendsToBackground() throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        #expect(ComposerNSTextView.key(for: event) == .commandOptionReturn)
        let plain = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
            keyCode: 36))
        #expect(ComposerNSTextView.key(for: plain) == .submit)
    }

    @Test func startsTheRunThenMovesItToTheBackground() async throws {
        let runs = FakeRunsClient()
        let transport = FakeSkillsInboxTransport()
        let id = try await BackgroundTaskLauncher.start(draft: RunSpec(task: "  Tidy Downloads  "), attachments: [],
                                                        mode: .code, cap: nil, runs: runs,
                                                        transport: transport)
        #expect(id == .background("run-0000000000000000000000000000000c"))
        #expect(runs.started.map(\.task) == ["Tidy Downloads"])
        #expect(runs.started.first?.skillMode == "code")
        #expect(transport.calls.contains("run.background run-0000000000000000000000000000000c true"))
        await #expect(throws: BackgroundTaskLauncher.Failure.emptyTask) {
            _ = try await BackgroundTaskLauncher.start(draft: RunSpec(task: "  "), attachments: [], mode: .assistant,
                                                       cap: nil, runs: runs, transport: transport)
        }
    }

    @Test func attachmentsTravelWithTheBackgroundTask() async throws {
        let runs = FakeRunsClient()
        let transport = FakeSkillsInboxTransport()
        _ = try await BackgroundTaskLauncher.start(
            draft: RunSpec(task: "Summarise these"), attachments: ["/Users/me/Notes/a.pdf", "/Users/me/Notes/b.md"],
            mode: .research, cap: nil, runs: runs, transport: transport)
        // Attachments alone are a task, worded like the chat's own send.
        _ = try await BackgroundTaskLauncher.start(
            draft: RunSpec(task: "  "), attachments: ["/Users/me/Notes/a.pdf"], mode: .assistant, cap: nil,
            runs: runs, transport: transport)
        #expect(runs.started.map(\.task) == ["Summarise these", "See attached"])
        #expect(runs.started.map(\.inputPaths) == [["/Users/me/Notes/a.pdf", "/Users/me/Notes/b.md"],
                                                   ["/Users/me/Notes/a.pdf"]])
        #expect(ComposerText.outgoingPrompt(text: "  ", attachmentCount: 1) == "See attached")
    }

    @Test func unconfirmedBackgroundMoveKeepsTheStartedRunAndItsOriginalSettings() async throws {
        let runs = FakeRunsClient()
        let transport = FakeSkillsInboxTransport()
        transport.runControlError = IPCRequestError.disconnected
        let spec = RunSpec(task: "Review the draft", workspaceID: "project-a", mode: .plan,
                           model: "selected-model", deepThink: true)
        let result = try await BackgroundTaskLauncher.start(draft: spec, attachments: [], mode: .research,
                                                           cap: nil, runs: runs, transport: transport)
        let id = "run-0000000000000000000000000000000c"
        #expect(result == .backgroundUnconfirmed(id))
        #expect(runs.started.count == 1)
        #expect(runs.started.first?.workspaceID == "project-a")
        #expect(runs.started.first?.mode == .plan)
        #expect(runs.started.first?.model == "selected-model")
        #expect(runs.started.first?.deepThink == true)
        #expect(transport.calls == ["run.background \(id) true"])
    }

    @Test func lostStartReplyDirectsTheOwnerToCheckTheBoardBeforeRetrying() async {
        let runs = FakeRunsClient()
        let transport = FakeSkillsInboxTransport()
        runs.startError = IPCRequestError.timeout(method: "run.start")
        await #expect(throws: BackgroundTaskLauncher.Failure.startUnconfirmed) {
            _ = try await BackgroundTaskLauncher.start(draft: RunSpec(task: "Review"), attachments: [],
                                                       mode: .assistant, cap: nil, runs: runs,
                                                       transport: transport)
        }
        #expect(transport.calls.isEmpty)
    }

    @Test func onlyTheAttachmentsThatWereSentLeaveTheComposer() {
        // A file dropped while the task was starting stays for the next message.
        #expect(BackgroundTaskLauncher.remaining(current: ["/a", "/b", "/c"], sent: ["/a", "/b"])
                == ["/c"])
        #expect(BackgroundTaskLauncher.remaining(current: ["/a"], sent: ["/a"]) == [])
        #expect(BackgroundTaskLauncher.remaining(current: [], sent: ["/a"]) == [])
    }

    @Test func aRefusedStartNeverMovesAnythingToTheBackground() async {
        let runs = FakeRunsClient()
        runs.startError = IPCRequestError.backend(message: "input_paths has more than 100 paths",
                                                  code: nil)
        let transport = FakeSkillsInboxTransport()
        do {
            _ = try await BackgroundTaskLauncher.start(
                draft: RunSpec(task: "Sort"), attachments: (0...100).map { "/Users/me/f\($0)" }, mode: .assistant,
                cap: nil, runs: runs, transport: transport)
            Issue.record("the refusal must reach the composer")
        } catch {
            #expect(error.skillsInboxMessage == "input_paths has more than 100 paths")
        }
        #expect(!transport.calls.contains { $0.hasPrefix("run.background") })
    }
}

@MainActor
@Suite struct InboxViewTests {
    @Test func rendersAllKindsLightDark() async throws {
        let model = InboxModel(transport: PreviewSkillsInboxTransport(), reloadDelay: .zero)
        await model.reload()
        #expect(model.groups.count == 3)
        #expect(model.running.map(\.title) == ["Find flights to Lisbon in May",
                                                "Summarise this week's changes"])
        #expect(BackgroundRunningRows.stateLabel("working") == "Working")
        #expect(BackgroundRunningRows.stateLabel("needs_you") == "Needs You")
        #expect(BackgroundRunningRows.stateLabel("queued") == "Waiting to Start")
        for dark in [false, true] {
            let png = try await renderOffscreen(InboxView(model: model),
                                                size: CGSize(width: 620, height: 760), dark: dark)
            #expect(png.count > 10_000)
        }
        #expect(InboxView.outcomeLabel("done") == "Done" && InboxView.outcomeLabel("failed") == "Failed")
        #expect(InboxView.outcomeLabel("stopped") == "Stopped")
    }

    /// The pieces the workspace sidebar's Inbox hosts, at its 330 pt list column.
    @Test func runningPiecesRenderInTheWorkspaceListColumn() async throws {
        let model = InboxModel(transport: PreviewSkillsInboxTransport(), reloadDelay: .zero)
        await model.reload()
        let suite = "InboxViewTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let caps = BackgroundCapStore(defaults: defaults)
        caps.cap = 0.5
        for dark in [false, true] {
            let png = try await renderOffscreen(
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    BackgroundRunningRows(model: model, followInterval: .seconds(3_600))
                    BackgroundNewTaskCapRow(caps: caps)
                }
                .padding(8)
                .frame(width: 330),
                size: CGSize(width: 330, height: 420), dark: dark)
            #expect(png.count > 5_000)
        }
        #expect(BackgroundNewTaskCapRow.title == "Cap for new background tasks")
    }

    /// Session 4's workspace Inbox hosts the Running group and the new-task cap.
    @Test func theWorkspaceInboxShowsRunningTasksAndTheNewTaskCap() async throws {
        let running = InboxModel(transport: PreviewSkillsInboxTransport(), reloadDelay: .zero)
        await running.reload()
        #expect(running.running.count == 2)
        let suite = "InboxViewTests.workspace.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let caps = BackgroundCapStore(defaults: defaults)
        let shots = WorkspaceRender.allModes(
            WorkspaceInboxView(model: PreviewWorkspace.inbox(), responder: nil,
                               actions: InboxActions(), running: running, caps: caps)
                .frame(width: 900, height: 560),
            name: "inbox-running")
        let light = try #require(shots.light), dark = try #require(shots.dark)
        #expect(shots.reduce != nil)
        #expect(light.width == 900 && light.height == 560)
        #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light))
        let plain = try #require(WorkspaceRender.image(
            WorkspaceInboxView(model: PreviewWorkspace.inbox(), responder: nil, actions: InboxActions())
                .frame(width: 900, height: 560),
            mode: .light, name: "inbox-plain"))
        #expect(Self.pixels(light) != Self.pixels(plain))         // the section really drew
        #expect(WorkspaceInboxView.runningTitle == "Running")
    }

    @Test func aRunningTaskIsNeverHiddenBehindTheEmptyState() {
        #expect(WorkspaceInboxView.showsEmptyState(groupsEmpty: true, hasRunning: false))
        #expect(!WorkspaceInboxView.showsEmptyState(groupsEmpty: true, hasRunning: true))
        #expect(!WorkspaceInboxView.showsEmptyState(groupsEmpty: false, hasRunning: false))
    }

    private static func pixels(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

@MainActor
final class FakeRunsClient: BackgroundRunStarting {
    var started: [RunSpec] = []
    /// The backend's refusal of the next run.start (bad input_paths, say).
    var startError: Error?

    func startRun(_ spec: RunSpec) async throws -> RunSnapshot {
        if let startError { throw startError }
        started.append(spec)
        return RunSnapshot(id: "run-0000000000000000000000000000000c", spec: spec, state: .queued,
                           step: "", startedMs: 1, tokens: 0, costUSD: 0, filesTouched: 0,
                           approvalsWaiting: 0)
    }
}
#endif

#if os(macOS)
@MainActor
@Suite struct BackgroundEntryPointTests {
    @Test func inboxEntryShowsWhatNeedsYou() {
        #expect(BackgroundEntryPoints.inboxTitle(openCount: 0) == "Inbox")
        #expect(BackgroundEntryPoints.inboxTitle(openCount: 2) == "Inbox (2)")
        #expect(BackgroundEntryPoints.inboxSymbol(openCount: 0) == "bell")
        #expect(BackgroundEntryPoints.inboxSymbol(openCount: 1) == "bell.badge")
        #expect(NSImage(systemSymbolName: BackgroundEntryPoints.inboxSymbol(openCount: 1),
                        accessibilityDescription: nil) != nil)
        #expect(NSImage(systemSymbolName: BackgroundEntryPoints.skillsSymbol,
                        accessibilityDescription: nil) != nil)
    }

    /// The panel's Carbon hotkeys (⌘K, ⌘⇧K, ⌘⌥K; `PanelHotkeyRouter`) take their keys before
    /// any menu sees them, so the Window menu's Inbox and Skills keys must be other keys.
    @Test func windowMenuKeysStayClearOfThePanelHotkeys() throws {
        #expect(BackgroundEntryPoints.inboxKey.character == "i")
        #expect(BackgroundEntryPoints.skillsKey.character == "l")
        #expect(BackgroundEntryPoints.menuModifiers == [.command, .shift])
        let app = try IntegrationSource.read("App/AIAgentUIApp.swift")
        let shiftK = ".keyboardShortcut(\"k\", modifiers: [.command, .shift])"
        #expect(app.components(separatedBy: shiftK).count - 1 == 1)   // only Show / Hide Panel
        #expect(app.contains(".keyboardShortcut(BackgroundEntryPoints.inboxKey, "
                             + "modifiers: BackgroundEntryPoints.menuModifiers)"))
        #expect(app.contains(".keyboardShortcut(BackgroundEntryPoints.skillsKey, "
                             + "modifiers: BackgroundEntryPoints.menuModifiers)"))
    }
}
#endif
