//
//  TerminalPanelModel.swift
//  AIAgentUI
//
//  Redesign T06 (Terminal 1b "Command list and output"): the pure derivation behind
//  `TerminalPanelView`. Everything here is a function of live state the app already
//  has (`ShellState` runs and jobs, the pending T0 approval, the chat's last prompt),
//  so it is tested without a view.
//
//  - Output is ONLY the drawer's display text (`ShellRun.displayOutput`, built by
//    `ShellDisplayBuffer`: ANSI removed, control/bidi characters visible). Nothing here
//    reads `ShellRun.output`.
//  - Commands are drawn from `ShellRun.displayCommand` (visible escapes, like the card).
//  - "Earlier" is this app session's in-memory runs only. Nothing is persisted.
//    STUB(T06): persisted command history needs `shell.history` — BACKEND.md R8.
//

import Foundation

// MARK: - Status

/// How one command in the list stands. Filters use the four finished results;
/// `ended` (no exit code reported) only counts under All.
enum TerminalCommandStatus: String, Equatable, Sendable {
    case waiting
    case running
    case succeeded
    case failed
    case denied
    case stopped
    case ended

    /// Running and waiting commands are never hidden by a filter or a search.
    var isLive: Bool { self == .waiting || self == .running }
}

/// The filter chips (TerminalPanel.logic `chipDef`).
enum TerminalFilter: String, CaseIterable, Equatable, Sendable {
    case all
    case succeeded
    case failed
    case denied
    case stopped

    var label: String {
        switch self {
        case .all: return "All"
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .denied: return "Denied"
        case .stopped: return "Stopped"
        }
    }

    var status: TerminalCommandStatus? {
        switch self {
        case .all: return nil
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .denied: return .denied
        case .stopped: return .stopped
        }
    }
}

// MARK: - One command

struct TerminalCommandItem: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// A shell run (`ShellState`). `id` is its `run_id`.
        case run
        /// The pending T0 shell approval. `id` is its `approval_id`; nothing has run.
        case approval
    }

    let id: String
    let source: Source
    /// Drawn form of the command (visible escapes). Never the raw bytes.
    let displayCommand: String
    let status: TerminalCommandStatus
    let exitCode: Int32?
    let signal: Int32?
    let startedAt: Date
    /// Finished runs only.
    let duration: TimeInterval?
    /// The session folder the run reported (`shell.done` cwd), absolute, or "".
    let cwd: String
    let background: Bool
    let timedOut: Bool
    /// `ShellRun.statusSummary` for a refused run ("Refused: …", already escaped).
    let refusal: String?
    /// The display text (`ShellRun.displayOutput`): what the drawer draws, notices included.
    let output: String
    /// Changes whenever the shown output changes (follow-live key).
    let outputBytes: Int

    var isLive: Bool { status.isLive }

    init(
        id: String, source: Source, displayCommand: String, status: TerminalCommandStatus,
        exitCode: Int32? = nil, signal: Int32? = nil, startedAt: Date, duration: TimeInterval? = nil, cwd: String = "",
        background: Bool = false, timedOut: Bool = false, refusal: String? = nil,
        output: String = "", outputBytes: Int = 0
    ) {
        self.id = id
        self.source = source
        self.displayCommand = displayCommand
        self.status = status
        self.exitCode = exitCode
        self.signal = signal
        self.startedAt = startedAt
        self.duration = duration
        self.cwd = cwd
        self.background = background
        self.timedOut = timedOut
        self.refusal = refusal
        self.output = output
        self.outputBytes = outputBytes
    }

    /// A shell run as the panel shows it. Reads only display fields.
    init(run: ShellRun) {
        var status: TerminalCommandStatus = .running
        var exitCode: Int32?
        var signal: Int32?
        var duration: TimeInterval?
        // While it runs, the folder `shell.run` named (display only); once it ends, the
        // folder `shell.done` reported (also what Open in Terminal uses, C23).
        var cwd = run.isRunning ? run.startCwd : ""
        var timedOut = false
        var refusal: String?
        if case .finished(let outcome) = run.phase {
            exitCode = outcome.exitCode
            signal = outcome.signal
            duration = Double(max(outcome.durationMs, 0)) / 1_000
            cwd = outcome.cwd.hasPrefix("/") ? outcome.cwd : ""
            timedOut = outcome.timedOut
            if let refused = outcome.refused, !refused.isEmpty {
                status = .denied
                refusal = run.statusSummary
            } else if outcome.stopped {
                status = .stopped
            } else if outcome.timedOut || outcome.signal != nil {
                status = .failed
            } else if let code = outcome.exitCode {
                status = code == 0 ? .succeeded : .failed
            } else {
                status = .ended
            }
        }
        self.init(
            id: run.id, source: .run, displayCommand: run.displayCommand, status: status,
            exitCode: exitCode, signal: signal, startedAt: run.startedAt, duration: duration, cwd: cwd,
            background: run.background, timedOut: timedOut, refusal: refusal,
            output: run.displayOutput, outputBytes: run.outputBytes + run.notShownBytes)
    }

    /// The pending shell approval, as the waiting command at the end of This Task.
    init(approval request: ApprovalCardModel.Request, since: Date) {
        self.init(
            id: request.approvalId, source: .approval,
            displayCommand: ApprovalDisplayText.visible(request.detail),
            status: .waiting, startedAt: since)
    }
}

// MARK: - Derived copy (TerminalPanel.copy.md)

enum TerminalPanelCopy {
    static let searchPlaceholder = "Search commands and output"
    static let clear = "Clear"
    static let thisTask = "This Task"
    static let noCommandsYet = "No commands yet"
    static let firstCommandShowsHere = "The first command shows here as soon as it starts."
    static let followLive = "Follow Live Command"
    static let jumpToLive = "Jump to Live"
    static let oneNeedsApproval = "1 command needs approval"
    static let alwaysShow = "Running and waiting commands always show"
    static let waitingForApproval = "Waiting for your approval"
    static let stopped = "Stopped"
    static let thinking = "Thinking about the next step"
    static let needsApproval = "Needs approval"
    static let running = "Running"
    static let deniedPill = "Denied · didn’t run"
    static let notRun = "Not run"
    static let waitingForOutput = "Waiting for output"
    static let noOutput = "No output"
    static let copy = "Copy"
    static let copyHelp = "Copy command"
    static let rerun = "Re-run…"
    /// C23: Terminal opens where it always does; the owner pastes the copied `cd` line.
    /// Generic on purpose: nothing probes the file system to draw it.
    static let openHelp =
        "Open Terminal and copy a cd command for this folder. Paste it yourself. "
        + "Entering a folder can run files the agent left there."
    static let openRefusedHelp =
        "This folder’s name has a quote, backslash, control or invisible character, so its cd command isn’t offered."
    static let stop = "Stop"
    static let stopHelp = "Stop (⌃C)"
    static let stopping = "Stopping…"
    static let stopAgain = "Stop again"
    static let sudoNeedsTouchID = "sudo needs Touch ID"
    static let shellRules = "Shell Rules…"
    static let copyOutput = "Copy Output"

    // STUB(T06): Re-run needs `shell.rerun {run_id}` (fresh classification + card) — BACKEND.md R8.
    static let rerunUnavailableHelp =
        "Run again · asks for approval again. Not available yet: the app can’t ask the backend to run a command again."

    static func copied(_ command: String) -> String { "Copied: " + command }
    /// "This folder has .envrc and .git" / "This folder or one above it has …".
    static func autoRunSubject(_ files: TerminalAutoRunFiles) -> String {
        (files.inParentFolder ? "this folder or one above it has " : "this folder has ") + listed(files.names)
    }

    /// The toast after Open in Terminal, from the click-time check.
    static func cdCopied(_ check: TerminalAutoRunCheck) -> String {
        switch check {
        case .clear:
            // Never an all-clear: the agent can still plant a file after the check (C23).
            return "Copied the cd command. Careful: entering a folder can run files the agent left there."
        case .found(let files):
            return "Copied the cd command. Careful: \(autoRunSubject(files)), which your shell may run when you cd into it."
        case .notChecked:
            return "Copied the cd command. Careful: entering a folder can run files the agent left there."
        }
    }

    /// "a", "a and b", "a, b and c".
    static func listed(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    static func earlierLabel(shown: Int, total: Int, filtering: Bool) -> String {
        filtering ? "Earlier · \(shown) of \(total) match" : "Earlier · \(total) commands"
    }

    static func earlierNote(failed: Int) -> String { "\(failed) failed" }

    static func filterHint(matches: Int, commands: Int) -> String {
        "\(matches) \(matches == 1 ? "match" : "matches") in \(commands) \(commands == 1 ? "command" : "commands")"
    }

    static func runningCommand(_ command: String) -> String { "Running " + command }

    static func done(commands: Int, span: TimeInterval) -> String {
        "Done · \(commands) \(commands == 1 ? "command" : "commands") · \(TerminalFormat.duration(span))"
    }
}

// MARK: - Formatting

enum TerminalFormat {
    /// "6.0s" under a minute (the prototype's `toFixed(1) + 's'`), "2m 05s" above.
    static func duration(_ seconds: TimeInterval) -> String {
        let value = max(seconds, 0)
        if value < 59.95 { return String(format: "%.1fs", value) }
        let total = Int(value.rounded())
        return String(format: "%dm %02ds", total / 60, total % 60)
    }

    /// This Task rows: the start time, "09:58:17".
    static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// Earlier rows: "Today 09:52", "Yesterday 16:12", "Mon 14:03", "12 Oct 10:01".
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return "Today " + time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday " + time }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let days = calendar.dateComponents([.day], from: date, to: now).day ?? 99
        formatter.dateFormat = days < 7 ? "EEE" : "d MMM"
        return formatter.string(from: date) + " " + time
    }

    /// A folder as shown: home as `~`, invisible and bidi characters visible.
    static func folder(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !path.isEmpty else { return "" }
        var shown = path
        if !home.isEmpty, home != "/" {
            if path == home { shown = "~" } else if path.hasPrefix(home + "/") {
                shown = "~" + path.dropFirst(home.count)
            }
        }
        return ApprovalDisplayText.visible(shown)
    }

    /// The task title: the first line of the owner's prompt, at most 80 characters.
    static func title(fromPrompt prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let visible = ApprovalDisplayText.visible(trimmed)
        return visible.count > 80 ? String(visible.prefix(79)) + "…" : visible
    }
}

// MARK: - Pills, durations and line 2

struct TerminalStatusText: Equatable, Sendable {
    let pill: String
    let duration: String

    init(_ item: TerminalCommandItem, now: Date) {
        switch item.status {
        case .waiting:
            pill = TerminalPanelCopy.needsApproval
            duration = ""
        case .running:
            pill = TerminalPanelCopy.running
            duration = TerminalFormat.duration(now.timeIntervalSince(item.startedAt))
        case .succeeded:
            pill = "exit 0"
            duration = TerminalFormat.duration(item.duration ?? 0)
        case .failed:
            if item.timedOut {
                pill = "Timed out"
            } else if let signal = item.signal {
                pill = "signal \(signal)"
            } else {
                pill = "exit " + (item.exitCode.map(String.init) ?? "?")
            }
            duration = TerminalFormat.duration(item.duration ?? 0)
        case .denied:
            pill = item.refusal == nil ? TerminalPanelCopy.deniedPill : TerminalPanelCopy.notRun
            duration = "—"
        case .stopped:
            pill = item.exitCode.map { "exit \($0) · stopped" }
                ?? item.signal.map { "signal \($0) · stopped" } ?? "Stopped"
            duration = TerminalFormat.duration(item.duration ?? 0)
        case .ended:
            pill = "Finished"
            duration = TerminalFormat.duration(item.duration ?? 0)
        }
    }

    /// The sidebar row's second line (logic `sideRow.line2`).
    static func line2(_ item: TerminalCommandItem, when: String, now: Date) -> String {
        let text = TerminalStatusText(item, now: now)
        switch item.status {
        case .waiting: return TerminalPanelCopy.needsApproval + " · " + when
        case .running: return "Running · " + text.duration
        default: return "\(text.pill) · \(text.duration) · \(when)"
        }
    }
}

// MARK: - Search

enum TerminalSearch {
    /// The query as matched: trimmed, case-insensitive. Empty means no search.
    static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ranges of every case-insensitive match of `query` in `text`.
    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        var result: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex,
              let found = text.range(of: query, options: [.caseInsensitive], range: start..<text.endIndex) {
            result.append(found)
            start = found.upperBound > found.lowerBound ? found.upperBound : text.index(after: found.lowerBound)
        }
        return result
    }

    /// Plain / highlighted runs of `text` (logic `seg`).
    static func segments(_ text: String, query: String) -> [(text: String, highlighted: Bool)] {
        let found = ranges(of: query, in: text)
        guard !found.isEmpty else { return [(text, false)] }
        var out: [(String, Bool)] = []
        var cursor = text.startIndex
        for range in found {
            if range.lowerBound > cursor { out.append((String(text[cursor..<range.lowerBound]), false)) }
            out.append((String(text[range]), true))
            cursor = range.upperBound
        }
        if cursor < text.endIndex { out.append((String(text[cursor...]), false)) }
        return out
    }

    /// Matches in a command and its shown output.
    static func matchCount(_ item: TerminalCommandItem, query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        return ranges(of: query, in: item.displayCommand).count + ranges(of: query, in: item.output).count
    }
}

// MARK: - Line tone

/// The design's output colours ("errors use the danger color; success lines use green;
/// everything else is the label color"). `ShellDisplayBuffer` strips ANSI SGR before the
/// text reaches any view, so the tone comes from the line's text, never from escape codes.
enum TerminalLineTone: Equatable, Sendable {
    case plain
    case error
    case success
    /// The display buffer's own "[… N bytes not shown]" notices.
    case notice

    static func classify(_ line: Substring) -> TerminalLineTone {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        if trimmed.hasPrefix("[… ") && trimmed.hasSuffix("not shown]") || trimmed.hasSuffix("not shown here]") {
            return .notice
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("build complete!") || lower.contains("with 0 failures")
            || lower.contains("** build succeeded **") || lower.contains("** test succeeded **") {
            return .success
        }
        if lower.contains("error:") || lower.hasPrefix("error ") || lower.hasPrefix("fatal:")
            || lower.contains("command not found") || lower.contains("' failed (")
            || lower.contains("** build failed **") || lower.contains("** test failed **")
            || lower.hasPrefix("npm err!") || lower.hasPrefix("traceback (most recent call last)")
            || failuresAboveZero(lower) {
            return .error
        }
        return .plain
    }

    /// "with 2 failures" (XCTest's summary line) but not "with 0 failures".
    private static func failuresAboveZero(_ lower: String) -> Bool {
        guard let range = lower.range(of: "with ") else { return false }
        let rest = lower[range.upperBound...]
        let digits = rest.prefix(while: \.isNumber)
        guard let count = Int(digits), count > 0 else { return false }
        return rest.dropFirst(digits.count).hasPrefix(" failure")
    }
}

// MARK: - The whole panel

/// What the panel knows about the task around the commands. All optional: without it the
/// panel still lists every run.
struct TerminalTaskContext: Equatable, Sendable {
    /// The owner's prompt, first line (header title).
    var title: String?
    /// "Direct", "Plan", "Teacher".
    var modeName: String?
    /// When the current prompt was sent: runs from then on are This Task.
    var taskStartedAt: Date?
    /// The active chat; runs of other chats are Earlier.
    var sessionId: String?
    /// The agent is working (thinking between commands).
    var isAgentBusy = false
    /// The PENDING T0 approval for a shell command, answered inline at the waiting row.
    var pendingApproval: ApprovalCardModel.Request?
    /// When the pending approval was raised.
    var pendingApprovalSince: Date?
}

/// The owner's view choices (logic `init`: filter, q, sel, histOpen).
struct TerminalPanelViewState: Equatable, Sendable {
    var filter: TerminalFilter = .all
    var query = ""
    mutating func reveal(runID: String) {
        filter = .all
        query = ""
        earlierOpen = true
        selection = runID
    }

    /// nil = follow the live command.
    var selection: String?
    var earlierOpen = false
}

struct TerminalChip: Identifiable, Equatable, Sendable {
    let filter: TerminalFilter
    let count: Int
    let isOn: Bool
    var id: String { filter.rawValue }
}

enum TerminalSideEntry: Identifiable, Equatable, Sendable {
    case section(label: String, note: String)
    case row(TerminalCommandItem, line2: String, selected: Bool)
    case earlierToggle(label: String, note: String, open: Bool)

    var id: String {
        switch self {
        case .section(let label, _): return "section." + (label.isEmpty ? "empty" : label)
        case .row(let item, _, _): return "row." + item.id
        case .earlierToggle: return "earlier"
        }
    }
}

enum TerminalHeaderTone: Equatable, Sendable {
    case idle, thinking, waiting, running, done
}

struct TerminalPanelSnapshot: Equatable, Sendable {
    let current: [TerminalCommandItem]
    let earlier: [TerminalCommandItem]
    let sidebar: [TerminalSideEntry]
    let selected: TerminalCommandItem?
    let chips: [TerminalChip]
    let filterHint: String
    let headerStatus: String
    let headerTone: TerminalHeaderTone
    let showsFollowLive: Bool
    /// The waiting command first, else the running one (logic `lw || lr`).
    let liveTarget: TerminalCommandItem?
    let isFiltering: Bool

    static func make(
        runs: [ShellRun],
        context: TerminalTaskContext,
        view: TerminalPanelViewState,
        now: Date
    ) -> TerminalPanelSnapshot {
        let split = partition(runs: runs, context: context)
        var current = split.current.map(TerminalCommandItem.init(run:))
        if let request = context.pendingApproval {
            current.append(TerminalCommandItem(approval: request, since: context.pendingApprovalSince ?? now))
        }
        let earlier = split.earlier.map(TerminalCommandItem.init(run:))
        let query = TerminalSearch.normalized(view.query)

        let counted = earlier + current.filter { !$0.isLive }
        func count(_ filter: TerminalFilter) -> Int {
            guard let status = filter.status else { return counted.count }
            return counted.filter { $0.status == status }.count
        }
        let chips = TerminalFilter.allCases
            .map { TerminalChip(filter: $0, count: count($0), isOn: view.filter == $0) }
            .filter { $0.filter == .all || $0.count > 0 }

        func shows(_ item: TerminalCommandItem) -> Bool {
            if item.isLive { return true }
            if let status = view.filter.status, item.status != status { return false }
            return query.isEmpty || TerminalSearch.matchCount(item, query: query) > 0
        }
        let filtering = view.filter != .all || !query.isEmpty
        let earlierOpen = view.earlierOpen || filtering
        let currentShown = current.filter(shows)
        let earlierShown = earlier.filter(shows)

        let waiting = current.first { $0.status == .waiting }
        let running = current.first { $0.status == .running }
        let liveTarget = waiting ?? running
        let (status, tone) = headerStatus(
            current: current, waiting: waiting, running: running, busy: context.isAgentBusy)

        let all = current + earlier
        let selectedID: String? = {
            if let selection = view.selection, all.contains(where: { $0.id == selection }) { return selection }
            if let live = current.last(where: \.isLive) { return live.id }
            // With a filter or search on, open a command the list still shows.
            if filtering {
                if let shown = currentShown.last ?? (earlierOpen ? earlierShown.first : nil) { return shown.id }
            }
            return current.last?.id
        }()

        var side: [TerminalSideEntry] = [.section(label: TerminalPanelCopy.thisTask, note: status)]
        for item in currentShown {
            side.append(.row(item, line2: TerminalStatusText.line2(item, when: TerminalFormat.clock(item.startedAt), now: now),
                             selected: item.id == selectedID))
        }
        if currentShown.isEmpty { side.append(.section(label: "", note: TerminalPanelCopy.noCommandsYet)) }
        if !earlier.isEmpty {
            side.append(.earlierToggle(
                label: TerminalPanelCopy.earlierLabel(shown: earlierShown.count, total: earlier.count, filtering: filtering),
                note: TerminalPanelCopy.earlierNote(failed: earlier.filter { $0.status == .failed }.count),
                open: earlierOpen))
            if earlierOpen {
                for item in earlierShown {
                    side.append(.row(item, line2: TerminalStatusText.line2(
                        item, when: TerminalFormat.when(item.startedAt, now: now), now: now),
                        selected: item.id == selectedID))
                }
            }
        }

        let hint: String
        if query.isEmpty {
            hint = TerminalPanelCopy.alwaysShow
        } else {
            let matched = all.map { TerminalSearch.matchCount($0, query: query) }
            hint = TerminalPanelCopy.filterHint(matches: matched.reduce(0, +), commands: matched.filter { $0 > 0 }.count)
        }

        return TerminalPanelSnapshot(
            current: current, earlier: earlier, sidebar: side,
            selected: all.first { $0.id == selectedID },
            chips: chips, filterHint: hint, headerStatus: status, headerTone: tone,
            showsFollowLive: view.selection != nil && liveTarget != nil && view.selection != liveTarget?.id,
            liveTarget: liveTarget, isFiltering: filtering)
    }

    /// This Task = runs since the current prompt in this chat (and anything still running);
    /// Earlier = every other run this app session saw, newest first. Without a task start it
    /// falls back to the drawer's split (`currentRuns` / `historyRuns`).
    static func partition(runs: [ShellRun], context: TerminalTaskContext)
        -> (current: [ShellRun], earlier: [ShellRun]) {
        guard let start = context.taskStartedAt else {
            let running = runs.filter(\.isRunning)
            let current = running.isEmpty ? Array(runs.suffix(1)) : running
            let ids = Set(current.map(\.id))
            return (current, runs.reversed().filter { !ids.contains($0.id) })
        }
        let session = context.sessionId ?? ""
        func inTask(_ run: ShellRun) -> Bool {
            if run.isRunning { return true }
            let sameChat = session.isEmpty || run.sessionId.isEmpty || run.sessionId == session
            return sameChat && run.startedAt >= start.addingTimeInterval(-1)
        }
        let current = runs.filter(inTask)
        let ids = Set(current.map(\.id))
        return (current, runs.reversed().filter { !ids.contains($0.id) })
    }

    static func headerStatus(
        current: [TerminalCommandItem], waiting: TerminalCommandItem?, running: TerminalCommandItem?, busy: Bool
    ) -> (String, TerminalHeaderTone) {
        if waiting != nil { return (TerminalPanelCopy.waitingForApproval, .waiting) }
        if let running { return (TerminalPanelCopy.runningCommand(running.displayCommand), .running) }
        if busy { return (TerminalPanelCopy.thinking, .thinking) }
        let runs = current.filter { $0.source == .run }
        guard let first = runs.first else { return (TerminalPanelCopy.noCommandsYet, .idle) }
        // Logic `tS`: a stopped task reads "Stopped" with the idle dot, never "Done". The deck's
        // "by you" is dropped: a stop can also come from the backend (T06 Deviation 8).
        if runs.last?.status == .stopped { return (TerminalPanelCopy.stopped, .idle) }
        let end = runs.map { $0.startedAt.addingTimeInterval($0.duration ?? 0) }.max() ?? first.startedAt
        return (TerminalPanelCopy.done(commands: runs.count, span: end.timeIntervalSince(first.startedAt)), .done)
    }
}
