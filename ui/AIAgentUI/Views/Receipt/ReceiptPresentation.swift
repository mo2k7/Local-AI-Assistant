//
//  ReceiptPresentation.swift
//  AIAgentUI
//
//  T10 · Task receipt 1b. Pure display rules for a `TaskReceipt`: outcome style, change
//  groups, row notes, the way forward, command / approval / usage lines, the Undo All
//  confirm copy and the Share and Export text. Everything here reads the receipt (backend
//  journal data) and nothing else. The sentence itself always comes from `ReceiptBuilder`
//  (T01); nothing here writes or rewrites it.
//

import Foundation
import SwiftUI

// MARK: - Placement and capabilities

/// Where a receipt is shown. The same receipt, three places (Receipt.logic.md `place`).
enum ReceiptPlacement: String, Hashable, Sendable, CaseIterable {
    /// End of the timeline in the panel, with Show Details.
    case timelineEnd
    /// The notification card when the panel is hidden.
    case notification
    /// Its own window, with the Task History sidebar (250 pt).
    case window
}

/// What the backend can give the receipt today.
struct ReceiptCapabilities: Hashable, Sendable {
    /// Model, tokens, steps and mode per task (BACKEND.md R6).
    var usageAvailable: Bool

    /// Production. STUB(T10): no per-task usage on the wire yet — BACKEND.md R6. The Usage tab
    /// shows an honest unavailable row instead of numbers.
    static let live = ReceiptCapabilities(usageAvailable: false)

    #if DEBUG
    /// Previews and tests, where fixtures carry usage.
    static let preview = ReceiptCapabilities(usageAvailable: true)
    #endif
}

/// The clock and formats a receipt reads times with. Fixtures pin these so Previews and
/// tests read "10:42" everywhere.
struct ReceiptClock: Sendable {
    var now: @Sendable () -> Date
    var calendar: Calendar
    var locale: Locale

    static let live = ReceiptClock(now: { Date() }, calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)

    #if DEBUG
    static let fixture = ReceiptClock(now: { RedesignFixtures.tidyDownloadsNow },
                                      calendar: RedesignFixtures.calendar,
                                      locale: RedesignFixtures.locale)
    #endif

    var builder: ReceiptBuilder { ReceiptBuilder(now: now(), calendar: calendar, locale: locale) }

    /// "10:42"
    func time(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// "Tue"
    func weekday(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style.weekday(.abbreviated))
    }

    /// "19 Oct"
    func dayMonth(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(style.day().month(.abbreviated))
    }

    /// "18,420"
    func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale).grouping(.automatic))
    }
}

// MARK: - Outcome

/// Band tint, icon and label for an outcome (Receipt.logic.md `static O`).
struct ReceiptOutcomeStyle: Equatable, Sendable {
    let outcome: TaskOutcome

    var label: String {
        switch outcome {
        case .succeeded: return "Succeeded"
        case .partlySucceeded: return "Partly Succeeded"
        case .failed: return "Failed"
        case .stoppedByYou: return "Stopped by You"
        case .undone: return "Undone"
        }
    }

    var caps: String { label.uppercased() }

    var icon: IconKey {
        switch outcome {
        case .succeeded: return .ok
        case .partlySucceeded: return .warn
        case .failed: return .fail
        case .stoppedByYou: return .hand
        case .undone: return .undo
        }
    }

    var token: KeyPath<ThemePalette, ThemeRGBA> {
        switch outcome {
        case .succeeded: return \.success
        case .partlySucceeded: return \.warning
        case .failed: return \.danger
        case .stoppedByYou: return \.statusIdle
        case .undone: return \.primaryBlue
        }
    }

    var tone: Color { Theme.adaptive(token) }
    var ink: Color { Theme.ink(token) }
}

// MARK: - Durations

enum ReceiptFormat {
    /// "2m 14s", "1m 02s", "48s", "1h 05m".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 { return "\(total / 3600)h " + String(format: "%02dm", (total % 3600) / 60) }
        if total >= 60 { return "\(total / 60)m " + String(format: "%02ds", total % 60) }
        return "\(total)s"
    }

    /// Command durations: "0.3s", "4.2s", "1m 02s".
    static func commandDuration(_ seconds: TimeInterval) -> String {
        if seconds >= 60 { return duration(seconds) }
        return String(format: "%.1fs", seconds)
    }

    static func fileName(_ path: String) -> String { (path as NSString).lastPathComponent }
    static func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    static func plural(_ n: Int, _ singular: String, _ plural: String) -> String {
        n == 1 ? singular : plural
    }
}

// MARK: - Changes

/// How a file row reads (Receipt.logic.md `rows`).
struct ReceiptChangeRow: Identifiable, Equatable, Sendable {
    enum NoteTone: Equatable, Sendable { case warn, muted, undo }
    enum Trailing: Equatable, Sendable {
        case none
        /// "Undo" or "Put Back".
        case undo(String)
        /// The backend can't undo it; the reason is the tooltip and VoiceOver text.
        case cantUndo(reason: String)
    }

    let id: FileOperation.ID
    let operation: FileOperation
    let name: String
    let isUndone: Bool
    let note: String?
    let noteTone: NoteTone
    let trailing: Trailing

    /// Rows with problems sort first, then reversed rows, then plain done rows.
    var sortsLast: Bool { operation.status == .done }
}

struct ReceiptChangeGroup: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let path: String
    let icon: IconKey
    let meta: String
    let rows: [ReceiptChangeRow]
    /// Operations the backend can still undo in this group.
    let undoable: [FileOperation]

    /// "Undo {n}" shows when more than one row and something left to undo.
    var showsGroupUndo: Bool { !undoable.isEmpty && rows.count > 1 }
    var groupUndoLabel: String { "Undo \(undoable.count)" }
    var hasMore: Bool { rows.count > 3 }
    func shownRows(expanded: Bool) -> [ReceiptChangeRow] { expanded ? rows : Array(rows.prefix(3)) }
    func moreLabel(expanded: Bool) -> String { expanded ? "Show Fewer" : "Show All \(rows.count)" }
}

enum ReceiptChanges {
    private struct Key: Hashable { let kind: String; let folder: String }

    /// Groups operations by destination folder, in the order they first appear. Renames
    /// group as "Renamed in Place", trash as "Moved to Trash".
    static func groups(_ operations: [FileOperation],
                       eligibility: [FileOperation.ID: UndoEligibility]) -> [ReceiptChangeGroup] {
        var order: [Key] = []
        var buckets: [Key: [FileOperation]] = [:]
        for op in operations {
            let key = key(for: op)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(op)
        }
        return order.map { key in
            let ops = buckets[key] ?? []
            return group(key: key, ops: ops, eligibility: eligibility)
        }
    }

    private static func key(for op: FileOperation) -> Key {
        switch op.kind {
        case .trash: return Key(kind: "trash", folder: "")
        case .rename: return Key(kind: "rename", folder: ReceiptFormat.folder(op.destination))
        case .move, .copy, .create: return Key(kind: op.kind.rawValue, folder: ReceiptFormat.folder(op.destination))
        }
    }

    private static func group(key: Key, ops: [FileOperation],
                              eligibility: [FileOperation.ID: UndoEligibility]) -> ReceiptChangeGroup {
        let kind = ops.first?.kind ?? .move
        let label: String, path: String, icon: IconKey, verb: String
        switch kind {
        case .trash:
            label = "Moved to Trash"; path = "Recoverable until you empty the Trash"; icon = .trash; verb = "trashed"
        case .rename:
            label = "Renamed in Place"; path = key.folder; icon = .pencil; verb = "renamed"
        case .move:
            label = folderLabel(key.folder); path = key.folder; icon = .folder; verb = "moved"
        case .copy:
            label = folderLabel(key.folder); path = key.folder; icon = .folder; verb = "copied"
        case .create:
            label = folderLabel(key.folder); path = key.folder; icon = .folder; verb = "created"
        }

        let rows = ops.map { row(for: $0, eligibility: eligibility[$0.id]) }
        // Stable sort: problem and reversed rows first (Receipt.logic.md `pri`).
        let sorted = rows.enumerated().sorted { a, b in
            let pa = a.element.sortsLast ? 1 : 0, pb = b.element.sortsLast ? 1 : 0
            return pa == pb ? a.offset < b.offset : pa < pb
        }.map(\.element)

        let changed = ops.filter { [.done, .cantUndo, .undone].contains($0.status) }.count
        let skipped = ops.filter { $0.status == .skipped || $0.status == .locked }.count
        let undone = ops.filter { $0.status == .undone }.count
        let kept = ops.first { $0.status == .kept }
        var meta = changed > 0 ? "\(changed) \(verb)" : (kept.map { "Kept in \(ReceiptFormat.folder($0.source))" } ?? "")
        if skipped > 0 { meta += " · \(skipped) skipped" }
        if undone > 0 { meta += " · \(undone) undone" }

        let undoable = ops.filter { op in
            guard op.status == .done else { return false }
            if case .cantUndo? = eligibility[op.id] { return false }
            return eligibility[op.id] != nil
        }
        return ReceiptChangeGroup(id: "\(key.kind):\(key.folder)", label: label, path: path, icon: icon,
                                  meta: meta, rows: sorted, undoable: undoable)
    }

    /// The folder's name; a dated subfolder ("2026-10") takes its parent's name
    /// ("Screenshots"), since a bare date says little on its own.
    static func folderLabel(_ folder: String) -> String {
        let name = ReceiptFormat.fileName(folder)
        let hasLetters = name.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        if !hasLetters, !name.isEmpty {
            let parent = ReceiptFormat.fileName(ReceiptFormat.folder(folder))
            if !parent.isEmpty, parent != "~" { return parent }
        }
        return name
    }

    /// One row. `eligibility` nil = not checked yet (no button until the backend answers).
    static func row(for op: FileOperation, eligibility: UndoEligibility?) -> ReceiptChangeRow {
        let name = ReceiptFormat.fileName(op.destination)
        let sub: String? = {
            switch op.kind {
            case .rename: return "was \(ReceiptFormat.fileName(op.source))"
            case .trash: return "from \(ReceiptFormat.folder(op.source))"
            default: return nil
            }
        }()
        let note: String?, tone: ReceiptChangeRow.NoteTone
        var trailing: ReceiptChangeRow.Trailing = .none
        switch op.status {
        case .skipped:
            note = op.note ?? "Skipped"; tone = .warn
        case .locked:
            note = op.note ?? "Skipped: file is locked"; tone = .warn
        case .kept:
            note = op.note ?? "Kept"; tone = .warn
        case .cantUndo:
            note = op.note ?? "Can't undo: you moved it after this task"; tone = .muted
        case .undone:
            tone = .undo
            switch op.kind {
            case .trash: note = "Put back in \(ReceiptFormat.folder(op.source))"
            case .rename: note = "Name restored (\(ReceiptFormat.fileName(op.source)))"
            default: note = "Back in \(ReceiptFormat.folder(op.source))"
            }
        case .done:
            note = sub; tone = .muted
            switch eligibility {
            case .canUndo?: trailing = .undo(op.kind == .trash ? "Put Back" : "Undo")
            case .cantUndo(let reason)?: trailing = .cantUndo(reason: reason)
            case nil: trailing = .none
            }
        }
        return ReceiptChangeRow(id: op.id, operation: op, name: name, isUndone: op.status == .undone,
                                note: note, noteTone: tone, trailing: trailing)
    }

    /// Changes the task made (done, moved since, or undone): the "48" in the Changes tab.
    static func changedCount(_ ops: [FileOperation]) -> Int {
        ops.filter { [.done, .cantUndo, .undone].contains($0.status) }.count
    }

    /// When every still-done change was refused with one reason, that reason (the live
    /// `UnavailableUndoBackend` case). Shown once above the groups.
    static func sharedCantUndoReason(_ ops: [FileOperation],
                                     eligibility: [FileOperation.ID: UndoEligibility]) -> String? {
        let done = ops.filter { $0.status == .done }
        guard !done.isEmpty else { return nil }
        var reasons = Set<String>()
        for op in done {
            guard case .cantUndo(let reason)? = eligibility[op.id] else { return nil }
            reasons.insert(reason)
        }
        return reasons.count == 1 ? reasons.first : nil
    }
}

extension CreatedItem {
    var hasOpenDestination: Bool {
        guard kind == .note else { return true }
        guard case .note(let id, _)? = ref else { return false }
        return !id.isEmpty
    }
}

extension TaskReceipt {
    /// A capped or newer-format receipt can contain fewer readable rows than the host counted.
    func detailLimitText(for section: ReceiptSection) -> String? {
        guard let total = incompleteSectionTotals?[section] else { return nil }
        let shown: Int
        switch section {
        case .changes: shown = operations.count
        case .commands: shown = commands.count
        case .approvals: shown = approvals.count
        case .created: shown = created.count
        case .usage: return nil
        }
        let noun = total == 1 ? "entry" : "entries"
        return "This receipt includes details for \(shown) of \(total) \(noun)."
    }
}

// MARK: - Problems

struct ReceiptProblemStyle: Equatable, Sendable {
    let kind: StepStatus

    var token: KeyPath<ThemePalette, ThemeRGBA> {
        switch kind {
        case .fail: return \.danger
        case .stopped: return \.statusIdle
        case .undone: return \.primaryBlue
        default: return \.warning
        }
    }

    var icon: IconKey {
        switch kind {
        case .fail: return .fail
        case .stopped: return .hand
        case .undone: return .undo
        case .denied: return .minus
        default: return .warn
        }
    }

    var tone: Color { Theme.adaptive(token) }
}

enum ReceiptProblems {
    /// The problem added when an in-view Undo All leaves changes that had moved since.
    static func cantUndoProblem(_ ops: [FileOperation], id: UUID, step: Int) -> Problem? {
        let moved = ops.filter { $0.status == .cantUndo }
        guard !moved.isEmpty else { return nil }
        let title = moved.count == 1 ? "1 change can’t be undone" : "\(moved.count) changes can’t be undone"
        let text = moved.count == 1
            ? "You moved \(ReceiptFormat.fileName(moved[0].destination)) after this task, so it stays where you put it."
            : "You moved \(moved.count) files after this task, so they stay where you put them."
        return Problem(id: id, kind: .undone, step: step, title: title, text: text)
    }
}

// MARK: - Way forward

/// The way forward offered with a problem (Receipt.logic.md `primary`).
enum ReceiptWayForward: Hashable, Sendable {
    case retrySkipped(count: Int)
    case retryFromStep(Int?)
    case resumeFromStep(Int?)
    case runAgain

    static func forReceipt(_ receipt: TaskReceipt) -> ReceiptWayForward? {
        switch receipt.outcome {
        case .succeeded: return nil
        case .undone: return .runAgain
        case .partlySucceeded:
            let skipped = receipt.operations.filter { $0.status == .skipped || $0.status == .locked }.count
            return skipped > 0 ? .retrySkipped(count: skipped) : .runAgain
        case .failed:
            return .retryFromStep(receipt.problems.first { $0.kind == .fail }?.step)
        case .stoppedByYou:
            return .resumeFromStep(receipt.problems.first { $0.kind == .stopped }?.step)
        }
    }

    var label: String {
        switch self {
        case .retrySkipped(let n): return "Retry \(n) Skipped"
        case .retryFromStep(let step?): return "Retry from Step \(step)"
        case .retryFromStep(nil): return "Retry"
        case .resumeFromStep(let step?): return "Resume from Step \(step)"
        case .resumeFromStep(nil): return "Resume"
        case .runAgain: return "Run Again"
        }
    }

    var icon: IconKey {
        switch self {
        case .retrySkipped, .retryFromStep: return .retry
        case .resumeFromStep, .runAgain: return .play
        }
    }

    /// Confirmation shown after the owner's request was handed on.
    var startedMessage: String {
        switch self {
        case .retrySkipped(let n):
            return n == 1 ? "Retrying the 1 skipped file in a new run." : "Retrying the \(n) skipped files in a new run."
        case .retryFromStep(let step?): return "Retrying from step \(step)."
        case .retryFromStep(nil): return "Retrying in a new run."
        case .resumeFromStep(let step?): return "Resuming from step \(step) with the same approved plan."
        case .resumeFromStep(nil): return "Resuming with the same approved plan."
        case .runAgain: return "Started a new run in the panel. It will ask for approval again."
        }
    }
}

// MARK: - Commands and approvals

/// A status tone from the palette (stored as a case so value types stay `Sendable`).
enum ReceiptTone: Equatable, Sendable {
    case success, warning, danger, idle, accent, quiet

    var token: KeyPath<ThemePalette, ThemeRGBA> {
        switch self {
        case .success: return \.success
        case .warning: return \.warning
        case .danger: return \.danger
        case .idle: return \.statusIdle
        case .accent: return \.primaryBlue
        case .quiet: return \.fg3
        }
    }

    var color: Color { Theme.adaptive(token) }
    var ink: Color { Theme.ink(token) }
}

struct ReceiptCommandLine: Equatable, Sendable {
    let tone: ReceiptTone
    let meta: String
    /// Plain `fg-2` text for successful commands; ink of the tone otherwise.
    let usesInk: Bool

    init(_ record: CommandRecord) {
        let exit = record.exitCode.map { "exit \($0)" }
        let duration = ReceiptFormat.commandDuration(record.duration)
        let note = record.note.isEmpty ? nil : record.note
        switch record.status {
        case .denied:
            tone = .warning; usesInk = true
            meta = note ?? "Denied by you · not run"
        case .stopped:
            tone = .idle; usesInk = true
            meta = [note ?? "Stopped by you", duration].joined(separator: " · ")
        case .undone:
            tone = .accent; usesInk = true
            meta = [note ?? "Undo", exit, duration].compactMap { $0 }.joined(separator: " · ")
        case .warn:
            tone = .warning; usesInk = true
            meta = [exit, note, duration].compactMap { $0 }.joined(separator: " · ")
        case .fail:
            tone = .danger; usesInk = true
            meta = [exit, note, duration].compactMap { $0 }.joined(separator: " · ")
        case .ok:
            tone = .success; usesInk = false
            meta = [exit, duration, note].compactMap { $0 }.joined(separator: " · ")
        case .pending, .running, .waiting, .notRun:
            tone = .quiet; usesInk = false
            meta = [exit, note].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

struct ReceiptApprovalLine: Equatable, Sendable {
    let riskLabel: String
    let allowed: Bool
    let result: String
    let icon: IconKey

    init(_ record: ApprovalRecord) {
        riskLabel = record.risk.rawValue.uppercased()
        switch record.decision {
        case .allowOnce, .alwaysAllow:
            allowed = true
            let verb = record.what.hasPrefix("Plan") ? "Approved" : "Allowed"
            let base = record.decision == .alwaysAllow ? "Always \(verb)" : verb
            result = record.viaTouchID ? "\(base) with Touch ID" : base
            icon = record.viaTouchID ? .fp : .ok
        case .deny:
            allowed = false; result = "Denied"; icon = .minus
        case .timedOut:
            allowed = false; result = "Denied by timeout"; icon = .minus
        }
    }
}

// MARK: - Usage

struct ReceiptUsageRow: Equatable, Sendable, Identifiable {
    let key: String
    let value: String
    var id: String { key }
}

enum ReceiptUsage {
    static func modeLabel(_ usage: Usage) -> String {
        let mode: String
        switch usage.mode {
        case .direct: mode = "Direct"
        case .plan: mode = "Plan"
        case .teacher: mode = "Teacher"
        }
        return "\(mode), Deep Think \(usage.deepThink ? "on" : "off")"
    }

    /// "2m 14s", from the receipt's own times (R5) when it has them.
    static func taskDuration(_ receipt: TaskReceipt, capabilities: ReceiptCapabilities) -> String? {
        if let ended = receipt.endedAt { return ReceiptFormat.duration(ended.timeIntervalSince(receipt.startedAt)) }
        return capabilities.usageAvailable ? ReceiptFormat.duration(receipt.usage.duration) : nil
    }

    static func started(_ receipt: TaskReceipt, clock: ReceiptClock) -> String {
        let now = clock.now()
        let time = clock.time(receipt.startedAt)
        if clock.calendar.isDate(receipt.startedAt, inSameDayAs: now) { return "Today \(time)" }
        if let yesterday = clock.calendar.date(byAdding: .day, value: -1, to: now),
           clock.calendar.isDate(receipt.startedAt, inSameDayAs: yesterday) { return "Yesterday \(time)" }
        return "\(clock.dayMonth(receipt.startedAt)) \(time)"
    }

    static func rows(_ receipt: TaskReceipt, capabilities: ReceiptCapabilities, clock: ReceiptClock) -> [ReceiptUsageRow] {
        let span: String? = receipt.endedAt.map { "\(clock.time(receipt.startedAt))–\(clock.time($0))" }
        let time = [taskDuration(receipt, capabilities: capabilities), span].compactMap { $0 }.joined(separator: " · ")
        guard capabilities.usageAvailable else {
            // STUB(T10): model, tokens, steps and mode aren't recorded per task yet — BACKEND.md R6.
            var rows: [ReceiptUsageRow] = []
            if !time.isEmpty { rows.append(ReceiptUsageRow(key: "Time", value: time)) }
            rows.append(ReceiptUsageRow(key: "Started", value: started(receipt, clock: clock)))
            rows.append(ReceiptUsageRow(key: "Model and Tokens", value: unavailableText))
            return rows
        }
        let u = receipt.usage
        return [
            ReceiptUsageRow(key: "Model", value: u.model),
            ReceiptUsageRow(key: "Tokens", value: tokens(u, clock: clock)),
            ReceiptUsageRow(key: "Time", value: time),
            ReceiptUsageRow(key: "Steps", value: "\(u.stepsRun) of \(u.stepsTotal)"),
            ReceiptUsageRow(key: "Mode", value: modeLabel(u)),
            ReceiptUsageRow(key: "Started", value: started(receipt, clock: clock)),
        ]
    }

    static let unavailableText = "Not recorded for tasks yet."

    /// "18,420 (14,906 in · 3,514 out)"
    static func tokens(_ u: Usage, clock: ReceiptClock) -> String {
        "\(clock.number(u.tokensIn + u.tokensOut)) (\(clock.number(u.tokensIn)) in · \(clock.number(u.tokensOut)) out)"
    }

    /// "Gemini 2.5 Pro · 18,420 tokens (14,906 in · 3,514 out) · 2m 14s · Plan mode"
    static func line(_ receipt: TaskReceipt, capabilities: ReceiptCapabilities, clock: ReceiptClock) -> String? {
        let duration = taskDuration(receipt, capabilities: capabilities)
        guard capabilities.usageAvailable else { return duration }
        let u = receipt.usage
        let mode = modeLabel(u).components(separatedBy: ",").first ?? ""
        return ["\(u.model)", "\(clock.number(u.tokensIn + u.tokensOut)) tokens (\(clock.number(u.tokensIn)) in · \(clock.number(u.tokensOut)) out)",
                duration, "\(mode) mode"].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Undo All confirm

enum ReceiptUndoCopy {
    static func confirmTitle(_ count: Int) -> String {
        "Undo \(count) change\(count == 1 ? "" : "s")?"
    }

    static func confirmButton(_ count: Int) -> String { "Undo \(count)" }

    static func busy(_ count: Int) -> String { "Undoing \(count) changes…" }

    /// "Files go back to where they were before this task[, and X is put back from the
    /// Trash].[ Y stays where you moved it.] The note stays."  `noteCount` counts notes
    /// only (`ReceiptBuilder.noteCount(in:)`): created folders and files aren't notes.
    static func confirmBody(undoable: [FileOperation], all: [FileOperation], noteCount: Int) -> String {
        var text = "Files go back to where they were before this task"
        let trashed = undoable.filter { $0.kind == .trash }
        if trashed.count == 1 {
            text += ", and \(ReceiptFormat.fileName(trashed[0].source)) is put back from the Trash"
        } else if trashed.count > 1 {
            text += ", and \(trashed.count) items are put back from the Trash"
        }
        text += "."
        let moved = all.filter { $0.status == .cantUndo }
        if moved.count == 1 {
            text += " \(ReceiptFormat.fileName(moved[0].destination)) stays where you moved it."
        } else if moved.count > 1 {
            text += " \(moved.count) files stay where you moved them."
        }
        if noteCount == 1 { text += " The note stays." } else if noteCount > 1 { text += " The notes stay." }
        return text
    }
}

// MARK: - Share and Export

enum ReceiptShareKind: String, Hashable, Sendable, CaseIterable {
    case copySummary, exportMarkdown, exportPDF, share

    var label: String {
        switch self {
        case .copySummary: return "Copy Summary"
        case .exportMarkdown: return "Export as Markdown…"
        case .exportPDF: return "Export as PDF…"
        case .share: return "Share…"
        }
    }

    var icon: IconKey {
        switch self {
        case .copySummary: return .copy
        case .exportMarkdown, .exportPDF: return .doc
        case .share: return .share
        }
    }
}

/// The text Share and Export hands on. Built from the receipt only.
struct ReceiptExportText: Equatable, Sendable {
    /// "Tidy Downloads · Succeeded\n{sentence}\n{usage line}"
    let summary: String
    let markdown: String
    /// "Tidy Downloads receipt"
    let suggestedName: String

    init(_ receipt: TaskReceipt, capabilities: ReceiptCapabilities, clock: ReceiptClock) {
        let style = ReceiptOutcomeStyle(outcome: receipt.outcome)
        let usageLine = ReceiptUsage.line(receipt, capabilities: capabilities, clock: clock)
        summary = ["\(receipt.title) · \(style.label)", receipt.sentence, usageLine].compactMap { $0 }.joined(separator: "\n")
        suggestedName = "\(receipt.title) receipt"

        var md = "# \(receipt.title)\n\n**\(style.label)**\n\n\(receipt.sentence)\n"
        if !receipt.problems.isEmpty {
            md += "\n## Problems\n\n"
            for p in receipt.problems { md += "- **\(p.title).** \(p.text)\n" }
        }
        func sectionHeading(_ section: ReceiptSection, _ title: String) -> String {
            var heading = "\n## \(title)\n\n"
            if let limit = receipt.detailLimitText(for: section) { heading += "\(limit)\n\n" }
            return heading
        }
        if !receipt.operations.isEmpty || receipt.incompleteSectionTotals?[.changes] != nil {
            md += sectionHeading(.changes, "Changes")
            for g in ReceiptChanges.groups(receipt.operations, eligibility: [:]) {
                md += "### \(g.label)\n\n`\(g.path)` · \(g.meta)\n\n"
                for r in g.rows { md += "- \(r.name)" + (r.note.map { " — \($0)" } ?? "") + "\n" }
                md += "\n"
            }
        }
        if !receipt.commands.isEmpty || receipt.incompleteSectionTotals?[.commands] != nil {
            md += sectionHeading(.commands, "Commands")
            for c in receipt.commands { md += "- `\(c.command)` — \(ReceiptCommandLine(c).meta)\n" }
        }
        if !receipt.approvals.isEmpty || receipt.incompleteSectionTotals?[.approvals] != nil {
            md += sectionHeading(.approvals, "Approvals")
            for a in receipt.approvals {
                let line = ReceiptApprovalLine(a)
                md += "- \(line.riskLabel) · \(a.what) — \(line.result) · \(clock.time(a.at))\n"
            }
        }
        if !receipt.created.isEmpty || receipt.incompleteSectionTotals?[.created] != nil {
            md += sectionHeading(.created, "Created")
            for c in receipt.created { md += "- \(c.name) — \(c.location) · \(c.detail)\n" }
        }
        md += "\n## Usage\n\n"
        for row in ReceiptUsage.rows(receipt, capabilities: capabilities, clock: clock) {
            md += "- \(row.key): \(row.value)\n"
        }
        markdown = md
    }
}

// MARK: - Actions (wired by T13)

/// Everything a receipt can ask the app to do. Each is optional: a control whose closure
/// is nil isn't shown (or is disabled), so the receipt never offers what can't happen.
/// Undo is not here: it always goes through `Journal` → `UndoBackend` (CONFLICTS C9).
struct ReceiptActions {
    /// Retry / Resume / Run Again. Return true when the run was handed on; the receipt then
    /// confirms with the way forward's message.
    var wayForward: (@MainActor (ReceiptWayForward) -> Bool)?
    /// "Open in Terminal Tab".
    var openInTerminal: (@MainActor (String) -> Void)?
    /// Created › "Open".
    var openCreated: (@MainActor (CreatedItem) -> Void)?
    /// Export as Markdown / PDF and Share. Copy Summary is done in place. Returns the
    /// confirmation to show ("Saved … to ~/Documents."), or nil when cancelled.
    var shareExport: (@MainActor (ReceiptShareKind, ReceiptExportText) async -> String?)?
    /// After an undo changed the receipt (status, outcome, sentence).
    var undoCompleted: (@MainActor (TaskReceipt) -> Void)?
    /// Panel window button and notification "View Receipt".
    var openWindow: (@MainActor () -> Void)?
    /// Notification close (and auto-hide).
    var dismiss: (@MainActor () -> Void)?
    /// Task History row.
    var selectHistoryItem: (@MainActor (UUID) -> Void)?
    /// Window title bar Timeline / Terminal / Receipt.
    var selectWindowTab: (@MainActor (ReceiptWindowTab) -> Void)?

    init(wayForward: (@MainActor (ReceiptWayForward) -> Bool)? = nil,
         openInTerminal: (@MainActor (String) -> Void)? = nil,
         openCreated: (@MainActor (CreatedItem) -> Void)? = nil,
         shareExport: (@MainActor (ReceiptShareKind, ReceiptExportText) async -> String?)? = nil,
         undoCompleted: (@MainActor (TaskReceipt) -> Void)? = nil,
         openWindow: (@MainActor () -> Void)? = nil,
         dismiss: (@MainActor () -> Void)? = nil,
         selectHistoryItem: (@MainActor (UUID) -> Void)? = nil,
         selectWindowTab: (@MainActor (ReceiptWindowTab) -> Void)? = nil) {
        self.wayForward = wayForward
        self.openInTerminal = openInTerminal
        self.openCreated = openCreated
        self.shareExport = shareExport
        self.undoCompleted = undoCompleted
        self.openWindow = openWindow
        self.dismiss = dismiss
        self.selectHistoryItem = selectHistoryItem
        self.selectWindowTab = selectWindowTab
    }
}

enum ReceiptWindowTab: String, Hashable, Sendable, CaseIterable {
    case timeline, terminal, receipt

    var title: String {
        switch self {
        case .timeline: return "Timeline"
        case .terminal: return "Terminal"
        case .receipt: return "Receipt"
        }
    }
}

// MARK: - Notification timing

enum ReceiptNotificationTiming {
    /// Hides after 8 s when all OK (shared-rules interaction constants).
    static let autoHideAfter: TimeInterval = 8

    /// Stays until dismissed when something needs attention.
    static func autoHides(_ receipt: TaskReceipt) -> Bool {
        switch receipt.outcome {
        case .succeeded, .undone: return receipt.outcome == .undone || receipt.problems.isEmpty
        case .partlySucceeded, .failed, .stoppedByYou: return false
        }
    }

    static func caption(autoHides: Bool) -> String {
        autoHides
            ? "Hides after 8 seconds unless you hover over it. Also saved to Task History."
            : "Stays until you dismiss it, because something needs your attention. Also saved to Task History."
    }
}
