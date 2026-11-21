//
//  ComposerModel.swift
//  AIAgentUI
//
//  Redesign T02 (Surface 02 · 1b refined). The composer's state rules as plain
//  values so they can be tested: which menu is open, what it lists, the field's
//  placeholder and the hint line. The view (`ComposerView`) runs the actions on
//  the existing app state; nothing here talks to the backend.
//

import Foundation

// MARK: - Copy (Composer.copy.md, verbatim where the deck has the string)

enum ComposerCopy {
    /// Session 1: pause after this step (`prompt.pause` / `prompt.continue`).
    static let continueTip = "Continue: go on from the next step"
    static let dontPauseTip = "Don't Pause: it goes on after this step"
    static let placeholderDirect = "Ask me anything…"
    static let placeholderPlan = "Describe the outcome. You approve a plan first…"
    static let placeholderTeacher = "Ask, and each step gets explained…"
    static let placeholderReply = "Reply, or tell it what to change…"
    static let subDirect = "Just do it"
    static let subPlan = "Clarify, propose a plan, then apply"
    static let subTeacher = "Explains as it goes"
    static let fromNextMessage = " · from your next message"
    static let voiceCancelled = "Voice input cancelled"
    static let addFileOrFolder = "Add File or Folder…"
    static let chooseInFinder = "Choose in Finder"
    static let useClipboard = "Use Clipboard"
    static let repeatLastTask = "Repeat Last Task"
    static let openTerminalPanel = "Open Terminal Panel"
    static let liveCommandsAndHistory = "Live commands and history"
    static let terminalPanelOpened = "Terminal panel opened"
    static let newNoteFromReply = "New Note from Reply"
    static let savesLastAnswer = "Saves the last answer to Notes"
    static let savedToNotes = "Saved to Notes"
    static let directSub = "Direct: just do it"
    static let planSub = "Plan: propose, then apply"
    static let teachSub = "Teacher: explains as it goes"
    static let deepOff = "Turn Deep Think off"
    static let deepOn = "Deep Think on until you turn it off"
    static let seeAttached = "See attached"
    static let editingBanner = "Editing your last message · sends as a new run"
    static let hintIdle = "Hold fn to talk · / Commands · @ Files"
    static let hintSend = "⏎ Send · ⇧⏎ Newline"
    static let hintStop = "⌘. Stop"
    static let hintApproveAbove = "Approve or deny above"
    static let hintSendShort = "⏎ Send"
    static let hintEditLast = "↑ Edit last message · / Commands · @ Files"
    static let hintMenu = "↑↓ Choose · ⏎ Insert · Esc Close"
    static let hintTalking = "Listening · release to stop · Esc cancels"
    /// Released: the words heard stay while the last of them are recognized.
    static let hintFinishing = "Finishing… · Esc cancels"
    static let menuFiles = "Files and Folders"
    static let menuQuickActions = "Quick Actions"
    static let menuCommands = "Commands"
    static let menuMode = "Mode"
    static let menuModeBusy = "Mode · for your next message"
    static let noMatches = "No matches. Keep typing, or press Esc."
    static let sendTip = "Send ⏎"
    static let backgroundTip = "Run in Background ⌘⌥⏎"
    static let backgroundSent = "Sent to the background. It reports in the Inbox."
    static let skillModeTip = "Skills for this chat: Code, Research or Assistant"
    static let stopTip = "Stop ⌘."
    static let quickActionsTip = "Quick Actions"
    static let deepThinkTip = "Deep Think ⌘⇧D · stays on until you turn it off"
    static let micTip = "Hold to talk · or hold fn"
    static let deepThink = "Deep Think"
    static let remove = "Remove"

    // Corrections while it runs (`prompt.steer`, deck copy).
    static let placeholderSteer = "Add a correction…"
    static let hintSteer = "⌘. Stop · ⏎ Sends a correction"
    static let hintWaitingSteer = "Approve or deny above, or type what to change"
    static let correctionSent = "Correction sent · applies from the next step"
    static let correctionSentWaiting = "Sent · the agent will revise before asking again"
    static let sendCorrectionTip = "Send correction ⏎"
    // Not in the copy deck: ⌥⏎ and ⌘. with a note (owner directive), and the honest failures.
    static let hintSteerRight = "⌥⏎ After this answer · ⇧⏎ Newline"
    static let correctionQueued = "Correction queued · applies after this answer"
    static let correctionInterrupt = "Correction sent · the current step stops first"
    static let correctionAfterCard = "Correction sent · applies after you answer above"
    static let correctionNotSent = "Correction not sent. It's back in the field."

    // Not in the copy deck. A backend without `prompt.steer` can't take corrections while it
    // runs, so the field says so instead of pretending.
    static let correctionsUnavailable = "Corrections while it runs aren't available yet"
    static let notAvailableYet = "Not available yet"
    static let clipboardEmpty = "Clipboard has no text"
    static let noLastTask = "No earlier task in this session"
    static let noReplyYet = "No reply to save yet"

    static func modeTip(_ mode: ExecutionMode) -> String {
        "\(ComposerModeStyle.label(mode)) · \(ComposerModeStyle.sub(mode)) · ⌘1 ⌘2 ⌘3"
    }

    static func timer(_ seconds: TimeInterval) -> String {
        "0:" + String(format: "%02d", Int(max(0, seconds)))
    }

    /// How long ago the last task was sent, in the deck's short form ("2 h ago",
    /// Composer.copy.md:33): "just now", "N min ago", "N h ago", "N d ago".
    static func age(of date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }
        return "\(hours / 24) d ago"
    }
}

// MARK: - Mode presentation (Composer.logic.md static MODES)

enum ComposerModeStyle {
    static func label(_ mode: ExecutionMode) -> String {
        switch mode {
        case .direct: return "Direct"
        case .plan: return "Plan"
        case .teacher: return "Teacher"
        }
    }

    static func sub(_ mode: ExecutionMode) -> String {
        switch mode {
        case .direct: return ComposerCopy.subDirect
        case .plan: return ComposerCopy.subPlan
        case .teacher: return ComposerCopy.subTeacher
        }
    }

    static func placeholder(_ mode: ExecutionMode) -> String {
        switch mode {
        case .direct: return ComposerCopy.placeholderDirect
        case .plan: return ComposerCopy.placeholderPlan
        case .teacher: return ComposerCopy.placeholderTeacher
        }
    }

    static func icon(_ mode: ExecutionMode) -> IconKey {
        switch mode {
        case .direct: return .bolt
        case .plan: return .list
        case .teacher: return .book
        }
    }

    static func key(_ mode: ExecutionMode) -> String {
        switch mode {
        case .direct: return "⌘1"
        case .plan: return "⌘2"
        case .teacher: return "⌘3"
        }
    }

    /// The mode's tone: Direct blue, Plan purple, Teacher green (repo ModePicker).
    static func tone(_ mode: ExecutionMode) -> ComposerTone {
        switch mode {
        case .direct: return .accent
        case .plan: return .toolCall
        case .teacher: return .streaming
        }
    }
}

enum ComposerTone: Equatable, Sendable {
    case accent, toolCall, streaming, info, neutral
}

// MARK: - Agent state as the composer sees it

enum ComposerAgentState: Equatable, Sendable {
    /// Nothing running: Send sends a new prompt.
    case idle
    /// A plan (or question) is waiting for the owner's reply: Send sends the reply.
    case replying
    /// Working: Stop is shown; corrections aren't sent (BACKEND.md R7).
    case running
    /// Working and waiting on an approval card: Stop stays shown.
    case waiting

    var isBusy: Bool { self == .running || self == .waiting }

    static func derive(status: AgentStatus, hasPendingApproval: Bool, isSending: Bool) -> ComposerAgentState {
        if hasPendingApproval { return .waiting }
        if case .awaitingApproval = status { return .waiting }
        if case .planReady = status { return .replying }
        if status.isBusy || isSending { return .running }
        return .idle
    }
}

// MARK: - Menus

enum ComposerMenuKind: Equatable, Sendable {
    case plus, mode, slash(query: String), mention(query: String)
}

enum ComposerAction: Equatable, Sendable {
    case setMode(ExecutionMode)
    case toggleDeepThink
    case chooseFiles
    case useClipboard
    case repeatLastTask
    case openTerminal
    case noteFromReply
    /// Session 7: store finished results (a running task) or start a fresh context (a chat).
    case compactNow
    /// No app path exists yet; listed so the menu matches the design, never runs.
    case unavailable
}

struct ComposerMenuItem: Identifiable, Equatable, Sendable {
    var id: String { title }
    let icon: IconKey
    let title: String
    let sub: String
    let kbd: String
    let tone: ComposerTone?
    let isMonospaced: Bool
    let action: ComposerAction

    var isEnabled: Bool { action != .unavailable }
}

/// What the menus need to know about the app right now.
struct ComposerContext: Equatable, Sendable {
    var mode: ExecutionMode = .direct
    var deepThink = false
    var agentState: ComposerAgentState = .idle
    /// The last thing the owner sent ("Repeat Last Task", ↑ edit).
    var lastMessage: String?
    var lastMessageAge: String?
    /// First line of the clipboard text, if any.
    var clipboardPreview: String?
    var hasReplyToSave = false
    /// Session 7: the backend takes `context.compact`.
    var canCompact = false
}

enum ComposerMenus {
    /// The selectable row for pointer or keyboard input. Empty and all-disabled search
    /// results have no selection. Arrow keys cycle only through actions that can run.
    static func selectedIndex(in items: [ComposerMenuItem], preferred: Int,
                              movingBy offset: Int = 0) -> Int? {
        let enabled = items.indices.filter { items[$0].isEnabled }
        guard !enabled.isEmpty else { return nil }
        let position = enabled.firstIndex(of: preferred) ?? 0
        return enabled[(position + offset + enabled.count) % enabled.count]
    }

    /// Which typed menu the text opens (`/` at the start, `@` after a space).
    static func typedMenu(for text: String) -> ComposerMenuKind? {
        if text.hasPrefix("/"), !text.contains(where: \.isWhitespace) {
            return .slash(query: String(text.dropFirst()))
        }
        guard let at = text.lastIndex(of: "@") else { return nil }
        let before = text[..<at]
        guard before.isEmpty || before.last?.isWhitespace == true else { return nil }
        let query = text[text.index(after: at)...]
        guard !query.contains(where: \.isWhitespace) else { return nil }
        return .mention(query: String(query))
    }

    static func title(for kind: ComposerMenuKind, busy: Bool) -> String {
        switch kind {
        case .slash: return ComposerCopy.menuCommands
        case .mention: return ComposerCopy.menuFiles
        case .plus: return ComposerCopy.menuQuickActions
        case .mode: return busy ? ComposerCopy.menuModeBusy : ComposerCopy.menuMode
        }
    }

    static func query(for kind: ComposerMenuKind) -> String {
        switch kind {
        case .slash(let q): return "/" + q
        case .mention(let q): return "@" + q
        case .plus, .mode: return ""
        }
    }

    static func items(for kind: ComposerMenuKind, context: ComposerContext) -> [ComposerMenuItem] {
        switch kind {
        case .plus:
            return quickActions(context)
        case .mode:
            return ExecutionMode.allCases.map { mode in
                ComposerMenuItem(
                    icon: ComposerModeStyle.icon(mode), title: ComposerModeStyle.label(mode),
                    sub: ComposerModeStyle.sub(mode) + (context.agentState.isBusy ? ComposerCopy.fromNextMessage : ""),
                    kbd: ComposerModeStyle.key(mode), tone: ComposerModeStyle.tone(mode),
                    isMonospaced: false, action: .setMode(mode))
            }
        case .slash(let query):
            let q = query.lowercased()
            return commands(context).filter { $0.title.dropFirst().lowercased().hasPrefix(q) }
        case .mention:
            // STUB(T02): no file index to suggest from (folders.list — BACKEND.md R10).
            // `@` offers the real Finder picker instead of a made-up list of files.
            return [ComposerMenuItem(
                icon: .folder, title: ComposerCopy.addFileOrFolder, sub: ComposerCopy.chooseInFinder,
                kbd: "⌘O", tone: .accent, isMonospaced: false, action: .chooseFiles)]
        }
    }

    private static func quickActions(_ c: ComposerContext) -> [ComposerMenuItem] {
        [
            ComposerMenuItem(icon: .paperclip, title: ComposerCopy.addFileOrFolder, sub: ComposerCopy.chooseInFinder,
                             kbd: "⌘O", tone: nil, isMonospaced: false, action: .chooseFiles),
            // "Attach Finder Selection" and "Read My Screen" (Composer deck) are left out, as in
            // the palette (T03): the app has no Finder-selection source (reading it would need
            // AppleScript automation) and screen reading is the agent's own `read_screen` tool,
            // which the owner can ask for in words. No backend item would add them (T13).
            ComposerMenuItem(icon: .clipboard, title: ComposerCopy.useClipboard,
                             sub: c.clipboardPreview ?? ComposerCopy.clipboardEmpty,
                             kbd: "⌘⇧V", tone: nil, isMonospaced: false,
                             action: c.clipboardPreview == nil ? .unavailable : .useClipboard),
            ComposerMenuItem(icon: .repeat, title: ComposerCopy.repeatLastTask,
                             sub: lastTaskSub(c), kbd: "⌘R", tone: nil, isMonospaced: false,
                             action: c.lastMessage == nil ? .unavailable : .repeatLastTask),
            ComposerMenuItem(icon: .terminal, title: ComposerCopy.openTerminalPanel, sub: ComposerCopy.liveCommandsAndHistory,
                             kbd: "⌘J", tone: nil, isMonospaced: false, action: .openTerminal),
            ComposerMenuItem(icon: .note, title: ComposerCopy.newNoteFromReply,
                             sub: c.hasReplyToSave ? ComposerCopy.savesLastAnswer : ComposerCopy.noReplyYet,
                             kbd: "⌘⇧N", tone: nil, isMonospaced: false,
                             action: c.hasReplyToSave ? .noteFromReply : .unavailable),
        ]
    }

    private static func commands(_ c: ComposerContext) -> [ComposerMenuItem] {
        [
            ComposerMenuItem(icon: .bolt, title: "/direct", sub: ComposerCopy.directSub, kbd: "⌘1",
                             tone: .accent, isMonospaced: true, action: .setMode(.direct)),
            ComposerMenuItem(icon: .list, title: "/plan", sub: ComposerCopy.planSub, kbd: "⌘2",
                             tone: .toolCall, isMonospaced: true, action: .setMode(.plan)),
            ComposerMenuItem(icon: .book, title: "/teach", sub: ComposerCopy.teachSub, kbd: "⌘3",
                             tone: .streaming, isMonospaced: true, action: .setMode(.teacher)),
            ComposerMenuItem(icon: .brain, title: "/deep", sub: c.deepThink ? ComposerCopy.deepOff : ComposerCopy.deepOn,
                             kbd: "⌘⇧D", tone: .info, isMonospaced: true, action: .toggleDeepThink),
            ComposerMenuItem(icon: .clipboard, title: "/clipboard", sub: ComposerCopy.useClipboard, kbd: "⌘⇧V",
                             tone: nil, isMonospaced: true,
                             action: c.clipboardPreview == nil ? .unavailable : .useClipboard),
            ComposerMenuItem(icon: .repeat, title: "/repeat", sub: ComposerCopy.repeatLastTask, kbd: "⌘R",
                             tone: nil, isMonospaced: true,
                             action: c.lastMessage == nil ? .unavailable : .repeatLastTask),
            ComposerMenuItem(icon: .terminal, title: "/terminal", sub: ComposerCopy.openTerminalPanel, kbd: "⌘J",
                             tone: nil, isMonospaced: true, action: .openTerminal),
            ComposerMenuItem(icon: .note, title: "/note", sub: ComposerCopy.newNoteFromReply, kbd: "⌘⇧N",
                             tone: nil, isMonospaced: true,
                             action: c.hasReplyToSave ? .noteFromReply : .unavailable),
            ComposerMenuItem(icon: .summary, title: "/compact",
                             sub: c.canCompact
                                ? (c.agentState.isBusy ? ContextCompactionCopy.runningSub
                                                       : ContextCompactionCopy.chatSub)
                                : ContextCompactionCopy.slashSub,
                             kbd: "", tone: nil, isMonospaced: true,
                             action: c.canCompact ? .compactNow : .unavailable),
        ]
    }

    private static func lastTaskSub(_ c: ComposerContext) -> String {
        guard let last = c.lastMessage else { return ComposerCopy.noLastTask }
        let line = TimelineFormat.display(last, limit: 40)
        if let age = c.lastMessageAge { return line + " · " + age }
        return line
    }

    /// Text after picking `item` from a typed menu: a `/command` is cleared, an
    /// `@query` is removed (the picker attaches the file, the text doesn't name it).
    static func textAfterPicking(from kind: ComposerMenuKind, text: String) -> String {
        switch kind {
        case .slash: return ""
        case .mention:
            guard let at = text.lastIndex(of: "@") else { return text }
            let kept = String(text[..<at])
            return kept.trimmingCharacters(in: .whitespaces).isEmpty ? "" : kept
        case .plus, .mode: return text
        }
    }
}

// MARK: - Field copy

struct ComposerHints: Equatable, Sendable {
    let left: String
    let right: String
}

/// How a correction went (`ComposerActions.steer`).
enum ComposerSteerResult: Equatable, Sendable {
    case sent
    /// Sent while an approval waited: the card was denied, the agent revises first.
    case revising
    /// Sent while an approval waited that couldn't be answered here: it lands after it.
    case afterCard
    case notSent
}

enum ComposerSteerAction: Equatable, Sendable {
    case none, stop
    case steer(SteerHow)
}

/// What a key does while a task runs (owner directive: the field stays editable).
/// ⏎ steers at the next step, ⌥⏎ queues for after this answer, ⌘. with a note interrupts
/// the step (with an empty field, or a backend that can't steer, it stops).
enum ComposerSteering {
    static func action(for key: ComposerKey, busy: Bool, canSteer: Bool, hasDraft: Bool) -> ComposerSteerAction {
        guard busy else { return .none }
        let steering = canSteer && hasDraft
        switch key {
        case .commandPeriod: return steering ? .steer(.interrupt) : .stop
        case .submit: return steering ? .steer(.nextStep) : .none
        case .optionSubmit: return steering ? .steer(.queue) : .none
        default: return .none
        }
    }

    /// Run in Background (⌘⌥⏎, Session 2) takes the draft as a new task, so only from an idle
    /// composer: while a task runs the field holds a correction.
    static func canSendToBackground(busy: Bool, editable: Bool, hasDraft: Bool) -> Bool {
        !busy && editable && hasDraft
    }
}

enum ComposerText {
    /// The hint while the running task waits after a step.
    /// While it waits: how to go on; while it's about to pause: how to take that back.
    static func pausedHint(_ label: String) -> String {
        label + (label == ChatPause.Copy.pausing ? " · \(RunCardActions.pauseShortcut) keeps it going"
                                                 : " · \(RunCardActions.pauseShortcut) to go on")
    }

    /// The composer's play button: Don't Pause while it's about to, Continue once it waits.
    static func pauseButtonTip(_ label: String) -> String {
        (label == ChatPause.Copy.pausing ? ComposerCopy.dontPauseTip : ComposerCopy.continueTip)
            + " (\(RunCardActions.pauseShortcut))"
    }

    static func placeholder(state: ComposerAgentState, mode: ExecutionMode, canSteer: Bool = false) -> String {
        switch state {
        case .running: return canSteer ? ComposerCopy.placeholderSteer : ComposerCopy.correctionsUnavailable
        case .waiting: return canSteer ? ComposerCopy.placeholderReply : ComposerCopy.correctionsUnavailable
        case .replying: return ComposerCopy.placeholderReply
        case .idle: return ComposerModeStyle.placeholder(mode)
        }
    }

    static func hints(
        state: ComposerAgentState, text: String, isFocused: Bool, hasLastMessage: Bool,
        menu: ComposerMenuKind?, isTalking: Bool, canSteer: Bool = false
    ) -> ComposerHints {
        var left = ComposerCopy.hintIdle
        var right = ComposerCopy.hintSend
        switch state {
        case .running:
            // Without `prompt.steer` the deck's "⏎ Sends a correction" half is dropped.
            left = canSteer ? ComposerCopy.hintSteer : ComposerCopy.hintStop
            right = canSteer ? ComposerCopy.hintSteerRight : ""
        case .waiting:
            left = canSteer ? ComposerCopy.hintWaitingSteer : ComposerCopy.hintApproveAbove
            right = canSteer ? ComposerCopy.hintSendShort : ComposerCopy.hintStop
        case .replying:
            right = ComposerCopy.hintSendShort
        case .idle:
            break
        }
        if !state.isBusy, text.isEmpty, isFocused, hasLastMessage { left = ComposerCopy.hintEditLast }
        if menu != nil {
            left = ComposerCopy.hintMenu
            right = ""
        }
        if isTalking {
            left = ComposerCopy.hintTalking
            right = ""
        }
        return ComposerHints(left: left, right: right)
    }

    /// The banner after a correction was sent.
    static func correctionFlash(_ result: ComposerSteerResult, how: SteerHow) -> String {
        switch result {
        case .revising: return ComposerCopy.correctionSentWaiting
        case .afterCard: return ComposerCopy.correctionAfterCard
        case .notSent: return ComposerCopy.correctionNotSent
        case .sent:
            switch how {
            case .nextStep: return ComposerCopy.correctionSent
            case .queue: return ComposerCopy.correctionQueued
            case .interrupt: return ComposerCopy.correctionInterrupt
            }
        }
    }

    /// The prompt to send: the text, or "See attached" when only files are attached.
    static func outgoingPrompt(text: String, attachmentCount: Int) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return text }
        return attachmentCount > 0 ? ComposerCopy.seeAttached : nil
    }

    /// Spoken words join the field: one space, first letter capitalised.
    static func appendingSpeech(_ words: String, to text: String) -> String {
        let spoken = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return text }
        let capitalised = spoken.prefix(1).uppercased() + spoken.dropFirst()
        guard !text.isEmpty else { return capitalised }
        var base = text
        while base.last?.isWhitespace == true { base.removeLast() }
        return base + " " + capitalised
    }
}
