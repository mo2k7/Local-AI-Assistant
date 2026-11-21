//
//  PaletteLiveCatalog.swift
//  AIAgentUI
//
//  Redesign T03: builds the palette's catalog from the app's live state only.
//
//  - Commands are the app's existing paths: new session, switch session, modes
//    (`setExecutionMode`), Deep Think, model, notes, the terminal drawer, Stop.
//  - Recent Tasks are the session list (`AppState.sessions`); notes are the active
//    session's `notes.list` (`AppState.notes`).
//  - Settings and Tools open Settings panes through `SettingsDeepLink`; the host
//    injects `openSettings` (T13 wires the Settings window).
//  - "Ask the Agent" sends the sentence through the composer's call
//    (`AppState.sendPrompt`).
//
//  What has no data or no path is not invented: Recent Files and For What's on
//  Screen are left out (BACKEND.md R10). Corrections (`prompt.steer`) and Pause After
//  This Step (`prompt.pause`) are listed as unavailable when the backend can't take them.
//

import Foundation

// MARK: - Live input

/// A snapshot of the live state the palette lists. Built by `PaletteLiveHost`.
/// Session 4: a live agent run for the palette's Agents group.
struct PaletteAgentRun {
    let id: String
    /// Its ⌘ number while live.
    let number: Int?
    let title: String
    /// "Step 3 · Opening the listing" (the card's step line).
    let detail: String
    let workspace: String
    let open: @MainActor () -> Void
}

struct PaletteLiveInput {
    /// Session 4: live agent runs (Agents group) and skill names (Skills group).
    var agentRuns: [PaletteAgentRun] = []
    var skillNames: [String] = []
    var openSkills: (@MainActor () -> Void)?

    struct RunningTask {
        /// The owner's prompt for the running task (escaped, one line).
        var title: String
        var startedAt: Date?
        /// The header's step label ("Running command", "Thinking", …).
        var stepLabel: String
    }

    struct ShellSummary {
        /// The latest run's command as drawn (escaped).
        var latestCommand: String?
        /// The latest run's last output lines, or its "Exit 0 · 1.2 s" summary.
        var latestDetail: String?
        var runningCount: Int = 0
        var totalCount: Int = 0
        /// The latest finished run's exit code.
        var lastExit: Int32?
        /// The running command as drawn (escaped), if any.
        var runningCommand: String?
    }

    var agentState: ComposerAgentState = .idle
    var runningTask: RunningTask?
    /// The running task's pause ("Pauses after this step", "Paused after step 2"), if any.
    var pauseLabel: String?
    var mode: ExecutionMode = .direct
    var deepThink = false
    var attachmentCount = 0
    var models: [GeminiModelOption] = []
    var selectedModelId = ""
    var sessions: [SessionListItem] = []
    var activeSessionId = ""
    var notes: [Note] = []
    var lastReply: String?
    var shell = ShellSummary()
    var now = Date()
}

// MARK: - Actions (injected)

typealias PaletteAsk = @MainActor (_ text: String, _ mode: ExecutionMode?,
                                   _ done: @escaping @MainActor (Bool) -> Void) -> Void

/// Every path the palette can take. The live host fills what it can reach from
/// `AppState` / `ChatState` / `ShellState`; T13 injects the rest (`openSettings`).
/// A `nil` action lists its row as unavailable.
struct PaletteActions {
    /// Reports whether the request reached the backend through the normal prompt path.
    var ask: PaletteAsk?
    var stop: (@MainActor () -> Void)?
    var setMode: (@MainActor (ExecutionMode) -> Void)?
    var setDeepThink: (@MainActor (Bool) -> Void)?
    var selectModel: (@MainActor (String) -> Void)?
    var newSession: (@MainActor () -> Void)?
    var switchSession: (@MainActor (SessionListItem) -> Void)?
    var openNotes: (@MainActor () -> Void)?
    var openNote: (@MainActor (_ noteID: String, _ sessionID: String) -> Void)?
    /// Saves the last reply as a note; calls back with the note's title.
    var noteFromReply: (@MainActor (_ done: @escaping @MainActor (String) -> Void) -> Void)?
    var openTerminal: (@MainActor () -> Void)?
    var clearMessages: (@MainActor () -> Void)?
    /// Opens Settings at a pane or a tool's section. T13 wires the Settings window.
    var openSettings: (@MainActor (SettingsDeepLink) -> Void)?
    /// Sends `text` as a correction to the running task (`prompt.steer`) and calls back with
    /// whether it was sent; nil when the backend can't take one.
    var correct: (@MainActor (_ text: String, _ done: @escaping @MainActor (Bool) -> Void) -> Void)?
    /// Puts the caret in the composer.
    var focusComposer: (@MainActor () -> Void)?
    /// Pause after this step (`prompt.pause`) / go on (`prompt.continue`); each calls back
    /// with whether the backend took it. nil when the backend can't.
    var pause: (@MainActor (_ done: @escaping @MainActor (Bool) -> Void) -> Void)?
    var continueTask: (@MainActor (_ done: @escaping @MainActor (Bool) -> Void) -> Void)?
    /// Session 7: Compact Now (`context.compact`); calls back with whether the backend took it
    /// and the note to show. nil when the backend can't.
    var compactNow: (@MainActor (_ done: @escaping @MainActor (Bool, String) -> Void) -> Void)?

    init(ask: PaletteAsk? = nil,
         stop: (@MainActor () -> Void)? = nil,
         setMode: (@MainActor (ExecutionMode) -> Void)? = nil,
         setDeepThink: (@MainActor (Bool) -> Void)? = nil,
         selectModel: (@MainActor (String) -> Void)? = nil,
         newSession: (@MainActor () -> Void)? = nil,
         switchSession: (@MainActor (SessionListItem) -> Void)? = nil,
         openNotes: (@MainActor () -> Void)? = nil,
         openNote: (@MainActor (String, String) -> Void)? = nil,
         noteFromReply: (@MainActor (@escaping @MainActor (String) -> Void) -> Void)? = nil,
         openTerminal: (@MainActor () -> Void)? = nil,
         clearMessages: (@MainActor () -> Void)? = nil,
         openSettings: (@MainActor (SettingsDeepLink) -> Void)? = nil,
         correct: (@MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void)? = nil,
         focusComposer: (@MainActor () -> Void)? = nil) {
        self.correct = correct
        self.focusComposer = focusComposer
        self.ask = ask
        self.stop = stop
        self.setMode = setMode
        self.setDeepThink = setDeepThink
        self.selectModel = selectModel
        self.newSession = newSession
        self.switchSession = switchSession
        self.openNotes = openNotes
        self.openNote = openNote
        self.noteFromReply = noteFromReply
        self.openTerminal = openTerminal
        self.clearMessages = clearMessages
        self.openSettings = openSettings
    }
}

// MARK: - Live copy (reference/Palette.copy.md, verbatim unless noted)

enum PaletteLiveCopy {
    // Current Task
    static let stopTask = "Stop Task"
    static let stopVerb = "Stop"
    static let stopKeywords = "cancel halt kill"
    static func cancels(_ what: String) -> String { "Cancels " + what }
    static func runningFor(_ title: String, _ elapsed: String) -> String { title + " · running for " + elapsed }
    /// Deck: "…Finished steps stay on the timeline."
    static let stopDetail = "Finished steps stay on the timeline."
    /// Deck: "Stop sent · the current step is cancelled". Only the first half is known.
    static let stopSent = "Stop sent"
    static let factStep = "Step"
    static let factElapsed = "Elapsed"
    static let pauseAfterStep = "Pause After This Step"
    static let pauseVerb = "Pause"
    static let pauseHowTo = "Finishes this step, then waits"
    static let pauseDetail = "The task finishes the step it is on, then waits before the next one. Continue when you're ready; Stop still ends it."
    static let pauseSent = "Pauses after this step"
    static let pauseNotSent = "Pause not sent"
    static let continueTask = "Continue"
    static let continueVerb = "Continue"
    static let continueDetail = "The task goes on from the next step."
    static let continued = "Continued"
    static let continueNotSent = "Continue not sent"
    static let pauseKeywords = "hold wait"
    static let sendCorrection = "Send a Correction…"
    static let correctionHowTo = "Type it here and press ⏎, or in the composer"
    static let correctionNotSent = "Correction not sent"
    static let correctionAppliesNext = "Sends as a correction · applies from the next step"
    static let correctionAfterCard = "Sends as a correction · applies after you answer the card"
    static let correctionDetail =
        "The agent reads it before its next step. It never answers an approval card, and every action still asks as before."
    static let correctionVerb = "Write"
    static let correctionKeywords = "steer change tell"

    // Pinned
    static let switchMode = "Switch Mode…"
    static func modeNow(_ mode: String, busy: Bool) -> String {
        mode + " now" + (busy ? " · applies to your next message" : "")
    }
    static let modeKeywords = "direct plan teacher"
    static let deepThink = "Deep Think"
    static let deepOnSub = "On · stays on until you turn it off"
    static let deepOffSub = "Off"
    static let turnOff = "Turn Off"
    static let turnOn = "Turn On"
    static let deepKeywords = "reasoning slow careful think"
    static func deepToast(on: Bool) -> String { "Deep Think " + (on ? "on until you turn it off" : "off") }
    static let deepDetail =
        "Thinks longer before acting. Every message uses the High thinking level until you turn it off."
    static let factNow = "Now"
    static let factAppliesTo = "Applies to"
    static let everyMessage = "Every message"
    static let factAlso = "Also"
    static let deepSlash = "/deep in the field"
    static let on = "On"
    static let off = "Off"
    static let noteFromReply = "New Note from Reply"
    static let savesLastAnswer = "Saves the last answer to Notes"
    /// T02's composer copy for the same row.
    static let noReplyYet = "No reply to save yet"
    static let saveVerb = "Save"
    static let noteKeywords = "save summary"
    static func savedToNotes(_ title: String) -> String { "Saved to Notes · \"" + title + "\"" }
    static let openTerminal = "Open Terminal Panel"
    static func commandsRunning(_ n: Int) -> String { n == 1 ? "1 command running" : "\(n) commands running" }
    /// Deck: "12 commands today · last exit 0". The drawer keeps this session's runs, not "today".
    static func commandsSummary(_ n: Int, lastExit: Int32?) -> String {
        (n == 1 ? "1 command" : "\(n) commands") + (lastExit.map { " · last exit \($0)" } ?? "")
    }
    /// Not in the deck.
    static let noCommandsYet = "No commands yet"
    static let terminalKeywords = "shell console commands history"
    static let terminalOpened = "Terminal panel opened"
    static let terminalDetail =
        "Every command the agent runs, live, with exit status and duration. History is collapsed by default."

    // Recent Tasks (sessions) and notes
    static let openVerb = "Open"
    static let sessionKeywords = "session chat history"
    static let factUpdated = "Updated"
    static let factMemory = "Memory"
    static let notesKeywords = "note study flashcards guides"
    static let pinned = "Pinned"

    // Actions
    static let newSession = "New Session"
    static let newSessionSub = "Starts empty · this one is kept"
    static let newSessionKeywords = "chat start fresh"
    static let newSessionStarted = "New session started"
    /// Deck: "…This session stays in your history with its receipts." No receipts yet (R5).
    static let newSessionDetail = "Opens an empty timeline. This session stays in your history."
    static let switchSession = "Switch Session…"
    static func sessionCount(_ n: Int) -> String { n == 1 ? "1 session" : "\(n) sessions" }
    static let switchKeywords = "history open recent"
    /// Deck: "Every session with its title, mode and last activity." The list has no mode.
    static let switchDetail = "Every session with its title and last activity."
    static let sessionsMenu = "Sessions"
    static let openNotes = "Open Notes Panel"
    static func notesCount(_ n: Int, pinned: Int) -> String {
        (n == 1 ? "1 note" : "\(n) notes") + " · \(pinned) pinned"
    }
    static let openNotesKeywords = "study flashcards guides"
    static let notesOpened = "Notes panel opened"
    static let notesDetail = "Summaries, study guides, tables, flashcards and cheat sheets the agent made."
    static let clearMessages = "Clear Messages"
    /// Deck: "Clears this timeline · receipts are kept". No receipts yet (R5).
    static let clearSub = "Clears this timeline"
    static let clearKeywords = "reset delete chat"
    /// Deck: "Messages cleared · receipts kept".
    static let messagesCleared = "Messages cleared"
    /// Deck: "Removes the conversation from this session. Receipts and the audit log are not affected."
    static let clearDetail = "Removes the conversation from this timeline. The audit log is not affected."
    static let runVerb = "Run"

    // Tools
    static let permissionsVerb = "Permissions"
    static let toolDetail = "You don’t need to choose a tool. Describe the task and the agent picks one."
    static let toolActions = "Actions"

    // Settings
    static let opensInSettings = "Opens in Settings."
    static let model = "Model"
    static let modelKeywords = "gemini llm ai"
    static let thinkingLevel = "Thinking Level"
    static let thinkingKeywords = "reasoning effort"
    static let standard = "Standard"
    static let high = "High"
    static let standardDetail = "The default balance of speed and care."
    static let highDetail = "Slower and more careful. Deep Think uses this level."
    static let grantedFolders = "Granted Folders"
    static let foldersKeywords = "access permission write"
    static let toolPermissions = "Tool Permissions"
    static let toolPermissionsKeywords = "permission level ask never allow"
    static let withoutAsking = "Allowed Without Asking"
    static let withoutAskingKeywords = "always allow rules revoke"
    static let privacy = "Privacy and Audit Log"
    static let privacyKeywords = "data log retention"
    static let modelsLoading = "No models loaded yet"

    // Modes
    static let modeMenu = "Mode"
    static let directDetail = "Just do it. Risky steps still ask you first."
    static let planDetail = "Clarify, look around, propose a plan, then apply it after you approve."
    static let teacherDetail = "Explains each step as it goes."

    // Ask
    static let sendCorrectionVerb = "Send Correction"
    static let askContext = "Context"
    static func attachedCount(_ n: Int) -> String { n == 1 ? "1 file attached" : "\(n) files attached" }
    static let factMode = "Mode"
}

// MARK: - Builder

enum PaletteLiveCatalog {
    /// Recent Tasks shown before you type (the prototype lists three).
    static let recentSessionLimit = 3

    static let menuMode = "mode"
    static let menuThink = "think"
    static let menuModel = "model"
    static let menuSessions = "sessions"

    @MainActor
    static func build(_ input: PaletteLiveInput, actions: PaletteActions) -> PaletteCatalog {
        let busy = input.agentState.isBusy
        var items: [PaletteItem] = []
        var menus: [String: PaletteMenu] = [:]

        // Agents and Skills (Session 4 workspace window).
        items += workspaceItems(input)

        // Current Task (only while a task runs).
        if busy {
            items += runItems(input, actions: actions)
        }

        // Pinned.
        items += pinnedItems(input, actions: actions, busy: busy)

        // Recent Tasks: the session list, newest first, without the open one.
        let others = input.sessions
            .filter { $0.sessionId != input.activeSessionId }
            .sorted { $0.updatedAt > $1.updatedAt }
        for session in others {
            items.append(sessionItem(session, group: .tasks, input: input, actions: actions))
        }

        // Notes (search only; `notes.list` for the active session).
        for note in input.notes {
            items.append(noteItem(note, input: input, actions: actions))
        }

        // Actions, Tools, Settings.
        items += actionItems(input, actions: actions, busy: busy)
        items += toolItems(actions: actions)
        items += settingsItems(input, actions: actions)

        // Sub-lists.
        menus[menuMode] = modeMenu(input, actions: actions, busy: busy)
        menus[menuThink] = thinkMenu(input, actions: actions)
        if !input.models.isEmpty {
            menus[menuModel] = modelMenu(input, actions: actions)
        }
        menus[menuSessions] = PaletteMenu(
            key: menuSessions, title: PaletteLiveCopy.sessionsMenu,
            items: input.sessions.sorted { $0.updatedAt > $1.updatedAt }.map { session in
                var item = sessionItem(session, group: .menu, input: input, actions: actions)
                item.isCurrent = session.sessionId == input.activeSessionId
                return item
            })

        var catalog = PaletteCatalog(items: items, menus: menus, isBusy: busy)
        if let task = input.runningTask {
            let elapsed = task.startedAt.map { TimelineFormat.seconds(input.now.timeIntervalSince($0)) }
            catalog.runNote = [task.title, elapsed].compactMap { $0 }.joined(separator: " · ")
        }
        catalog.defaultLimits = [.tasks: recentSessionLimit]
        catalog.makeAsk = { raw in askItem(raw, input: input, actions: actions) }
        return catalog
    }

    // MARK: Current Task

    @MainActor
    private static func workspaceItems(_ input: PaletteLiveInput) -> [PaletteItem] {
        var items: [PaletteItem] = []
        for agent in input.agentRuns {
            let open = agent.open
            let action: PaletteRun = { _ in
                open()
                return .close
            }
            items.append(PaletteItem(id: "agent-\(agent.id)", group: .agents, icon: .cpu, title: agent.title,
                                     subtitle: "\(agent.workspace) · \(agent.detail)", keywords: agent.workspace,
                                     shortcut: agent.number.map { "⌘\($0)" }, verb: "Open Run", run: action))
        }
        var openSkills: PaletteRun?
        if let open = input.openSkills {
            openSkills = { _ in
                open()
                return .close
            }
        }
        for name in input.skillNames {
            items.append(PaletteItem(id: "skill-\(name)", group: .skills, icon: .spark, title: name, subtitle: "Skill",
                                     verb: "Open Skills", run: openSkills))
        }
        return items
    }

    private static func runItems(_ input: PaletteLiveInput, actions: PaletteActions) -> [PaletteItem] {
        let task = input.runningTask
        let step = task?.stepLabel ?? ""
        let elapsed = task?.startedAt.map { TimelineFormat.seconds(input.now.timeIntervalSince($0)) }
        var facts: [PaletteFact] = []
        if !step.isEmpty { facts.append(PaletteFact(key: PaletteLiveCopy.factStep, value: step)) }
        if let elapsed { facts.append(PaletteFact(key: PaletteLiveCopy.factElapsed, value: elapsed)) }
        let running = input.shell.runningCommand
        var stop = PaletteItem(
            id: "stop", group: .run, icon: .stop, tone: .ink, title: PaletteLiveCopy.stopTask,
            subtitle: running.map { PaletteLiveCopy.cancels(shortCommand($0)) } ?? (step.isEmpty ? nil : step),
            keywords: PaletteLiveCopy.stopKeywords, shortcut: "⌘.", verb: PaletteLiveCopy.stopVerb,
            preview: PalettePreview(
                subtitle: task.map { t in elapsed.map { PaletteLiveCopy.runningFor(t.title, $0) } ?? t.title },
                desc: PaletteLiveCopy.stopDetail,
                facts: facts,
                mono: running.map { command in
                    ["$ " + command, input.shell.latestDetail].compactMap { $0 }.joined(separator: "\n")
                }))
        if let stopAction = actions.stop {
            stop.run = { _ in
                stopAction()
                return .toast(PaletteLiveCopy.stopSent)
            }
        } else {
            stop.unavailableReason = PaletteCopy.notAvailableYet
        }

        // Pause After This Step (`prompt.pause`): it finishes the step it is on, then waits;
        // once it waits the row is Continue, while it's about to it's Don't Pause (both
        // `prompt.continue`). Unavailable on a backend without it. ⌘⌥P in the composer.
        var pause = PaletteItem(
            id: "pause", group: .run, icon: .pause, title: PaletteLiveCopy.pauseAfterStep,
            subtitle: PaletteCopy.notAvailableYet, keywords: PaletteLiveCopy.pauseKeywords,
            shortcut: RunCardActions.pauseShortcut, verb: PaletteLiveCopy.pauseVerb,
            preview: PalettePreview(desc: PaletteCopy.pauseUnavailableDetail),
            run: nil, unavailableReason: PaletteCopy.notAvailableYet)
        if let label = input.pauseLabel, let goOn = actions.continueTask {
            let aboutTo = label == ChatPause.Copy.pausing
            pause = PaletteItem(
                id: "pause", group: .run, icon: .play, tone: .accent,
                title: aboutTo ? RunCardActions.cancelPauseTitle : PaletteLiveCopy.continueTask,
                subtitle: label, keywords: PaletteLiveCopy.pauseKeywords + " continue resume go dont don't",
                shortcut: RunCardActions.pauseShortcut, verb: PaletteLiveCopy.continueVerb,
                preview: PalettePreview(desc: aboutTo ? RunCardActions.cancelPauseHelp + "."
                                                      : PaletteLiveCopy.continueDetail),
                run: { context in
                    goOn { ok in context.showToast(ok ? PaletteLiveCopy.continued : PaletteLiveCopy.continueNotSent) }
                    return .close
                })
        } else if let ask = actions.pause {
            pause.subtitle = PaletteLiveCopy.pauseHowTo
            pause.preview = PalettePreview(desc: PaletteLiveCopy.pauseDetail)
            pause.unavailableReason = nil
            pause.run = { context in
                ask { ok in context.showToast(ok ? PaletteLiveCopy.pauseSent : PaletteLiveCopy.pauseNotSent) }
                return .close
            }
        }

        // Corrections while a task runs (`prompt.steer`): typed here they are the Ask row;
        // this row puts the caret in the composer. Nothing is sent as a new prompt while a
        // run is active, and a backend that can't take corrections says so.
        var correct = PaletteItem(
            id: "correct", group: .run, icon: .pencil, tone: .accent, title: PaletteLiveCopy.sendCorrection,
            subtitle: PaletteCopy.correctionsUnavailable, keywords: PaletteLiveCopy.correctionKeywords,
            verb: PaletteLiveCopy.correctionVerb,
            preview: PalettePreview(desc: PaletteCopy.correctionsUnavailableDetail),
            run: nil, unavailableReason: PaletteCopy.correctionsUnavailable)
        if actions.correct != nil, let focus = actions.focusComposer {
            correct.subtitle = PaletteLiveCopy.correctionHowTo
            correct.preview = PalettePreview(desc: PaletteLiveCopy.correctionDetail)
            correct.unavailableReason = nil
            correct.run = { _ in
                focus()
                return .close
            }
        }
        return [stop, pause, correct]
    }

    /// "du -sh ~/Downloads/* | sort" → "du -sh" (the first two words).
    static func shortCommand(_ command: String) -> String {
        let words = command.split(whereSeparator: { $0.isWhitespace }).prefix(2)
        return TimelineFormat.display(words.joined(separator: " "), limit: 32)
    }

    // MARK: Pinned

    @MainActor
    private static func pinnedItems(_ input: PaletteLiveInput, actions: PaletteActions, busy: Bool) -> [PaletteItem] {
        let style = modeStyle(input.mode)
        var mode = PaletteItem(
            id: "mode", group: .pinned, icon: style.icon, tone: style.tone, title: PaletteLiveCopy.switchMode,
            subtitle: PaletteLiveCopy.modeNow(input.mode.displayName, busy: busy),
            keywords: PaletteLiveCopy.modeKeywords, shortcut: "⌘1–3", drill: menuMode, verb: PaletteCopy.choose,
            preview: PalettePreview(optionsMenu: menuMode))
        if actions.setMode != nil {
            mode.run = { _ in .drill(menuMode) }
        } else {
            mode.unavailableReason = PaletteCopy.notAvailableYet
        }

        let deepOn = input.deepThink
        var deep = PaletteItem(
            id: "deep", group: .pinned, icon: .brain, tone: .info, title: PaletteLiveCopy.deepThink,
            subtitle: deepOn ? PaletteLiveCopy.deepOnSub : PaletteLiveCopy.deepOffSub,
            keywords: PaletteLiveCopy.deepKeywords, shortcut: "⌘⇧D",
            chip: deepOn ? PaletteChip(text: PaletteLiveCopy.on, tone: .info) : nil,
            verb: deepOn ? PaletteLiveCopy.turnOff : PaletteLiveCopy.turnOn,
            preview: PalettePreview(
                desc: PaletteLiveCopy.deepDetail,
                facts: [
                    PaletteFact(key: PaletteLiveCopy.factNow, value: deepOn ? PaletteLiveCopy.on : PaletteLiveCopy.off),
                    PaletteFact(key: PaletteLiveCopy.factAppliesTo, value: PaletteLiveCopy.everyMessage),
                    PaletteFact(key: PaletteLiveCopy.factAlso, value: PaletteLiveCopy.deepSlash, isMono: true),
                ]))
        if let setDeepThink = actions.setDeepThink {
            deep.run = { _ in
                setDeepThink(!deepOn)
                return .toast(PaletteLiveCopy.deepToast(on: !deepOn))
            }
        } else {
            deep.unavailableReason = PaletteCopy.notAvailableYet
        }

        let reply = input.lastReply
        var note = PaletteItem(
            id: "note", group: .pinned, icon: .note, title: PaletteLiveCopy.noteFromReply,
            subtitle: reply == nil ? PaletteLiveCopy.noReplyYet : PaletteLiveCopy.savesLastAnswer,
            keywords: PaletteLiveCopy.noteKeywords, verb: PaletteLiveCopy.saveVerb,
            preview: PalettePreview(quote: reply.map { TimelineFormat.display($0, limit: 280) }))
        if reply != nil, let save = actions.noteFromReply {
            note.run = { context in
                save { title in context.showToast(PaletteLiveCopy.savedToNotes(title)) }
                return .close
            }
        } else {
            note.unavailableReason = reply == nil ? PaletteLiveCopy.noReplyYet : PaletteCopy.notAvailableYet
        }

        let shell = input.shell
        let terminalSub: String = shell.runningCount > 0
            ? PaletteLiveCopy.commandsRunning(shell.runningCount)
            : shell.totalCount > 0
                ? PaletteLiveCopy.commandsSummary(shell.totalCount, lastExit: shell.lastExit)
                : PaletteLiveCopy.noCommandsYet
        var terminal = PaletteItem(
            id: "term", group: .pinned, icon: .terminal, title: PaletteLiveCopy.openTerminal,
            subtitle: terminalSub, keywords: PaletteLiveCopy.terminalKeywords, verb: PaletteLiveCopy.openVerb,
            preview: PalettePreview(
                desc: PaletteLiveCopy.terminalDetail,
                mono: shell.latestCommand.map { command in
                    ["$ " + command, shell.latestDetail].compactMap { $0 }.joined(separator: "\n")
                }))
        if let open = actions.openTerminal {
            terminal.run = { _ in
                open()
                return .toast(PaletteLiveCopy.terminalOpened)
            }
        } else {
            terminal.unavailableReason = PaletteCopy.notAvailableYet
        }
        // Session 7: Compact Now. A running task stores the results it has finished with at its
        // next step (it can read them back); an idle chat starts a fresh context.
        var compact = PaletteItem(
            id: "compact", group: .pinned, icon: .summary, title: ContextCompactionCopy.compactNow,
            subtitle: PaletteCopy.notAvailableYet, keywords: ContextCompactionCopy.keywords,
            verb: ContextCompactionCopy.verb,
            preview: PalettePreview(desc: ContextCompactionCopy.paletteDetail),
            run: nil, unavailableReason: PaletteCopy.notAvailableYet)
        if let compactNow = actions.compactNow {
            compact.subtitle = busy ? ContextCompactionCopy.runningSub : ContextCompactionCopy.chatSub
            compact.unavailableReason = nil
            compact.run = { context in
                compactNow { _, note in context.showToast(note) }
                return .close
            }
        }
        return [mode, deep, note, terminal, compact]
    }

    // MARK: Sessions and notes

    @MainActor
    private static func sessionItem(_ session: SessionListItem, group: PaletteGroupKind,
                                    input: PaletteLiveInput, actions: PaletteActions) -> PaletteItem {
        let updated = TimelineFormat.messageTime(Date(timeIntervalSince1970: session.updatedAt), now: input.now)
        var item = PaletteItem(
            id: "session:" + session.sessionId, group: group, icon: .history,
            title: TimelineFormat.display(session.title), subtitle: updated,
            keywords: PaletteLiveCopy.sessionKeywords, verb: PaletteLiveCopy.openVerb,
            preview: PalettePreview(facts: [
                PaletteFact(key: PaletteLiveCopy.factUpdated, value: updated),
                PaletteFact(key: PaletteLiveCopy.factMemory, value: session.memoryMode.displayName),
            ]))
        if let switchSession = actions.switchSession {
            item.run = { _ in
                switchSession(session)
                return .close
            }
        } else {
            item.unavailableReason = PaletteCopy.notAvailableYet
        }
        return item
    }

    @MainActor
    private static func noteItem(_ note: Note, input: PaletteLiveInput, actions: PaletteActions) -> PaletteItem {
        let updated = TimelineFormat.messageTime(note.updatedAt, now: input.now)
        var item = PaletteItem(
            id: "note:" + note.id, group: .notes, icon: .note, tone: .accent,
            title: TimelineFormat.display(note.displayTitle),
            subtitle: note.isPinned ? PaletteLiveCopy.pinned + " · " + updated : updated,
            keywords: PaletteLiveCopy.notesKeywords + " " + note.tags.joined(separator: " "),
            verb: PaletteLiveCopy.openVerb,
            preview: PalettePreview(
                quote: {
                    let text = TimelineFormat.display(note.displayContent, limit: 280)
                    return text.isEmpty ? nil : text
                }(),
                facts: [PaletteFact(key: PaletteLiveCopy.factUpdated, value: updated)]))
        if let open = actions.openNote, !input.activeSessionId.isEmpty {
            let sessionID = input.activeSessionId
            item.run = { _ in
                open(note.id, sessionID)
                return .close
            }
        } else {
            item.unavailableReason = PaletteCopy.notAvailableYet
        }
        return item
    }

    // MARK: Actions

    @MainActor
    private static func actionItems(_ input: PaletteLiveInput, actions: PaletteActions, busy: Bool) -> [PaletteItem] {
        var newSession = PaletteItem(
            id: "new", group: .actions, icon: .plus, title: PaletteLiveCopy.newSession,
            subtitle: PaletteLiveCopy.newSessionSub, keywords: PaletteLiveCopy.newSessionKeywords,
            verb: PaletteLiveCopy.runVerb, preview: PalettePreview(desc: PaletteLiveCopy.newSessionDetail))
        if let create = actions.newSession {
            newSession.run = { _ in
                create()
                return .toast(PaletteLiveCopy.newSessionStarted)
            }
        } else {
            newSession.unavailableReason = PaletteCopy.notAvailableYet
        }

        var switcher = PaletteItem(
            id: "sw", group: .actions, icon: .history, title: PaletteLiveCopy.switchSession,
            subtitle: PaletteLiveCopy.sessionCount(input.sessions.count), keywords: PaletteLiveCopy.switchKeywords,
            drill: menuSessions, verb: PaletteCopy.choose, preview: PalettePreview(desc: PaletteLiveCopy.switchDetail))
        if actions.switchSession != nil, !input.sessions.isEmpty {
            switcher.run = { _ in .drill(menuSessions) }
        } else {
            switcher.unavailableReason = PaletteCopy.notAvailableYet
        }

        let pinnedNotes = input.notes.filter(\.isPinned).count
        var notes = PaletteItem(
            id: "notes", group: .actions, icon: .note, title: PaletteLiveCopy.openNotes,
            subtitle: input.notes.isEmpty ? nil : PaletteLiveCopy.notesCount(input.notes.count, pinned: pinnedNotes),
            keywords: PaletteLiveCopy.openNotesKeywords, verb: PaletteLiveCopy.runVerb,
            preview: PalettePreview(desc: PaletteLiveCopy.notesDetail))
        if let open = actions.openNotes {
            notes.run = { _ in
                open()
                return .toast(PaletteLiveCopy.notesOpened)
            }
        } else {
            notes.unavailableReason = PaletteCopy.notAvailableYet
        }

        var clear = PaletteItem(
            id: "clear", group: .actions, icon: .x, title: PaletteLiveCopy.clearMessages,
            subtitle: PaletteLiveCopy.clearSub, keywords: PaletteLiveCopy.clearKeywords,
            verb: PaletteLiveCopy.runVerb, preview: PalettePreview(desc: PaletteLiveCopy.clearDetail))
        if let clearMessages = actions.clearMessages {
            clear.run = { _ in
                clearMessages()
                return .toast(PaletteLiveCopy.messagesCleared)
            }
        } else {
            clear.unavailableReason = PaletteCopy.notAvailableYet
        }
        return [newSession, switcher, notes, clear]
    }

    // MARK: Tools

    /// The deck's tools that exist as Settings › Tool Permissions sections, in deck order.
    /// "Read Screen" has no section (no `Tool` case) and is left out.
    static let tools: [(tool: Tool, icon: IconKey, title: String, sub: String, keywords: String)] = [
        (.files, .folder, "Files", "Find, read, inspect, propose changes, apply", "find read move rename"),
        (.shell, .terminal, "Shell", "Run terminal commands", "terminal command bash zsh"),
        (.web, .globe, "Web", "Search and read pages", "browse internet search"),
        (.notes, .note, "Notes", "Summaries, guides, flashcards, tables", "study"),
        (.computerUse, .pointer, "Computer Use", "Operates other apps with its own cursor",
         "click type automate cursor apps"),
        (.system, .shield, SettingsToolStyle.name(.system), SettingsToolStyle.detail(.system),
         "system settings keychain passwords"),
    ]

    @MainActor
    private static func toolItems(actions: PaletteActions) -> [PaletteItem] {
        tools.map { entry in
            var item = PaletteItem(
                id: "tool:" + entry.tool.rawValue, group: .tools, icon: entry.icon, title: entry.title,
                subtitle: entry.sub, keywords: entry.keywords, verb: PaletteLiveCopy.permissionsVerb,
                preview: PalettePreview(
                    desc: PaletteLiveCopy.toolDetail,
                    listTitle: PaletteLiveCopy.toolActions,
                    list: ToolActionCatalog.all.filter { $0.tool == entry.tool }
                        .map { PaletteListRow(icon: entry.icon, text: $0.label) }))
            if let openSettings = actions.openSettings {
                // Tools › Permissions opens Settings › Tool Permissions at this tool.
                let link = SettingsDeepLink.toolPermissions(entry.tool)
                item.run = { _ in
                    openSettings(link)
                    return .close
                }
            } else {
                item.unavailableReason = PaletteCopy.notAvailableYet
            }
            return item
        }
    }

    // MARK: Settings

    @MainActor
    private static func settingsItems(_ input: PaletteLiveInput, actions: PaletteActions) -> [PaletteItem] {
        var model = PaletteItem(
            id: "sm", group: .settings, icon: .cpu, title: PaletteLiveCopy.model,
            subtitle: selectedModelName(input), keywords: PaletteLiveCopy.modelKeywords, drill: menuModel,
            verb: PaletteCopy.choose, preview: PalettePreview(optionsMenu: menuModel))
        if actions.selectModel != nil, !input.models.isEmpty {
            model.run = { _ in .drill(menuModel) }
        } else {
            model.drill = nil
            model.unavailableReason = PaletteLiveCopy.modelsLoading
            model.preview = PalettePreview(desc: PaletteLiveCopy.modelsLoading)
        }

        var think = PaletteItem(
            id: "st", group: .settings, icon: .sliders, title: PaletteLiveCopy.thinkingLevel,
            subtitle: input.deepThink ? PaletteLiveCopy.high : PaletteLiveCopy.standard,
            keywords: PaletteLiveCopy.thinkingKeywords, drill: menuThink, verb: PaletteCopy.choose,
            preview: PalettePreview(optionsMenu: menuThink))
        if actions.setDeepThink != nil {
            think.run = { _ in .drill(menuThink) }
        } else {
            think.unavailableReason = PaletteCopy.notAvailableYet
        }

        func pane(_ id: String, _ icon: IconKey, _ title: String, _ keywords: String,
                  _ link: SettingsDeepLink) -> PaletteItem {
            var item = PaletteItem(
                id: id, group: .settings, icon: icon, title: title, keywords: keywords,
                verb: PaletteLiveCopy.openVerb, preview: PalettePreview(desc: PaletteLiveCopy.opensInSettings))
            if let openSettings = actions.openSettings {
                item.run = { _ in
                    openSettings(link)
                    return .close
                }
            } else {
                item.unavailableReason = PaletteCopy.notAvailableYet
            }
            return item
        }

        return [
            model,
            think,
            pane("sf", .folder, PaletteLiveCopy.grantedFolders, PaletteLiveCopy.foldersKeywords, .pane(.folders)),
            pane("sp", .shield, PaletteLiveCopy.toolPermissions, PaletteLiveCopy.toolPermissionsKeywords,
                 .pane(.toolPermissions)),
            pane("sw2", .check, PaletteLiveCopy.withoutAsking, PaletteLiveCopy.withoutAskingKeywords,
                 .pane(.withoutAsking)),
            pane("sv", .eye, PaletteLiveCopy.privacy, PaletteLiveCopy.privacyKeywords, .pane(.privacy)),
        ]
    }

    private static func selectedModelName(_ input: PaletteLiveInput) -> String? {
        if let model = input.models.first(where: { $0.id == input.selectedModelId }) {
            return model.resolvedDisplayName
        }
        return input.selectedModelId.isEmpty ? nil : input.selectedModelId
    }

    // MARK: Sub-lists

    static func modeStyle(_ mode: ExecutionMode) -> (icon: IconKey, tone: PaletteTone, detail: String, key: String) {
        switch mode {
        case .direct: return (.bolt, .accent, PaletteLiveCopy.directDetail, "⌘1")
        case .plan: return (.list, .toolCall, PaletteLiveCopy.planDetail, "⌘2")
        case .teacher: return (.book, .streaming, PaletteLiveCopy.teacherDetail, "⌘3")
        }
    }

    /// Runs `body`, then closes with `toast`.
    private static func perform(toast: String, _ body: @escaping @MainActor () -> Void) -> PaletteRun {
        { _ in
            body()
            return .toast(toast)
        }
    }

    /// `mk(title, val, setKey, opts)`: one option row of a sub-list.
    private static func option(id: String, icon: IconKey, tone: PaletteTone?, label: String, detail: String?,
                               shortcut: String?, menuTitle: String, currentLabel: String,
                               run: PaletteRun?) -> PaletteItem {
        let isCurrent = label == currentLabel
        return PaletteItem(
            id: "o-" + id, group: .menu, icon: icon, tone: tone, title: label, subtitle: detail,
            shortcut: shortcut, isCurrent: isCurrent, verb: PaletteCopy.choose,
            preview: PalettePreview(
                title: label, subtitle: menuTitle, desc: detail,
                facts: [PaletteFact(key: PaletteCopy.current, value: isCurrent ? PaletteCopy.yes : currentLabel)]),
            run: run, unavailableReason: run == nil ? PaletteCopy.notAvailableYet : nil)
    }

    @MainActor
    private static func modeMenu(_ input: PaletteLiveInput, actions: PaletteActions, busy: Bool) -> PaletteMenu {
        let title = PaletteLiveCopy.modeMenu
        let items = ExecutionMode.allCases.map { mode in
            let style = modeStyle(mode)
            let toast = PaletteCopy.menuToast(title, mode.displayName, busy: busy)
            let run: PaletteRun? = actions.setMode.map { setMode in
                perform(toast: toast) { setMode(mode) }
            }
            return option(id: mode.rawValue, icon: style.icon, tone: style.tone, label: mode.displayName,
                          detail: style.detail, shortcut: style.key, menuTitle: title,
                          currentLabel: input.mode.displayName, run: run)
        }
        return PaletteMenu(key: menuMode, title: title, items: items)
    }

    /// Thinking Level maps onto the app's one real control: Deep Think off = Standard,
    /// on = High ("Deep Think uses this level"). The deck's "Low" has no app path.
    @MainActor
    private static func thinkMenu(_ input: PaletteLiveInput, actions: PaletteActions) -> PaletteMenu {
        let title = PaletteLiveCopy.thinkingLevel
        let current = input.deepThink ? PaletteLiveCopy.high : PaletteLiveCopy.standard
        let levels: [(String, String, Bool)] = [
            (PaletteLiveCopy.standard, PaletteLiveCopy.standardDetail, false),
            (PaletteLiveCopy.high, PaletteLiveCopy.highDetail, true),
        ]
        let items = levels.map { label, detail, deep in
            let toast = PaletteCopy.menuToast(title, label, busy: false)
            let run: PaletteRun? = actions.setDeepThink.map { set in
                perform(toast: toast) { set(deep) }
            }
            return option(id: label, icon: .sliders, tone: nil, label: label, detail: detail, shortcut: nil,
                          menuTitle: title, currentLabel: current, run: run)
        }
        return PaletteMenu(key: menuThink, title: title, items: items)
    }

    @MainActor
    private static func modelMenu(_ input: PaletteLiveInput, actions: PaletteActions) -> PaletteMenu {
        let title = PaletteLiveCopy.model
        let current = selectedModelName(input) ?? ""
        let items = input.models.map { model in
            let label = model.resolvedDisplayName
            let toast = PaletteCopy.menuToast(title, label, busy: false)
            let id = model.id
            let run: PaletteRun? = actions.selectModel.map { select in
                perform(toast: toast) { select(id) }
            }
            return option(id: model.id, icon: .cpu, tone: nil, label: label, detail: model.resolvedDescription,
                          shortcut: nil, menuTitle: title, currentLabel: current, run: run)
        }
        return PaletteMenu(key: menuModel, title: title, items: items)
    }

    // MARK: Ask the Agent

    @MainActor
    static func askItem(_ raw: String, input: PaletteLiveInput, actions: PaletteActions) -> PaletteItem? {
        guard !raw.isEmpty else { return nil }
        let shown = TimelineFormat.display(raw, limit: 200)
        let title = "“" + shown + "”"
        if input.agentState.isBusy, let correct = actions.correct {
            // "Ask the Agent" is a correction while a task runs (never a new prompt).
            let waiting = input.agentState == .waiting
            let subtitle = waiting ? PaletteLiveCopy.correctionAfterCard : PaletteLiveCopy.correctionAppliesNext
            return PaletteItem(
                id: "ask", group: .ask, icon: .brain, tone: .accent, title: title,
                subtitle: subtitle, verb: PaletteLiveCopy.sendCorrectionVerb,
                preview: PalettePreview(
                    title: PaletteCopy.groupAsk, subtitle: subtitle, quote: shown,
                    desc: PaletteLiveCopy.correctionDetail),
                run: { context in
                    correct(raw) { sent in
                        let message = sent
                            ? (waiting ? ComposerCopy.correctionAfterCard : ComposerCopy.correctionSent)
                            : PaletteLiveCopy.correctionNotSent
                        context.finishAsk(sent, message)
                    }
                    return .stayOpen
                })
        }
        if input.agentState.isBusy {
            // A backend without `prompt.steer`: listed, says so, and sends nothing
            // (never as a new prompt while a run is active).
            return PaletteItem(
                id: "ask", group: .ask, icon: .brain, tone: .accent, title: title,
                subtitle: PaletteCopy.correctionsUnavailable, verb: PaletteLiveCopy.sendCorrectionVerb,
                preview: PalettePreview(
                    title: PaletteCopy.groupAsk, subtitle: PaletteCopy.correctionsUnavailable, quote: shown,
                    desc: PaletteCopy.correctionsUnavailableDetail),
                run: nil, unavailableReason: PaletteCopy.correctionsUnavailable)
        }

        let replying = input.agentState == .replying
        let modeName = input.mode.displayName
        let sub = replying ? PaletteCopy.replyToPlan : PaletteCopy.newTask(modeName, deepThink: input.deepThink)
        var item = PaletteItem(
            id: "ask", group: .ask, icon: .brain, tone: .accent, title: title, subtitle: sub,
            verb: PaletteCopy.ask,
            preview: PalettePreview(
                title: PaletteCopy.groupAsk,
                subtitle: replying ? PaletteCopy.replyToPlan : PaletteCopy.startsNewTask,
                quote: shown,
                facts: [
                    PaletteFact(key: PaletteLiveCopy.factMode, value: modeName),
                    PaletteFact(key: PaletteLiveCopy.deepThink,
                                value: input.deepThink ? PaletteLiveCopy.on : PaletteLiveCopy.off),
                    PaletteFact(key: PaletteLiveCopy.askContext,
                                value: input.attachmentCount == 0
                                    ? PaletteCopy.noneAttached : PaletteLiveCopy.attachedCount(input.attachmentCount)),
                ],
                note: PaletteNote(icon: .shield, text: PaletteCopy.anythingRisky)))
        guard let ask = actions.ask else {
            item.unavailableReason = PaletteCopy.notAvailableYet
            return item
        }
        func submit(mode: ExecutionMode?, successMessage: String?) -> PaletteRun {
            { context in
                ask(raw, mode) { sent in
                    let message = sent ? successMessage : "Request wasn’t sent. Try again when this chat is ready."
                    context.finishAsk(sent, message)
                }
                return .stayOpen
            }
        }
        item.run = submit(mode: nil, successMessage: replying ? nil : PaletteCopy.toastNewTask(shown))
        if !replying, input.mode != .plan {
            item.alt = PaletteAlt(label: PaletteCopy.askInPlan,
                                  run: submit(mode: .plan, successMessage: PaletteCopy.toastNewTaskInPlan(shown)))
        }
        return item
    }
}
