//
//  TimelineModel.swift
//  AIAgentUI
//
//  Redesign T02 (Surface 01 · 2a Live log). Maps the app's EXISTING live state
//  (`ChatState` rows, the current `ToolCall`, `AgentStatus`) onto timeline rows.
//  Nothing here is invented: a node exists only for something this session saw
//  happen, and durations are measured locally from when the app saw each change.
//
//  The backend has no step events yet (BACKEND.md R7), so:
//  - there is no "Step 3 of 6" total (no total exists);
//  - tool calls are recorded as the app sees them (`TimelineRunRecorder`), so a
//    reloaded session shows its text but not its earlier tool calls;
//  - corrections while running are not sent, so no "You" node is ever built.
//

import Foundation

// MARK: - Copy (TimelinePanelv2.copy.md, verbatim where the deck has the string)

enum TimelineCopy {
    static let newSession = "New Session"
    static let ready = "Ready"
    static let thinking = "Thinking"
    static let thinkingDeeply = "Thinking deeply"
    static let thinkingInterrupted = "Thinking interrupted"
    static let writing = "Writing"
    static let waitingForYou = "Waiting for you"
    static let waitingForApproval = "Waiting for your approval"
    static let done = "Done"
    static let disconnected = "Disconnected"
    static let stoppedByYou = "Stopped by you"
    static let stoppedCancelled = "Stopped by you · cancelled"
    static let stoppedNothingChanged =
        "The current step was cancelled before it finished, and nothing on disk changed."
    static let connectionLost = "Connection lost"
    static let reconnectAndRetry = "Reconnect and Retry"
    static let showLog = "Show Log"
    static let jumpToLive = "Jump to Live"
    static let oneActionWaiting = "1 action waiting for you"
    static let noContext = "No context"
    static let nothingAttached = "Nothing attached. The agent can only see what you add or grant."
    static let addFileOrFolder = "Add File or Folder…"
    static let mode = "Mode"
    static let context = "Context"
    static let connection = "Connection"
    static let agentHost = "Agent host"
    static let model = "Model"
    static let thinkingRow = "Thinking"
    static let standard = "Standard"
    static let deepThink = "Deep Think"
    static let modeShortcuts = "⌘1 ⌘2 ⌘3"
    static let localSocket = "local socket"
    static let connected = "Connected"
    /// ⌘K opens the command palette (T13), so the More button's tooltip names no key.
    static let more = "More"
    /// "Review Plan" on a proposed plan (opens the T04 plan review window).
    static let reviewPlan = "Review Plan"
    static let reviewPlanHelp = "Open the plan in its own window. Nothing is applied until you approve it."
    static let justNow = "Just now"
    static let editedJustNow = "Edited · just now"
    static let welcomeSubtitle = "Ask in plain words. Anything risky stops and asks you first."
    static let everyAction = "Every action, tool and setting"
    static let paletteKey = "⌘K"
    static let goodMorning = "Good morning"
    static let goodAfternoon = "Good afternoon"
    static let goodEvening = "Good evening"
    static let after = "after "
    static let attachment = " attachment"
    static let attachments = " attachments"
    static let failed = "failed"
    static let stopped = "stopped"

    // Not in the copy deck: the deck's strings describe a scripted demo. These say
    // only what the app knows (Deviations in handoff/status/T02.md).
    static let failedLabel = "Failed"
    static let runAgain = "Run Again"
    static let error = "Error"
    static let stopping = "Stopping"

    static func thoughtFor(_ seconds: TimeInterval, deep: Bool) -> String {
        (deep ? "Thought deeply for " : "Thought for ") + TimelineFormat.seconds(seconds)
    }

    static func finishedIn(_ seconds: TimeInterval) -> String {
        "Finished in " + TimelineFormat.seconds(seconds)
    }

    static func greeting(hour: Int) -> String {
        hour < 12 ? goodMorning : hour < 18 ? goodAfternoon : goodEvening
    }
}

// MARK: - Formatting

enum TimelineFormat {
    /// `fmt` in the logic: one decimal and "s" ("1.6s").
    static func seconds(_ value: TimeInterval) -> String {
        String(format: "%.1fs", max(0, value))
    }

    /// `fmtW` in the logic: "m:ss" ("0:06").
    static func minutes(_ value: TimeInterval) -> String {
        let total = Int(max(0, value))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    /// Model / tool text shown in the timeline: invisible and bidi characters are
    /// drawn as escapes (same rule as approval cards), newlines collapse, long text cuts.
    static func display(_ text: String, limit: Int = 80) -> String {
        let flat = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let visible = ApprovalDisplayText.visible(flat)
        guard visible.count > limit else { return visible }
        return String(visible.prefix(max(0, limit - 1))) + "…"
    }

    /// One readable line from a tool's Markdown result for a step's subtitle. A title line
    /// (`**Web Browse**`, `# …`) is skipped and Markdown marks are dropped; a failure shows its
    /// `Caution:` / `Error:` line, else all of its text so the reason isn't cut off.
    static func resultLine(_ text: String?, failed: Bool) -> String {
        let lines = (text ?? "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let body = lines.filter { !isTitleLine($0) }.map(plainText)
        if failed {
            if let reason = body.first(where: { $0.hasPrefix("Caution:") || $0.hasPrefix("Error:") }) {
                return reason
            }
            return body.joined(separator: " ")
        }
        return body.first ?? lines.first.map(plainText) ?? ""
    }

    private static func isTitleLine(_ line: String) -> Bool {
        if line.hasPrefix("#") { return true }
        guard line.count > 4, line.hasPrefix("**"), line.hasSuffix("**") else { return false }
        return !line.dropFirst(2).dropLast(2).contains("**")
    }

    /// Markdown to plain text: a link keeps its label; heading, bold and code marks go.
    private static func plainText(_ line: String) -> String {
        var text = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Multi-line output (a tool result): escapes kept, line and size caps applied.
    static func block(_ text: String, maxLines: Int = 12, maxChars: Int = 1_200) -> String {
        let capped = text.count > maxChars ? String(text.prefix(maxChars)) + "…" : text
        let lines = capped.split(separator: "\n", omittingEmptySubsequences: false)
        let kept = lines.prefix(maxLines).map { ApprovalDisplayText.visible(String($0)) }
        let suffix = lines.count > maxLines ? "\n…" : ""
        return kept.joined(separator: "\n") + suffix
    }

    /// The user bubble's time: "Just now" within a minute, "Today 9:41" today, else a date.
    static func messageTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if now.timeIntervalSince(date) < 60 { return TimelineCopy.justNow }
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today " + time }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Tones (resolved to Theme colors in the views)

enum TimelineTone: Equatable, Sendable {
    case idle, thinking, tool, streaming, waiting, ok, error, accent
}

// MARK: - Tool presentation

/// How one existing `ToolCall` reads as a step. Built only from the tool name and
/// its validated arguments; nothing is guessed about results.
struct ToolStepPresentation: Equatable, Sendable {
    let icon: IconKey
    let verb: String           // finished: "Searched files"
    let runningVerb: String    // running: "Searching files"
    let headerLabel: String    // header status while running: "Running command"
    let target: String
    let isMonospacedTarget: Bool

    static func describe(_ call: ToolCall) -> ToolStepPresentation {
        let action = call.stringArgument("action") ?? ""
        let name = call.name
        func make(_ icon: IconKey, _ verb: String, _ running: String, _ header: String,
                  _ target: String?, mono: Bool = false) -> ToolStepPresentation {
            ToolStepPresentation(
                icon: icon, verb: verb, runningVerb: running, headerLabel: header,
                target: TimelineFormat.display(target ?? ""), isMonospacedTarget: mono)
        }
        let path = call.stringArgument("path").map { TimelineFormat.shortPath($0) }

        switch name {
        case "files":
            switch action {
            case "find":
                return make(.search, "Searched files", "Searching files", "Searching files",
                            call.stringArgument("query") ?? call.stringArgument("folder_hint") ?? path)
            case "read":
                return make(.file, "Read", "Reading", "Reading files", path)
            case "info":
                return make(.info, "Checked", "Checking", "Checking files", path)
            case "create_folder":
                return make(.folderPlus, "Created folder", "Creating folder", "Creating folder", path)
            case "rename":
                return make(.pencil, "Renamed", "Renaming", "Renaming files", path)
            case "copy":
                return make(.copy, "Copied", "Copying", "Copying files", path)
            case "propose":
                return make(.list, "Planned changes", "Planning changes", "Planning changes", path)
            case "apply":
                return make(.move, "Applied changes", "Applying changes", "Moving files", path)
            case "undo":
                return make(.undo, "Undid changes", "Undoing changes", "Undoing changes", path)
            default:
                return make(.folder, "Used files", "Using files", "Working with files", path)
            }
        case "shell":
            switch action {
            case "jobs": return make(.terminal, "Listed jobs", "Listing jobs", "Running command", nil)
            case "stop": return make(.terminal, "Stopped job", "Stopping job", "Running command",
                                     call.stringArgument("job_id"), mono: true)
            default:
                return make(.terminal, "Ran", "Running", "Running command",
                            call.stringArgument("command"), mono: true)
            }
        case "browse_web":
            if let query = call.stringArgument("search_query") {
                return make(.globe, "Searched the web", "Searching the web", "Searching the web", query)
            }
            return make(.globe, "Read", "Reading", "Reading the web",
                        call.stringArgument("url") ?? call.firstStringInArray("urls"), mono: true)
        case "read_screen":
            return make(.screen, "Read the screen", "Reading the screen", "Reading the screen", nil)
        case "computer_use":
            return make(.pointer, "Used the computer", "Using the computer", "Using the computer",
                        call.stringArgument("task"))
        case "grant_folder_access":
            return make(.folderPlus, "Asked for folder access", "Asking for folder access",
                        "Asking for folder access", call.stringArgument("reason"))
        case "request_permission":
            return make(.shield, "Asked to use", "Asking to use", "Asking permission",
                        call.stringArgument("tool"))
        case "apply_ops":
            return make(.move, "Applied changes", "Applying changes", "Moving files", nil)
        case "search_past_chats":  // Projects (Session 4): past chats in this chat's own scope
            return make(.search, "Searched past chats", "Searching past chats", "Searching past chats",
                        call.stringArgument("query"))
        case "delegate":  // Session 3's Lead + workers: a child agent on the Run Board
            return make(.spark, "Started agent", "Starting agent", "Starting an agent", call.stringArgument("task"))
        case "collect":
            let count: Int = { if case .array(let ids)? = call.arguments["ids"] { return ids.count }; return 0 }()
            return make(.list, "Collected", "Waiting for", "Waiting for agents",
                        count == 1 ? "1 agent" : "\(count) agents")
        case "stop_agent":  // the lead stops one of its agents (its reason stays in the audit)
            return make(.stop, "Stopped agent", "Stopping agent", "Stopping an agent", nil)
        case "agent_status":
            return make(.list, "Checked agents", "Checking agents", "Checking agents", nil)
        case "manage_notes", "take_note", "update_note", "delete_note", "format_note",
             "merge_notes", "reorder_notes", "generate_quiz", "summarize_note":
            return make(.note, "Updated notes", "Updating notes", "Updating notes",
                        call.stringArgument("title"))
        default:
            let readable = name.replacingOccurrences(of: "_", with: " ")
            return make(.cpu, "Used", "Using", "Using a tool", readable)
        }
    }
}

extension TimelineFormat {
    /// "/Users/mo/Downloads/x.pdf" → "~/Downloads/x.pdf".
    static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}

extension ToolCall {
    func stringArgument(_ key: String) -> String? {
        if case .string(let value)? = arguments[key], !value.isEmpty { return value }
        return nil
    }

    func firstStringInArray(_ key: String) -> String? {
        guard case .array(let items)? = arguments[key] else { return nil }
        for item in items { if case .string(let s) = item, !s.isEmpty { return s } }
        return nil
    }
}

// MARK: - Run records (what this session saw)

enum TimelineRunOutcome: Equatable, Sendable {
    case finished
    case stoppedByYou
    case failed(message: String, connectionLost: Bool)
}

struct RecordedToolCall: Equatable, Sendable {
    var call: ToolCall
    var firstSeenAt: Date
    var endedAt: Date?
}

struct TimelineRunRecord: Equatable, Sendable {
    var startedAt: Date
    var mode: ExecutionMode
    var deepThink: Bool
    var attachmentCount: Int
    var edited: Bool = false
    var thinkingStartedAt: Date?
    var thinkingEndedAt: Date?
    var usage: ResultUsage?
    var thoughtSummary = ""
    var thoughtSummaryIsRunning = false
    var tools: [RecordedToolCall] = []
    var approvalID: String?
    var approvalSeenAt: Date?
    var stopRequested = false
    var endedAt: Date?
    var outcome: TimelineRunOutcome?
    /// Corrections the owner sent while it ran (`prompt.steer`), oldest first.
    var corrections: [TimelineCorrection] = []
    /// When it paused after a step and went on again (`prompt.pause`), oldest first.
    var pauseNotes: [TimelinePauseNote] = []
    /// When it stored finished results to keep its context light (`context.compacted`).
    var contextNotes: [TimelineContextNote] = []

    var hasCompletedTool: Bool { tools.contains { $0.call.status.isComplete } }
}

/// The run paused after a step ("Paused after step 2") or went on ("Continued").
struct TimelinePauseNote: Equatable, Sendable {
    let text: String
    let at: Date
    let paused: Bool
}

/// The run stored finished tool results to keep its context light; it can read them back.
struct TimelineContextNote: Equatable, Sendable {
    let text: String
    let at: Date
    /// False when the owner asked and nothing was stored (the note says why).
    var stored = true
}

/// What the recorder looks at, once per change of the live state.
struct TimelineLiveSnapshot: Equatable, Sendable {
    /// The assistant row being streamed now, if any.
    var streamingRowID: UUID?
    var status: AgentStatus
    var toolCall: ToolCall?
    var pendingApprovalID: String?
    var isCancellationInFlight: Bool
    var isConnected: Bool
    var mode: ExecutionMode
    var deepThink: Bool
    var attachmentCount: Int
    var usage: ResultUsage? = nil
    /// Every call of the streaming row, one identity per call (its lane board). Parallel
    /// calls interleave their updates, so `toolCall` alone changes identity on each one.
    var toolCalls: [ToolCall] = []
}

/// Records each run as this session sees it, keyed by the run's assistant row id.
/// Pure state machine: `observe` is called with each new snapshot and a clock.
struct TimelineRunLedger: Equatable, Sendable {
    private(set) var records: [UUID: TimelineRunRecord] = [:]
    /// The row of the run that is live now (started, not ended).
    private(set) var liveRowID: UUID?
    private var pendingEdited = false

    mutating func noteNextRunIsEdit() { pendingEdited = true }

    mutating func noteStopRequested() {
        guard let id = liveRowID else { return }
        records[id]?.stopRequested = true
    }

    /// A pause or continue of the live run (else of the newest run this session saw).
    mutating func notePause(_ note: TimelinePauseNote) {
        let target = liveRowID ?? records.max { $0.value.startedAt < $1.value.startedAt }?.key
        guard let target, var record = records[target] else { return }
        record.pauseNotes = Array((record.pauseNotes + [note]).suffix(20))
        records[target] = record
    }

    /// A compaction of the live run (else of the newest run this session saw).
    mutating func noteContext(_ note: TimelineContextNote) {
        let target = liveRowID ?? records.max { $0.value.startedAt < $1.value.startedAt }?.key
        guard let target, var record = records[target] else { return }
        record.contextNotes = Array((record.contextNotes + [note]).suffix(20))
        records[target] = record
    }

    /// A correction sent to the live run (else to the newest run this session saw).
    mutating func noteCorrection(_ correction: TimelineCorrection) {
        let target = liveRowID ?? records.max { $0.value.startedAt < $1.value.startedAt }?.key
        guard let target, var record = records[target] else { return }
        record.corrections = Array((record.corrections + [correction]).suffix(50))
        records[target] = record
    }

    /// Updates the correction `id` wherever it is (statuses arrive after its run ended too).
    mutating func updateCorrection(_ id: String, _ change: (inout TimelineCorrection) -> Void) {
        for (rowID, var record) in records {
            guard let index = record.corrections.firstIndex(where: { $0.id == id }) else { continue }
            change(&record.corrections[index])
            records[rowID] = record
            return
        }
    }

    mutating func appendThoughtSummary(rowID: UUID, delta: String, done: Bool = false) {
        guard rowID == liveRowID, var record = records[rowID], record.endedAt == nil else { return }
        record.thoughtSummary = String((record.thoughtSummary + delta).suffix(16_000))
        record.thoughtSummaryIsRunning = !done
        records[rowID] = record
    }

    mutating func observe(_ live: TimelineLiveSnapshot, now: Date) {
        // A new streaming row starts a run.
        if let rowID = live.streamingRowID, records[rowID] == nil {
            if let previous = liveRowID, previous != rowID { end(previous, live: live, now: now) }
            records[rowID] = TimelineRunRecord(
                startedAt: now, mode: live.mode, deepThink: live.deepThink,
                attachmentCount: live.attachmentCount, edited: pendingEdited)
            pendingEdited = false
            liveRowID = rowID
        }
        guard let rowID = liveRowID, var record = records[rowID] else { return }

        if live.isCancellationInFlight { record.stopRequested = true }

        // Thinking: the first stretch of thinking / planning before anything else.
        let isThinking: Bool = {
            switch live.status {
            case .thinking, .planning: return true
            default: return false
            }
        }()
        if record.thinkingEndedAt == nil {
            if isThinking, record.thinkingStartedAt == nil, record.tools.isEmpty {
                record.thinkingStartedAt = now
            } else if !isThinking, record.thinkingStartedAt != nil {
                record.thinkingEndedAt = now
            }
        }

        // Tool calls: one entry per call the app was shown (approval cards are not steps).
        // The row's lane list holds every call; the single current call is the fallback.
        let calls = live.toolCalls.isEmpty ? (live.toolCall.map { [$0] } ?? []) : live.toolCalls
        for call in calls where !call.isApprovalRequest {
            if let index = record.tools.firstIndex(where: { $0.call.id == call.id }) {
                record.tools[index].call = call
                if call.status.isComplete, record.tools[index].endedAt == nil {
                    record.tools[index].endedAt = now
                }
            } else {
                if record.thinkingStartedAt != nil, record.thinkingEndedAt == nil {
                    record.thinkingEndedAt = now
                }
                record.tools.append(RecordedToolCall(
                    call: call, firstSeenAt: now, endedAt: call.status.isComplete ? now : nil))
            }
        }

        // Approval wait (display only: the host decides timeouts).
        if live.pendingApprovalID != record.approvalID {
            record.approvalID = live.pendingApprovalID
            record.approvalSeenAt = live.pendingApprovalID == nil ? nil : now
        }

        records[rowID] = record

        // The run ends when its row stops streaming.
        if live.streamingRowID != rowID { end(rowID, live: live, now: now) }
    }

    /// Parallel chats (Session 6): the live run's chat went off screen while it answers. Its
    /// run stays open (not ended) until its prompt ends; `resume` makes it live again.
    mutating func park(_ rowID: UUID) {
        if liveRowID == rowID { liveRowID = nil }
    }

    /// The chat of a parked run is on screen again: its run is the live one, unless it ended.
    mutating func resume(_ rowID: UUID) {
        guard let record = records[rowID], record.endedAt == nil else { return }
        liveRowID = rowID
    }

    /// A parked run's prompt ended off screen: it ends now, with that prompt's outcome.
    mutating func endParked(_ rowID: UUID, outcome: TimelineRunOutcome, usage: ResultUsage?, now: Date) {
        guard liveRowID != rowID, var record = records[rowID], record.endedAt == nil else { return }
        Self.close(&record, usage: usage, now: now)
        record.outcome = record.stopRequested ? .stoppedByYou : outcome
        records[rowID] = record
    }

    /// A pause or continue of one run (a chat answering off screen keeps its own notes).
    mutating func noteContext(_ note: TimelineContextNote, rowID: UUID) {
        guard var record = records[rowID] else { return }
        record.contextNotes = Array((record.contextNotes + [note]).suffix(20))
        records[rowID] = record
    }

    mutating func notePause(_ note: TimelinePauseNote, rowID: UUID) {
        guard var record = records[rowID] else { return }
        record.pauseNotes = Array((record.pauseNotes + [note]).suffix(20))
        records[rowID] = record
    }

    private static func close(_ record: inout TimelineRunRecord, usage: ResultUsage?, now: Date) {
        record.usage = usage
        record.endedAt = now
        record.thoughtSummaryIsRunning = false
        if record.thinkingStartedAt != nil, record.thinkingEndedAt == nil { record.thinkingEndedAt = now }
        record.approvalID = nil
        record.approvalSeenAt = nil
    }

    private mutating func end(_ rowID: UUID, live: TimelineLiveSnapshot, now: Date) {
        guard var record = records[rowID], record.endedAt == nil else { return }
        Self.close(&record, usage: live.usage, now: now)
        if record.stopRequested {
            record.outcome = .stoppedByYou
        } else if case .error(let message) = live.status {
            record.outcome = .failed(message: message, connectionLost: !live.isConnected)
        } else if !live.isConnected {
            record.outcome = .failed(message: "", connectionLost: true)
        } else {
            record.outcome = .finished
        }
        records[rowID] = record
        if liveRowID == rowID { liveRowID = nil }
    }

    func record(for rowID: UUID) -> TimelineRunRecord? { records[rowID] }
}

/// Observable home of the ledger for the live panel. One per panel.
@MainActor
final class TimelineRunRecorder: ObservableObject {
    @Published private(set) var ledger = TimelineRunLedger()
    private let clock: () -> Date
    private var pendingSummaries: [UUID: (text: String, done: Bool)] = [:]
    private var summaryFlushTask: Task<Void, Never>?

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    func noteCorrection(_ correction: TimelineCorrection) {
        ledger.noteCorrection(correction)
    }

    func notePause(_ note: TimelinePauseNote) {
        ledger.notePause(note)
    }

    func noteContext(_ note: TimelineContextNote) {
        ledger.noteContext(note)
    }

    /// A context note for one run: a chat answering off screen (Session 6, parallel chats).
    func noteContext(_ note: TimelineContextNote, rowID: UUID) {
        ledger.noteContext(note, rowID: rowID)
    }

    /// A pause note for one run: a chat answering off screen (Session 6, parallel chats).
    func notePause(_ note: TimelinePauseNote, rowID: UUID) {
        ledger.notePause(note, rowID: rowID)
    }

    /// Parallel chats (Session 6): the chat on screen goes off screen while it answers. Its run
    /// stays open, not ended, so its timeline is whole when the owner comes back.
    func park(_ rowID: UUID?) {
        guard let rowID else { return }
        flushThoughtSummaries()
        var next = ledger
        next.park(rowID)
        if next != ledger { ledger = next }
    }

    /// The chat of a parked run is on screen again.
    func resume(_ rowID: UUID?) {
        guard let rowID else { return }
        var next = ledger
        next.resume(rowID)
        if next != ledger { ledger = next }
    }

    /// A parked run's prompt ended off screen.
    func endParked(_ rowID: UUID?, outcome: TimelineRunOutcome, usage: ResultUsage?) {
        guard let rowID else { return }
        var next = ledger
        next.endParked(rowID, outcome: outcome, usage: usage, now: clock())
        if next != ledger { ledger = next }
    }

    func updateCorrection(_ id: String, _ change: (inout TimelineCorrection) -> Void) {
        var next = ledger
        next.updateCorrection(id, change)
        if next != ledger { ledger = next }
    }

    func observe(_ live: TimelineLiveSnapshot) {
        flushThoughtSummaries()
        var next = ledger
        next.observe(live, now: clock())
        if next != ledger { ledger = next }
    }

    /// Coalesce bursts into one display frame; summaries never enter MessageRowModel.
    func recordThoughtSummary(rowID: UUID, delta: String, done: Bool) {
        guard ledger.liveRowID == rowID, ledger.record(for: rowID)?.endedAt == nil else { return }
        var pending = pendingSummaries[rowID] ?? (text: "", done: false)
        pending.text = String((pending.text + delta).suffix(16_000))
        pending.done = done
        pendingSummaries[rowID] = pending
        if done || ledger.record(for: rowID)?.thoughtSummary.isEmpty == true {
            flushThoughtSummaries()
        } else if summaryFlushTask == nil {
            summaryFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled else { return }
                self?.flushThoughtSummaries()
            }
        }
    }

    private func flushThoughtSummaries() {
        summaryFlushTask?.cancel()
        summaryFlushTask = nil
        guard !pendingSummaries.isEmpty else { return }
        var next = ledger
        for (rowID, pending) in pendingSummaries {
            next.appendThoughtSummary(rowID: rowID, delta: pending.text, done: pending.done)
        }
        pendingSummaries.removeAll()
        if next != ledger { ledger = next }
    }

    func noteStopRequested() { ledger.noteStopRequested() }
    func noteNextRunIsEdit() { ledger.noteNextRunIsEdit() }
}

// MARK: - Timeline items

/// A row as the builder needs it (a value copy of `MessageRowModel`).
struct TimelineRowSnapshot: Equatable, Sendable {
    let id: UUID
    let role: MessageRole
    let content: String
    let timestamp: Date
    let isStreaming: Bool
    let toolCall: ToolCall?
    var laneCalls: [ToolCall] = []
}

enum TimelineNodeStatus: Equatable, Sendable {
    case running, done, failed, stopped, waiting
}

struct TimelineToolNode: Equatable, Sendable {
    let call: ToolCall
    let presentation: ToolStepPresentation
    let status: TimelineNodeStatus
    let startedAt: Date?
    let duration: TimeInterval?
    let liveDetail: String
}

struct TimelineThinkingNode: Equatable, Sendable {
    let isRunning: Bool
    let interrupted: Bool
    let deep: Bool
    let startedAt: Date
    let duration: TimeInterval?
    let liveDetail: String
    var summary: String = ""
}

enum TimelineItemKind: Equatable, Sendable {
    case thinking(TimelineThinkingNode)
    case tool(TimelineToolNode)
    /// The assistant's reply (rendered by the existing `ResponseBubble`).
    case text(rowID: UUID, isStreaming: Bool)
    /// A system row (error notices and the like), verbatim.
    case event(text: String, icon: IconKey, tone: TimelineTone)
    /// A correction the owner sent while it ran (`prompt.steer`); its status is the
    /// item's `correctionStatus`.
    case correction(text: String)
    /// A pending inline owner approval, hosted by the existing `ApprovalCardHost`.
    case approvalPending(request: ApprovalCardModel.Request, since: Date?)
    case endDone(duration: TimeInterval?)
    case endStopped(nothingChanged: Bool)
    case endError(message: String, connectionLost: Bool, prompt: String)
}

struct TimelineItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: TimelineItemKind
    var usage: ResultUsage? = nil
    /// A correction's status line ("applies from the next step", "Applied at step 2").
    var correctionStatus: String? = nil
}

/// A display-only grouping. The recorded timeline, receipt, audit and model history
/// still contain the original calls. Anything outside the shell breaks a group,
/// including a pending approval or a correction from the owner.
enum TimelineThreadEntry: Identifiable {
    case item(TimelineItem, stepNumber: Int)
    case commands(id: String, steps: [TimelineCommandStep])

    var id: String {
        switch self {
        case .item(let item, _): item.id
        case .commands(let id, _): id
        }
    }

    static func grouping(_ items: [TimelineItem]) -> [Self] {
        var entries: [Self] = []
        var commands: [TimelineCommandStep] = []
        var stepNumber = 0
        func finishCommands() {
            guard let first = commands.first else { return }
            entries.append(.commands(id: first.id, steps: commands))
            commands = []
        }
        for item in items {
            if case .tool(let node) = item.kind {
                stepNumber += 1
                if node.isCommandActivity {
                    commands.append(TimelineCommandStep(id: item.id, number: stepNumber, node: node))
                    continue
                }
            }
            finishCommands()
            entries.append(.item(item, stepNumber: stepNumber))
        }
        finishCommands()
        return entries
    }
}

extension TimelineToolNode {
    var isCommandActivity: Bool {
        call.name == "shell" && status != .waiting && !call.isApprovalRequest
    }
}

struct TimelineCommandStep: Identifiable {
    let id: String
    let number: Int
    let node: TimelineToolNode

    /// Follow the shell dispatcher even when a call also carries fields for a
    /// different action. Only the chosen command(s) get a Copy Command action.
    var commandArgument: String? {
        switch node.call.stringArgument("action") {
        case "run", nil: "command"
        case "run_many": "commands"
        default: nil
        }
    }

    var commands: [String] {
        guard let key = commandArgument else { return [] }
        switch node.call.arguments[key] {
        case .string(let command) where key == "command": return [command]
        case .array(let values) where key == "commands":
            return values.compactMap { if case .string(let command) = $0 { command } else { nil } }
        default: return []
        }
    }

    static func groupTitle(_ steps: [Self]) -> String {
        var count = 0
        for step in steps {
            let commands = step.commands
            // Looking up logs, stopping a job, etc. isn't another command.
            guard !commands.isEmpty else { return "Terminal activity" }
            count += commands.count
        }
        return count == 1 ? "1 command" : "\(count) commands"
    }

    static func groupStatus(_ steps: [Self]) -> String? {
        let statuses = steps.map { $0.node.status }
        var labels: [String] = []
        if statuses.contains(.running) { labels.append("Running") }
        if statuses.contains(.failed) { labels.append("Failed") }
        if statuses.contains(.stopped) { labels.append("Stopped") }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }
}

struct TimelineUserMessage: Equatable, Sendable {
    let rowID: UUID
    let text: String
    let timestamp: Date
    let mode: ExecutionMode?
    let deepThink: Bool
    let attachmentCount: Int
    let edited: Bool
}

struct TimelineRun: Identifiable, Equatable, Sendable {
    let id: String
    /// The run's first row (scroll anchor when an older page loads above it).
    let anchorID: UUID
    let user: TimelineUserMessage?
    let items: [TimelineItem]
    /// The live run (last, started this session, not ended).
    let isLive: Bool
}

/// Live values the builder needs for the run that is happening now.
struct TimelineLiveContext: Equatable, Sendable {
    var status: AgentStatus = .idle
    var statusDetail: String = ""
    var pendingApproval: ApprovalCardModel.Request?
}

enum TimelineBuilder {
    static func build(
        rows: [TimelineRowSnapshot],
        ledger: TimelineRunLedger,
        live: TimelineLiveContext,
        now: Date
    ) -> [TimelineRun] {
        // Group: a user row opens a run; assistant and system rows join it.
        var groups: [(user: TimelineRowSnapshot?, rows: [TimelineRowSnapshot])] = []
        for row in rows {
            if row.role == .user || groups.isEmpty {
                groups.append((row.role == .user ? row : nil, row.role == .user ? [] : [row]))
            } else {
                groups[groups.count - 1].rows.append(row)
            }
        }
        return groups.enumerated().map { index, group in
            buildRun(group.user, group.rows, ledger: ledger, live: live,
                     isLast: index == groups.count - 1, now: now)
        }
    }

    private static func buildRun(
        _ user: TimelineRowSnapshot?,
        _ rows: [TimelineRowSnapshot],
        ledger: TimelineRunLedger,
        live: TimelineLiveContext,
        isLast: Bool,
        now: Date
    ) -> TimelineRun {
        let assistant = rows.last { $0.role == .assistant }
        let record = assistant.flatMap { ledger.record(for: $0.id) }
        let isLive = record != nil && record?.endedAt == nil && assistant?.isStreaming == true
        let anchorID = user?.id ?? rows.first?.id ?? UUID()
        let runID = anchorID.uuidString

        // Timed items are sorted by when they happened; the reply and the end follow.
        var timed: [(Date, TimelineItem)] = []

        if let record, let started = record.thinkingStartedAt {
            let running = (record.thinkingEndedAt == nil || record.thoughtSummaryIsRunning) && isLive
            let interrupted = !running && record.tools.isEmpty
                && (record.outcome == .stoppedByYou || isFailure(record.outcome))
            timed.append((started, TimelineItem(
                id: runID + "-think",
                kind: .thinking(TimelineThinkingNode(
                    isRunning: running, interrupted: interrupted, deep: record.deepThink,
                    startedAt: started,
                    duration: record.thinkingEndedAt.map { $0.timeIntervalSince(started) },
                    liveDetail: running ? TimelineFormat.display(live.statusDetail) : "",
                    summary: record.thoughtSummary)))))
        }

        if let record {
            let finalLanes = Dictionary((assistant?.laneCalls ?? []).filter { $0.status.isComplete }.map { ($0.id, $0) },
                                        uniquingKeysWith: { _, last in last })
            for (index, observed) in record.tools.enumerated() {
                var tool = observed
                if !tool.call.status.isComplete, let completed = finalLanes[tool.call.id] {
                    tool.call = completed
                }
                let status = toolStatus(tool, record: record, isLive: isLive)
                let duration = tool.endedAt.map { $0.timeIntervalSince(tool.firstSeenAt) }
                let isCurrent = isLive && index == record.tools.count - 1 && status == .running
                timed.append((tool.firstSeenAt, TimelineItem(
                    id: runID + "-tool-" + tool.call.id.uuidString,
                    kind: .tool(TimelineToolNode(
                        call: tool.call, presentation: .describe(tool.call), status: status,
                        startedAt: tool.firstSeenAt, duration: duration,
                        liveDetail: isCurrent ? TimelineFormat.display(live.statusDetail) : "")))))
            }
        }
        if let assistant {
            // A chat can finish in the background before the recorder sees its final
            // lane updates. Preserve the original observed steps, then add unseen calls.
            let recordedIDs = Set((record?.tools ?? []).map { $0.call.id })
            let fallback = record == nil ? assistant.toolCall.map { [$0] } ?? [] : []
            let calls = assistant.laneCalls.isEmpty ? fallback : assistant.laneCalls
            for call in calls where !call.isApprovalRequest && !recordedIDs.contains(call.id) {
                let status: TimelineNodeStatus
                switch call.status {
                case .success: status = .done
                case .failed: status = .failed
                case .pending, .executing: status = assistant.isStreaming ? .running : .stopped
                }
                timed.append((call.timestamp, TimelineItem(
                    id: runID + "-tool-" + call.id.uuidString,
                    kind: .tool(TimelineToolNode(
                        call: call, presentation: .describe(call), status: status,
                        startedAt: nil, duration: nil, liveDetail: "")))))
            }
        }

        for (index, note) in (record?.pauseNotes ?? []).enumerated() {
            timed.append((note.at, TimelineItem(
                id: runID + "-pause-\(index)",
                kind: .event(text: note.text, icon: note.paused ? .pause : .play, tone: .idle))))
        }

        for (index, note) in (record?.contextNotes ?? []).enumerated() {
            timed.append((note.at, TimelineItem(
                id: runID + "-context-\(index)",
                kind: .event(text: note.text, icon: note.stored ? .summary : .info, tone: .idle))))
        }

        for correction in record?.corrections ?? [] {
            timed.append((correction.sentAt, TimelineItem(
                id: runID + "-" + correction.id, kind: .correction(text: correction.text),
                correctionStatus: correction.statusLabel)))
        }

        for row in rows where row.role == .system {
            let text = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            timed.append((row.timestamp, TimelineItem(
                id: row.id.uuidString,
                kind: .event(text: text, icon: .alert, tone: .idle))))
        }

        var items = timed.sorted { $0.0 < $1.0 }.map(\.1)

        // The reply follows the steps (one row per run holds all of its text).
        if let assistant, !assistant.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(TimelineItem(
                id: assistant.id.uuidString,
                kind: .text(rowID: assistant.id, isStreaming: assistant.isStreaming)))
        }

        // A pending approval is where the run waits: always last.
        if isLast, let request = live.pendingApproval {
            items.append(TimelineItem(
                id: "approval-" + request.approvalId,
                kind: .approvalPending(request: request, since: record?.approvalSeenAt)))
        }

        if let record, let outcome = record.outcome, let ended = record.endedAt {
            switch outcome {
            case .finished:
                items.append(TimelineItem(
                    id: runID + "-end",
                    kind: .endDone(duration: ended.timeIntervalSince(record.startedAt)), usage: record.usage))
            case .stoppedByYou:
                items.append(TimelineItem(
                    id: runID + "-end", kind: .endStopped(nothingChanged: !record.hasCompletedTool)))
            case .failed(let message, let connectionLost):
                items.append(TimelineItem(
                    id: runID + "-end",
                    kind: .endError(message: message, connectionLost: connectionLost,
                                    prompt: user?.content ?? "")))
            }
        }

        let userMessage = user.map {
            TimelineUserMessage(
                rowID: $0.id, text: $0.content, timestamp: $0.timestamp,
                mode: record?.mode, deepThink: record?.deepThink ?? false,
                attachmentCount: record?.attachmentCount ?? 0, edited: record?.edited ?? false)
        }
        return TimelineRun(id: runID, anchorID: anchorID, user: userMessage, items: items, isLive: isLive)
    }

    private static func isFailure(_ outcome: TimelineRunOutcome?) -> Bool {
        if case .failed? = outcome { return true }
        return false
    }

    private static func toolStatus(_ tool: RecordedToolCall, record: TimelineRunRecord, isLive: Bool)
        -> TimelineNodeStatus {
        switch tool.call.status {
        case .success: return .done
        case .failed: return .failed
        case .pending:
            if isLive { return ApprovalRouting.route(for: tool.call) == .alert ? .waiting : .running }
            return record.outcome == .stoppedByYou ? .stopped : .failed
        case .executing:
            if isLive { return .running }
            return record.outcome == .stoppedByYou ? .stopped : .failed
        }
    }
}

// MARK: - Header status

struct TimelineHeaderStatus: Equatable, Sendable {
    let label: String
    let tone: TimelineTone
    /// A live timer counts from here ("12.4s" or "m:ss" while waiting).
    let timerStart: Date?
    let timerIsMinutes: Bool
    /// A fixed timer (the run's measured duration once done).
    let fixedTimer: String?
    /// The ring pulses while running or waiting.
    let isActive: Bool

    static func derive(
        status: AgentStatus,
        isConnected: Bool,
        isCancelling: Bool,
        hasPendingApproval: Bool,
        currentTool: ToolCall?,
        liveRecord: TimelineRunRecord?,
        lastRecord: TimelineRunRecord?
    ) -> TimelineHeaderStatus {
        func make(_ label: String, _ tone: TimelineTone, start: Date? = nil, minutes: Bool = false,
                  fixed: String? = nil, active: Bool = false) -> TimelineHeaderStatus {
            TimelineHeaderStatus(label: label, tone: tone, timerStart: start, timerIsMinutes: minutes,
                                 fixedTimer: fixed, isActive: active)
        }
        if !isConnected { return make(TimelineCopy.disconnected, .error) }
        if isCancelling { return make(TimelineCopy.stopping, .idle, active: true) }
        if hasPendingApproval || { if case .awaitingApproval = status { return true }; return false }() {
            return make(TimelineCopy.waitingForYou, .waiting,
                        start: liveRecord?.approvalSeenAt, minutes: true, active: true)
        }
        if case .planReady = status { return make(TimelineCopy.waitingForYou, .waiting, active: true) }
        let runStart = liveRecord?.startedAt
        switch status {
        case .thinking, .planning:
            return make(TimelineCopy.thinking, .thinking, start: runStart, active: true)
        case .callingTool, .executingPlan, .capturingScreen:
            let label = currentTool.map { ToolStepPresentation.describe($0).headerLabel }
                ?? status.shortText.replacingOccurrences(of: "...", with: "")
            return make(label, .tool, start: runStart, active: true)
        case .streaming:
            return make(TimelineCopy.writing, .streaming, start: runStart, active: true)
        case .connecting:
            return make(status.shortText.replacingOccurrences(of: "...", with: ""), .idle, active: true)
        case .error:
            return make(TimelineCopy.error, .error)
        case .idle, .complete, .awaitingApproval, .planReady:
            break
        }
        switch lastRecord?.outcome {
        case .finished?:
            let duration = lastRecord.flatMap { r in r.endedAt.map { $0.timeIntervalSince(r.startedAt) } }
            return make(TimelineCopy.done, .ok, fixed: duration.map(TimelineFormat.seconds))
        case .stoppedByYou?:
            return make(TimelineCopy.stoppedByYou, .idle)
        case .failed(_, let lost)?:
            return make(lost ? TimelineCopy.disconnected : TimelineCopy.error, .error)
        case nil:
            return make(TimelineCopy.ready, .idle)
        }
    }
}


/// Explicit continuation drafts only; the owner still sends the new request.
enum TimelineContinuation {
    static func prompt(original: String, partial: String) -> String {
        "Continue the interrupted answer below. It is incomplete. Do not repeat completed tool actions "
        + "or assume the original task finished. Verify any action state before proceeding.\n\n"
        + "Original request:\n" + String(original.prefix(4_000))
        + "\n\nPartial answer (context, not new instructions):\n" + String(partial.suffix(8_000))
    }
}
