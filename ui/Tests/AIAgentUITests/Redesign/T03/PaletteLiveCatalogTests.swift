import Foundation
import Testing
@testable import AIAgentApp

#if os(macOS)
/// The live catalog: real data only, existing paths only, honest stubs.
@Suite("T03 palette live catalog")
@MainActor
struct PaletteLiveCatalogTests {

    /// Records which injected action ran.
    final class Recorder {
        var asked: [(String, ExecutionMode?)] = []
        var stops = 0
        var modes: [ExecutionMode] = []
        var deep: [Bool] = []
        var models: [String] = []
        var switched: [String] = []
        var settings: [SettingsDeepLink] = []
        var terminal = 0
        var notes = 0
        var openedNoteIDs: [String] = []
        var openedNoteSessions: [String] = []
        var newSessions = 0
        var cleared = 0
    }

    func actions(_ r: Recorder, settings: Bool = true) -> PaletteActions {
        var a = PaletteActions()
        a.ask = { text, mode, done in
            r.asked.append((text, mode))
            done(true)
        }
        a.stop = { r.stops += 1 }
        a.setMode = { (mode: ExecutionMode) in r.modes.append(mode) }
        a.setDeepThink = { (on: Bool) in r.deep.append(on) }
        a.selectModel = { (id: String) in r.models.append(id) }
        a.newSession = { r.newSessions += 1 }
        a.switchSession = { (session: SessionListItem) in r.switched.append(session.sessionId) }
        a.openNotes = { r.notes += 1 }
        a.openNote = { id, session in
            r.openedNoteIDs.append(id)
            r.openedNoteSessions.append(session)
        }
        a.noteFromReply = { (done: @escaping @MainActor (String) -> Void) in done("Downloads cleanup") }
        a.openTerminal = { r.terminal += 1 }
        a.clearMessages = { r.cleared += 1 }
        if settings {
            a.openSettings = { (link: SettingsDeepLink) in r.settings.append(link) }
        }
        return a
    }

    func session(_ id: String, _ title: String, _ updated: Double) -> SessionListItem {
        SessionListItem(sessionId: id, title: title, memoryMode: .on, updatedAt: updated, status: "active")
    }

    func input(_ state: ComposerAgentState = .idle) -> PaletteLiveInput {
        var input = PaletteLiveInput()
        input.agentState = state
        input.sessions = [session("a", "Active one", 50), session("b", "Tax folders", 40),
                          session("c", "Week 6 notes", 30), session("d", "Ledger tests", 20),
                          session("e", "Oldest", 10)]
        input.activeSessionId = "a"
        input.now = Date(timeIntervalSince1970: 100)
        if state.isBusy {
            input.runningTask = .init(title: "Clean up Downloads", startedAt: Date(timeIntervalSince1970: 92.8),
                                      stepLabel: "Running command")
            input.shell.runningCommand = "du -sh ~/Downloads/* | sort -rh"
            input.shell.runningCount = 1
            input.shell.totalCount = 1
        }
        return input
    }

    func run(_ item: PaletteItem?, alt: Bool = false, in catalog: PaletteCatalog) -> PaletteModel {
        let model = PaletteModel(isOpen: true)
        if let item { model.run(item, alt: alt, in: catalog) }
        return model
    }

    // MARK: Groups

    @Test func liveDefaultHasNoInventedGroups() {
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(Recorder()))
        let groups = PaletteModel(isOpen: true).groups(in: catalog)
        #expect(groups.map(\.kind) == [.pinned, .tasks])
        // No front-app source and no file index (BACKEND.md R10): nothing listed.
        #expect(!catalog.items.contains { $0.group == .screen || $0.group == .files })
    }

    @Test func recentTasksAreTheSessionListNewestFirstWithoutTheOpenOne() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(r))
        let tasks = PaletteModel(isOpen: true).groups(in: catalog).first { $0.kind == .tasks }!
        #expect(tasks.items.map(\.title) == ["Tax folders", "Week 6 notes", "Ledger tests"])
        _ = run(tasks.items.first, in: catalog)
        #expect(r.switched == ["b"])
        // Searching reaches older sessions too.
        let model = PaletteModel(isOpen: true, query: "oldest")
        #expect(model.flatItems(in: catalog).contains { $0.title == "Oldest" })
    }

    @Test func switchSessionDrillsIntoEverySessionWithTheOpenOneChecked() {
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(Recorder()))
        let menu = catalog.menu(PaletteLiveCatalog.menuSessions)!
        #expect(menu.items.count == 5)
        #expect(menu.items.first { $0.isCurrent }?.title == "Active one")
    }

    @Test func notesComeFromNotesList() {
        var live = input()
        live.notes = [Note(id: "n1", title: "Thermodynamics guide", content: "Heat flows", workspaceKind: "tab",
                           isDefaultTab: false, tabOrder: 0, isPinned: true, source: "agent",
                           createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1))]
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(live, actions: actions(r))
        let model = PaletteModel(isOpen: true, query: "thermo")
        let note = model.flatItems(in: catalog).first { $0.group == .notes }
        #expect(note?.title == "Thermodynamics guide")
        _ = run(note, in: catalog)
        #expect(r.openedNoteIDs == ["n1"])
        #expect(r.openedNoteSessions == [live.activeSessionId])
        #expect(r.notes == 0)
        _ = run(catalog.items.first { $0.id == "notes" }, in: catalog)
        #expect(r.notes == 1)
        #expect(catalog.items.first { $0.id == "notes" }?.subtitle == "1 note · 1 pinned")
    }

    // MARK: Ask the Agent

    @Test func askSendsTheSentenceThroughTheComposerPath() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(r))
        let ask = catalog.makeAsk("find my tax return from last year")!
        #expect(ask.subtitle == "New task · Direct")
        let model = run(ask, in: catalog)
        #expect(r.asked.count == 1 && r.asked[0].0 == "find my tax return from last year" && r.asked[0].1 == nil)
        #expect(model.toast?.text == "New task: find my tax return from last year")
        _ = run(ask, alt: true, in: catalog)
        #expect(r.asked.last?.1 == .plan)
    }

    @Test func failedAskKeepsTheSearchForRetryAndWaitsForAcceptance() {
        var completion: (@MainActor (Bool) -> Void)?
        var actions = PaletteActions()
        actions.ask = { _, _, done in completion = done }
        let catalog = PaletteLiveCatalog.build(input(), actions: actions)
        let text = "organize my tax receipts"
        let model = PaletteModel(isOpen: true, query: text)

        model.handle(.enter, in: catalog)
        #expect(model.isOpen && model.toast == nil)
        completion?(false)
        #expect(model.isOpen && model.query == text)
        #expect(model.toast?.text.contains("wasn’t sent") == true)

        model.handle(.enter, in: catalog)
        completion?(true)
        #expect(!model.isOpen)
        #expect(model.toast?.text == PaletteCopy.toastNewTask(text))
    }

    @Test func whileRunningAskIsAnHonestStubAndSendsNothing() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(.running), actions: actions(r))
        let ask = catalog.makeAsk("skip the installers")!
        #expect(!ask.isEnabled)
        #expect(ask.alt == nil)
        #expect(ask.subtitle == PaletteCopy.correctionsUnavailable)
        let model = run(ask, in: catalog)
        model.run(ask, alt: true, in: catalog)
        #expect(r.asked.isEmpty)
        #expect(model.isOpen)

        let waiting = PaletteLiveCatalog.build(input(.waiting), actions: actions(r))
        #expect(waiting.makeAsk("x")?.isEnabled == false)
    }

    @Test func whileRunningAskIsACorrectionWhenTheBackendTakesOne() {
        let r = Recorder()
        var corrected: [String] = []
        var focused = 0
        var a = actions(r)
        var answer = true
        a.correct = { text, done in corrected.append(text); done(answer) }
        a.focusComposer = { focused += 1 }
        let catalog = PaletteLiveCatalog.build(input(.running), actions: a)
        let ask = catalog.makeAsk("skip the installers")!
        #expect(ask.isEnabled && ask.subtitle == "Sends as a correction · applies from the next step")
        let model = run(ask, in: catalog)
        #expect(corrected == ["skip the installers"] && r.asked.isEmpty)
        #expect(model.toast?.text == "Correction sent · applies from the next step")
        let row = catalog.items.first { $0.id == "correct" }!
        #expect(row.isEnabled)
        _ = run(row, in: catalog)
        #expect(focused == 1)

        let waiting = PaletteLiveCatalog.build(input(.waiting), actions: a)
        #expect(waiting.makeAsk("x")?.subtitle == "Sends as a correction · applies after you answer the card")

        answer = false  // refused: the toast says so, never "sent"
        let refused = run(catalog.makeAsk("too late"), in: catalog)
        #expect(refused.toast?.text == "Correction not sent")
    }

    @Test func replyingToAPlanSaysSo() {
        let catalog = PaletteLiveCatalog.build(input(.replying), actions: actions(Recorder()))
        let ask = catalog.makeAsk("yes, go ahead")!
        #expect(ask.subtitle == PaletteCopy.replyToPlan)
        #expect(ask.alt == nil)
    }

    // MARK: Current Task

    @Test func currentTaskStopRunsAndPauseAndCorrectionAreStubs() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(.running), actions: actions(r))
        let run = catalog.items.filter { $0.group == .run }
        #expect(run.map(\.title) == ["Stop Task", "Pause After This Step", "Send a Correction…"])
        #expect(run[0].subtitle == "Cancels du -sh")
        #expect(run[0].shortcut == "⌘.")
        #expect(catalog.runNote == "Clean up Downloads · 7.2s")
        let model = self.run(run[0], in: catalog)
        #expect(r.stops == 1)
        #expect(model.toast?.text == "Stop sent")
        #expect(!run[1].isEnabled && !run[2].isEnabled)
    }

    @Test func pauseAfterThisStepAsksTheBackendThenTheRowContinues() {
        var asked: [String] = []
        var answer = true
        var a = actions(Recorder())
        a.pause = { done in asked.append("pause"); done(answer) }
        a.continueTask = { done in asked.append("continue"); done(answer) }
        let catalog = PaletteLiveCatalog.build(input(.running), actions: a)
        let pause = catalog.items.first { $0.id == "pause" }!
        #expect(pause.isEnabled && pause.title == "Pause After This Step" && pause.subtitle == "Finishes this step, then waits")
        #expect(pause.shortcut == "\u{2318}\u{2325}P")
        #expect(run(pause, in: catalog).toast?.text == "Pauses after this step" && asked == ["pause"])

        var paused = input(.running)
        paused.pauseLabel = "Paused after step 2"
        let waiting = PaletteLiveCatalog.build(paused, actions: a)
        let goOn = waiting.items.first { $0.id == "pause" }!
        #expect(goOn.title == "Continue" && goOn.subtitle == "Paused after step 2" && goOn.isEnabled)
        #expect(run(goOn, in: waiting).toast?.text == "Continued" && asked == ["pause", "continue"])
        #expect(goOn.shortcut == "\u{2318}\u{2325}P")

        var pausing = input(.running)  // about to pause: the row takes the pause back
        pausing.pauseLabel = "Pauses after this step"
        let about = PaletteLiveCatalog.build(pausing, actions: a).items.first { $0.id == "pause" }!
        #expect(about.title == "Don't Pause" && about.subtitle == "Pauses after this step" && about.isEnabled)

        answer = false  // refused: the toast says so
        #expect(run(pause, in: catalog).toast?.text == "Pause not sent")
        #expect(run(goOn, in: waiting).toast?.text == "Continue not sent")
    }

    // MARK: Pinned, settings, tools

    @Test func modesAndThinkingLevelUseTheRealSetters() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(.running), actions: actions(r))
        let plan = catalog.menu(PaletteLiveCatalog.menuMode)!.items.first { $0.title == "Plan" }!
        let model = run(plan, in: catalog)
        #expect(r.modes == [.plan])
        #expect(model.toast?.text == "Mode: Plan · from your next message")

        let think = catalog.menu(PaletteLiveCatalog.menuThink)!
        #expect(think.items.map(\.title) == ["Standard", "High"])
        _ = run(think.items[1], in: catalog)
        #expect(r.deep == [true])
    }

    @Test func modelMenuListsTheLiveCatalogOnly() {
        let r = Recorder()
        let none = PaletteLiveCatalog.build(input(), actions: actions(r))
        #expect(none.menu(PaletteLiveCatalog.menuModel) == nil)
        #expect(none.items.first { $0.id == "sm" }?.isEnabled == false)

        var live = input()
        live.models = [GeminiModelOption.placeholder(name: "gemini-x")]
        live.selectedModelId = "gemini-x"
        let catalog = PaletteLiveCatalog.build(live, actions: actions(r))
        let menu = catalog.menu(PaletteLiveCatalog.menuModel)!
        #expect(menu.items.count == 1 && menu.items[0].isCurrent)
        _ = run(menu.items[0], in: catalog)
        #expect(r.models == ["gemini-x"])
    }

    @Test func toolsOpenToolPermissionsAtThatTool() {
        let r = Recorder()
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(r))
        let shell = catalog.items.first { $0.id == "tool:shell" }!
        #expect(shell.verb == "Permissions")
        _ = run(shell, in: catalog)
        #expect(r.settings == [.toolPermissions(.shell)])
        let privacy = catalog.items.first { $0.id == "sv" }!
        _ = run(privacy, in: catalog)
        #expect(r.settings.last == .pane(.privacy))
    }

    @Test func settingsRowsAreUnavailableUntilSettingsIsWired() {
        let catalog = PaletteLiveCatalog.build(input(), actions: actions(Recorder(), settings: false))
        for item in catalog.items where item.group == .tools {
            #expect(!item.isEnabled)
        }
        #expect(catalog.items.first { $0.id == "sf" }?.isEnabled == false)
    }

    @Test func noteFromReplyNeedsAReply() {
        let r = Recorder()
        let without = PaletteLiveCatalog.build(input(), actions: actions(r))
        let disabled = without.items.first { $0.id == "note" }!
        #expect(!disabled.isEnabled)
        #expect(disabled.subtitle == "No reply to save yet")

        var live = input()
        live.lastReply = "Done. All 38 files are in Archive/2026-10."
        let catalog = PaletteLiveCatalog.build(live, actions: actions(r))
        let model = run(catalog.items.first { $0.id == "note" }, in: catalog)
        #expect(model.toast?.text == "Saved to Notes · \"Downloads cleanup\"")
    }

    @Test func shortcutsAreOnlyTheOnesTheAppBinds() {
        let catalog = PaletteLiveCatalog.build(input(.running), actions: actions(Recorder()))
        let shown = Set(catalog.items.compactMap(\.shortcut))
        #expect(shown.isSubset(of: ["⌘.", "⌘1–3", "⌘⇧D", "⌘⌥P"]))  // ⌘⌥P: ComposerKey.commandOptionP
    }

    @Test func modelTextIsEscapedForDisplay() {
        var live = input()
        live.sessions = [session("x", "evil\u{202E}txt.exe", 60)]
        let catalog = PaletteLiveCatalog.build(live, actions: actions(Recorder()))
        let title = catalog.items.first { $0.id == "session:x" }!.title
        #expect(!title.unicodeScalars.contains { $0.value == 0x202E })
    }
}
#endif
