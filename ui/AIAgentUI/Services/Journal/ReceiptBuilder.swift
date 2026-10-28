//
//  ReceiptBuilder.swift
//  AIAgentUI
//
//  Builds the receipt's one sentence and outcome from journal facts ONLY: operation kinds,
//  statuses, counts and paths. Never from model text. Pure: same facts, same sentence.
//
//  Grammar (contracts/models.md, reference/Receipt.copy.md):
//    succeeded        Moved {n} files into {f} folders, renamed {r} and moved {t} installer to the Trash. Saved the sorting rules as a note.
//    partlySucceeded  Moved {n} files into {f} folders and renamed {r}. Skipped {s} files and kept {k} installer.
//    failed           Moved {n} invoices, then lost access to {path} at step {i}. The other {m} files weren’t touched.
//    stoppedByYou     You stopped at step {i}. Moved {n} files; the other {m} weren’t touched.
//    undone           You undid this task {when}. {u} of {d} changes are reversed[; {c} file had moved since]. The note stays.
//
//  Nouns come from paths, not words: installers by extension (.dmg, .pkg, …); a set of
//  operations that all land in one folder named like a plural ("Invoices") takes that
//  folder's name; anything else is "file(s)". Lists are joined with `ListFormatter` pinned
//  to English (the copy is English; a serial comma or another language's "and" would
//  change verbatim copy). Times use the owner's locale and calendar.
//

import Foundation

/// What the backend's journal says about one task.
struct ReceiptFacts: Hashable, Sendable {
    enum Failure: Hashable, Sendable {
        /// The task lost access to `path` (Full Disk Access turned off, volume gone…).
        case lostAccess(path: String, step: Int)
        /// A step failed for another reason.
        case stepFailed(step: Int)
    }

    var operations: [FileOperation]
    /// How many changes the approved plan had (for "the other {m} weren’t touched").
    var plannedChangeCount: Int
    var failure: Failure?
    var stoppedAtStep: Int?
    /// When the owner undid the task (undo outcome).
    var undoneAt: Date?
    /// Notes only (`CreatedItem.kind == .note`): "Saved … as a note." / "The note stays."
    /// Use `ReceiptBuilder.noteCount(in:)` to count them from `TaskReceipt.created`.
    var createdNoteCount: Int
    /// Fixed, app-owned phrase for a saved note ("the sorting rules"), e.g. from a task
    /// template. Never model output. Nil → "Saved 1 note."
    var savedNoteSubject: String?
    /// The host's counts, when the backend listed fewer operations than it counted: the
    /// sentence's numbers then come from these (noun "file(s)").
    var countsOverride: ReceiptCounts?

    init(operations: [FileOperation],
         plannedChangeCount: Int,
         failure: Failure? = nil,
         stoppedAtStep: Int? = nil,
         undoneAt: Date? = nil,
         createdNoteCount: Int = 0,
         savedNoteSubject: String? = nil,
         countsOverride: ReceiptCounts? = nil) {
        self.operations = operations
        self.plannedChangeCount = plannedChangeCount
        self.failure = failure
        self.stoppedAtStep = stoppedAtStep
        self.undoneAt = undoneAt
        self.createdNoteCount = createdNoteCount
        self.savedNoteSubject = savedNoteSubject
        self.countsOverride = countsOverride
    }
}

struct ReceiptBuilder: Sendable {
    let now: Date
    let calendar: Calendar
    let locale: Locale

    /// `locale` and `calendar` only affect times ("at 10:51"); lists are always English.
    init(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso"]

    /// How many created items are notes. Folders and files never read as "The note stays."
    static func noteCount(in created: [CreatedItem]) -> Int {
        created.filter { $0.kind == .note }.count
    }

    // MARK: Receipt

    func receipt(id: UUID,
                 title: String,
                 facts: ReceiptFacts,
                 problems: [Problem] = [],
                 commands: [CommandRecord] = [],
                 approvals: [ApprovalRecord] = [],
                 created: [CreatedItem] = [],
                 usage: Usage,
                 startedAt: Date,
                 endedAt: Date?,
                 outcome given: TaskOutcome? = nil) -> TaskReceipt {
        TaskReceipt(id: id,
                    title: title,
                    outcome: given ?? outcome(for: facts),
                    sentence: sentence(for: facts, outcome: given),
                    problems: problems,
                    operations: facts.operations,
                    commands: commands,
                    approvals: approvals,
                    created: created,
                    usage: usage,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    undoneAt: facts.undoneAt)
    }

    // MARK: Outcome

    func outcome(for facts: ReceiptFacts) -> TaskOutcome {
        let ops = facts.operations
        let undone = ops.filter { $0.status == .undone }.count
        let stillDone = ops.filter { $0.status == .done }.count
        if facts.undoneAt != nil || (undone > 0 && stillDone == 0) { return .undone }
        if facts.failure != nil { return .failed }
        if facts.stoppedAtStep != nil { return .stoppedByYou }
        if ops.contains(where: { [.skipped, .locked, .kept].contains($0.status) }) { return .partlySucceeded }
        return .succeeded
    }

    // MARK: Sentence

    /// `outcome`: the host's, when it has one (it wins over the one computed from the facts).
    func sentence(for facts: ReceiptFacts, outcome given: TaskOutcome? = nil) -> String {
        let performed = facts.operations.filter { [.done, .cantUndo, .undone].contains($0.status) }
        switch given ?? outcome(for: facts) {
        case .succeeded:
            return join([changesSentence(performed, withFolders: true, facts: facts), savedSentence(facts)])
        case .partlySucceeded:
            let problems: String?
            if let counts = facts.countsOverride {
                problems = clauseList([
                    counts.skipped + counts.locked > 0 ? "skipped " + Self.files(counts.skipped + counts.locked) : nil,
                    counts.kept > 0 ? "kept " + Self.files(counts.kept) : nil,
                ])
            } else {
                problems = clauseList([
                    countClause("skipped", facts.operations.filter { $0.status == .skipped || $0.status == .locked }),
                    countClause("kept", facts.operations.filter { $0.status == .kept }),
                ])
            }
            return join([changesSentence(performed, withFolders: true, facts: facts), problems.map { capitalized($0) + "." }])
        case .failed:
            return failedSentence(facts, performed: performed)
        case .stoppedByYou:
            return stoppedSentence(facts, performed: performed)
        case .undone:
            return undoneSentence(facts, performed: performed)
        }
    }

    private func failedSentence(_ facts: ReceiptFacts, performed: [FileOperation]) -> String {
        let what: String
        switch facts.failure {
        case .lostAccess(let path, let step)?: what = "lost access to \(path) at step \(step)"
        case .stepFailed(let step)?: what = "step \(step) failed"
        case nil: what = "failed"
        }
        let first: String
        if let changes = clauseList(clauses(performed, withFolders: false, facts: facts)) {
            first = capitalized(changes) + ", then " + what + "."
        } else {
            first = capitalized(what) + "."
        }
        let others = facts.plannedChangeCount - performedCount(performed, facts)
        let second: String? = others > 0
            ? (others == 1 ? "The other file wasn’t touched." : "The other \(others) files weren’t touched.")
            : nil
        return join([first, second])
    }

    private func stoppedSentence(_ facts: ReceiptFacts, performed: [FileOperation]) -> String {
        let first = facts.stoppedAtStep.map { "You stopped at step \($0)." } ?? "You stopped this task."
        let others = facts.plannedChangeCount - performedCount(performed, facts)
        guard let changes = clauseList(clauses(performed, withFolders: false, facts: facts)) else {
            return join([first, "Nothing was changed."])
        }
        let tail = others > 0 ? (others == 1 ? "; the other one wasn’t touched" : "; the other \(others) weren’t touched") : ""
        return join([first, capitalized(changes) + tail + "."])
    }

    private func undoneSentence(_ facts: ReceiptFacts, performed: [FileOperation]) -> String {
        let first = facts.undoneAt.map { "You undid this task \(when($0))." } ?? "You undid this task."
        let total = performed.count
        let reversed = performed.filter { $0.status == .undone }.count
        let kept = performed.filter { $0.status == .cantUndo }
        var second = total == 1
            ? "\(reversed) of 1 change is reversed"
            : "\(reversed) of \(total) changes are reversed"
        if !kept.isEmpty {
            // Honest copy: only a change that moved afterwards "had moved since"; an expired or
            // occupied one simply couldn't be undone.
            if kept.allSatisfy({ $0.undo?.reason == nil || $0.undo?.reason == .changed }) {
                second += kept.count == 1 ? "; 1 file had moved since" : "; \(kept.count) files had moved since"
            } else {
                second += "; \(kept.count) couldn\u{2019}t be undone"
            }
        }
        let note: String? = facts.createdNoteCount == 0 ? nil
            : facts.createdNoteCount == 1 ? "The note stays." : "The notes stay."
        return join([first, second + ".", note])
    }

    private func changesSentence(_ performed: [FileOperation], withFolders: Bool, facts: ReceiptFacts) -> String {
        guard let list = clauseList(clauses(performed, withFolders: withFolders, facts: facts)) else {
            return "Nothing was changed."
        }
        return capitalized(list) + "."
    }

    private func savedSentence(_ facts: ReceiptFacts) -> String? {
        guard facts.createdNoteCount > 0 else { return nil }
        if facts.createdNoteCount == 1, let subject = facts.savedNoteSubject, !subject.isEmpty {
            return "Saved \(subject) as a note."
        }
        return facts.createdNoteCount == 1 ? "Saved 1 note." : "Saved \(facts.createdNoteCount) notes."
    }

    // MARK: Clauses

    /// The change clauses: from the host's counts when the operations list was truncated.
    private func clauses(_ performed: [FileOperation], withFolders: Bool, facts: ReceiptFacts) -> [String] {
        guard let counts = facts.countsOverride else { return changeClauses(performed, withFolders: withFolders) }
        var clauses: [String] = []
        if counts.moved > 0 {
            var clause = "moved " + Self.files(counts.moved)
            if withFolders, counts.folders > 0 { clause += " into \(counts.folders) " + (counts.folders == 1 ? "folder" : "folders") }
            clauses.append(clause)
        }
        if counts.renamed > 0 { clauses.append("renamed \(counts.renamed)") }
        if counts.copied > 0 { clauses.append("copied " + Self.files(counts.copied)) }
        if counts.created > 0 { clauses.append("created " + Self.files(counts.created)) }
        if counts.trashed > 0 { clauses.append("moved " + Self.files(counts.trashed) + " to the Trash") }
        return clauses
    }

    private func performedCount(_ performed: [FileOperation], _ facts: ReceiptFacts) -> Int {
        facts.countsOverride?.performed ?? performed.count
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// moved … into {f} folders · renamed {r} · copied … · created … · moved … to the Trash
    func changeClauses(_ performed: [FileOperation], withFolders: Bool) -> [String] {
        var clauses: [String] = []
        let moves = performed.filter { $0.kind == .move }
        if !moves.isEmpty {
            var clause = "moved " + counted(moves)
            if withFolders {
                let folders = Set(moves.map { Self.parent(of: $0.destination) }).count
                clause += " into \(folders) " + (folders == 1 ? "folder" : "folders")
            }
            clauses.append(clause)
        }
        let renames = performed.filter { $0.kind == .rename }
        if !renames.isEmpty { clauses.append("renamed \(renames.count)") }
        if let copied = countClause("copied", performed.filter { $0.kind == .copy }) { clauses.append(copied) }
        if let created = countClause("created", performed.filter { $0.kind == .create }) { clauses.append(created) }
        let trashed = performed.filter { $0.kind == .trash }
        if !trashed.isEmpty { clauses.append("moved " + counted(trashed) + " to the Trash") }
        return clauses
    }

    private func countClause(_ verb: String, _ ops: [FileOperation]) -> String? {
        ops.isEmpty ? nil : verb + " " + counted(ops)
    }

    /// "12 invoices", "1 installer", "3 files".
    func counted(_ ops: [FileOperation]) -> String {
        let noun = Self.noun(for: ops)
        return "\(ops.count) " + (ops.count == 1 ? noun.singular : noun.plural)
    }

    static func noun(for ops: [FileOperation]) -> (singular: String, plural: String) {
        let names = ops.map { ($0.source as NSString).lastPathComponent }
        if !names.isEmpty, names.allSatisfy({ installerExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            return ("installer", "installers")
        }
        let folders = Set(ops.filter { $0.kind == .move || $0.kind == .copy }.map { parent(of: $0.destination) })
        if ops.allSatisfy({ $0.kind == .move || $0.kind == .copy }), folders.count == 1, let folder = folders.first {
            let name = (folder as NSString).lastPathComponent
            let lower = name.lowercased()
            if lower.count > 2, lower.hasSuffix("s"), !lower.hasSuffix("ss"),
               lower.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }) {
                return (String(lower.dropLast()), lower)
            }
        }
        return ("file", "files")
    }

    static func parent(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    // MARK: Text helpers

    /// "a, b and c" — English list, no serial comma (the receipt copy).
    func clauseList(_ items: [String?]) -> String? {
        let parts = items.compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let formatter = ListFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        return formatter.string(from: parts) ?? parts.joined(separator: ", ")
    }

    private func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    private func join(_ sentences: [String?]) -> String {
        sentences.compactMap { $0 }.joined(separator: " ")
    }

    /// "just now" (under a minute), "at 10:51" (today), "on 19 Oct" (earlier).
    func when(_ date: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed >= 0 && elapsed < 60 { return "just now" }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return "at " + date.formatted(style.hour().minute())
        }
        return "on " + date.formatted(style.day().month(.abbreviated))
    }
}
