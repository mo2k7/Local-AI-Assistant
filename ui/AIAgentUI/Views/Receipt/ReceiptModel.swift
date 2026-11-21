//
//  ReceiptModel.swift
//  AIAgentUI
//
//  T10 · Task receipt. The state behind one receipt on screen: which tab, Show Details,
//  the Undo All confirm, and the backend's undo answers. Undo always goes through T01's
//  `Journal` → `UndoBackend` (CONFLICTS C9): Swift never moves a file, and a row reads
//  "Can't undo" with the backend's reason when a change is unavailable. The
//  backend's undo window decides.
//
//  When an undo reverses every change that can be reversed, the outcome and sentence are
//  rebuilt by `ReceiptBuilder` from the journal facts (never written here).
//

import Foundation
import Observation
#if os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class ReceiptModel {
    /// How long a confirmation line stays (Receipt.logic.md `say`: 2.6 s). Presentation only.
    static let flashDuration: Duration = .milliseconds(2600)

    private(set) var receipt: TaskReceipt
    private var checkGeneration = UUID()
    /// The backend's answer per still-done operation. Missing = not asked yet.
    private(set) var eligibility: [FileOperation.ID: UndoEligibility] = [:]
    /// When the owner undid the task: the receipt's `undoneAt` (from the backend, or the
    /// moment this view's undo finished).
    var undoneAt: Date? { receipt.undoneAt }
    /// True once an undo in this view flipped the receipt to Undone.
    private(set) var undoneHere = false

    var tab: ReceiptSection = .changes
    var showsDetails = false
    var expandedGroups: Set<String> = []
    var isShareMenuOpen = false
    var isConfirmingUndoAll = false
    private(set) var isUndoing = false
    private(set) var undoingCount = 0
    private(set) var flash: String?
    private(set) var flashID = UUID()

    let journal: Journal
    let capabilities: ReceiptCapabilities
    let clock: ReceiptClock
    var onReceiptChanged: (@MainActor (TaskReceipt) -> Void)?

    init(receipt: TaskReceipt,
         journal: Journal,
         capabilities: ReceiptCapabilities = .live,
         clock: ReceiptClock = .live) {
        self.receipt = receipt
        self.journal = journal
        self.capabilities = capabilities
        self.clock = clock
        journal.merge(receipt.operations, toTask: receipt.id)
    }

    /// A newer copy of the same receipt from the backend.
    func replace(_ newer: TaskReceipt) {
        guard newer != receipt else { return }
        checkGeneration = UUID()
        eligibility.removeAll()
        if receipt.id != newer.id {
            isConfirmingUndoAll = false
            undoneHere = false
        }
        receipt = newer
        journal.merge(newer.operations, toTask: newer.id)
    }

    // MARK: Derived

    var style: ReceiptOutcomeStyle { ReceiptOutcomeStyle(outcome: receipt.outcome) }

    var groups: [ReceiptChangeGroup] { ReceiptChanges.groups(receipt.operations, eligibility: eligibility) }

    var changedCount: Int { receipt.counts?.performed ?? ReceiptChanges.changedCount(receipt.operations) }

    var undoneCount: Int { receipt.operations.filter { $0.status == .undone }.count }

    /// Every operation the backend says it can still undo.
    var undoable: [FileOperation] {
        receipt.operations.filter { op in
            guard op.status == .done, let answer = eligibility[op.id] else { return false }
            return answer == .canUndo
        }
    }

    var sharedCantUndoReason: String? {
        ReceiptChanges.sharedCantUndoReason(receipt.operations, eligibility: eligibility)
    }

    var wayForward: ReceiptWayForward? { ReceiptWayForward.forReceipt(receipt) }

    /// Changes · Commands · Approvals · [Created] · Usage, each with its quieter count.
    var tabs: [(section: ReceiptSection, title: String, count: String?)] {
        let totals = receipt.incompleteSectionTotals ?? [:]
        var list: [(ReceiptSection, String, String?)] = [
            (.changes, "Changes", "\(changedCount)"),
            (.commands, "Commands", "\(totals[.commands] ?? receipt.commands.count)"),
            (.approvals, "Approvals", "\(totals[.approvals] ?? receipt.approvals.count)"),
        ]
        let created = totals[.created] ?? receipt.created.count
        if created > 0 { list.append((.created, "Created", "\(created)")) }
        list.append((.usage, "Usage", nil))
        return list.map { (section: $0.0, title: $0.1, count: $0.2) }
    }

    /// The tab on screen (Created falls back to Changes when there's nothing created).
    var visibleTab: ReceiptSection {
        tabs.contains { $0.section == tab } ? tab : .changes
    }

    /// "10:42 · 2m 14s", "Undone 10:51 · 2m 14s", "Undone just now · 2m 14s".
    var whenLine: String {
        let duration = ReceiptUsage.taskDuration(receipt, capabilities: capabilities)
        let lead: String?
        if receipt.outcome == .undone {
            if let undoneAt {
                let elapsed = clock.now().timeIntervalSince(undoneAt)
                lead = elapsed >= 0 && elapsed < 60 ? "Undone just now" : "Undone \(clock.time(undoneAt))"
            } else {
                lead = "Undone"
            }
        } else {
            lead = receipt.endedAt.map(clock.time)
        }
        return [lead, duration].compactMap { $0 }.joined(separator: " · ")
    }

    var problems: [Problem] { receipt.problems }

    var createdDetail: (CreatedItem) -> String {
        let undone = undoneHere
        return { item in undone ? "Kept when you undid the task" : item.detail }
    }

    var exportText: ReceiptExportText { ReceiptExportText(receipt, capabilities: capabilities, clock: clock) }

    var usageRows: [ReceiptUsageRow] { ReceiptUsage.rows(receipt, capabilities: capabilities, clock: clock) }

    var confirmTitle: String { ReceiptUndoCopy.confirmTitle(undoable.count) }
    var confirmBody: String {
        ReceiptUndoCopy.confirmBody(undoable: undoable, all: receipt.operations,
                                    noteCount: ReceiptBuilder.noteCount(in: receipt.created))
    }

    // MARK: Undo eligibility

    /// Asks the backend about every still-done operation.
    func refreshEligibility(afterUndo: Bool = false) async {
        guard afterUndo || receipt.operations.contains(where: { $0.status == .done }) else {
            eligibility.removeAll()
            return
        }
        let generation = UUID()
        checkGeneration = generation
        let check = await journal.check(receipt.operations, inTask: receipt.id)
        guard generation == checkGeneration, !Task.isCancelled else { return }
        if let newer = check.receipt { receipt = newer }
        eligibility = check.answers
    }

    // MARK: Undo

    func undo(_ operations: [FileOperation]) async {
        let taskID = receipt.id
        let eligibleIDs = Set(undoable.map(\.id))
        let targets = operations.filter { eligibleIDs.contains($0.id) }
        guard !targets.isEmpty, !isUndoing else { return }
        isUndoing = true
        undoingCount = targets.count
        defer { isUndoing = false }

        checkGeneration = UUID()
        let results = await journal.undo(targets, inTask: taskID)
        guard receipt.id == taskID else { return }
        var ops = receipt.operations
        var changed = false
        let byID = Dictionary(grouping: results, by: \.operationID)
        var failure: String?
        for index in ops.indices {
            let id = ops[index].id
            guard let matches = byID[id], matches.count == 1, let result = matches.first else { continue }
            switch result.outcome {
            case .undone:
                ops[index].status = .undone
                eligibility[id] = nil
                changed = true
            case .cantUndo(let reason):
                eligibility[id] = .cantUndo(reason: reason)
            case .failed(let reason):
                if failure == nil { failure = reason }
            }
        }
        if let failure { say(failure) }
        if changed { receipt.operations = ops }
        if receipt.wireID != nil {
            // Even a timeout can follow a completed move. Reload the durable result and its
            // authoritative task outcome, including changes outside the displayed page.
            await refreshEligibility(afterUndo: true)
            guard receipt.id == taskID else { return }
            undoneHere = receipt.outcome == .undone
            onReceiptChanged?(receipt)
        } else if changed {
            rebuildIfFullyUndone()
            onReceiptChanged?(receipt)
        }
    }

    func undoAll() async {
        let targets = undoable
        await undo(targets)
        isConfirmingUndoAll = false
    }

    /// Every reversible change is reversed: the outcome and sentence come from the
    /// builder, from the journal facts only.
    private func rebuildIfFullyUndone() {
        let ops = receipt.operations
        guard !ops.contains(where: { $0.status == .done }), ops.contains(where: { $0.status == .undone }) else { return }
        let at = clock.now()
        let facts = ReceiptFacts(operations: ops,
                                 plannedChangeCount: ops.count,
                                 undoneAt: at,
                                 createdNoteCount: ReceiptBuilder.noteCount(in: receipt.created))
        let builder = clock.builder
        receipt.outcome = builder.outcome(for: facts)
        receipt.sentence = builder.sentence(for: facts)
        receipt.undoneAt = at
        undoneHere = true
        if !receipt.problems.contains(where: { $0.kind == .undone }),
           let problem = ReceiptProblems.cantUndoProblem(ops, id: UUID(), step: 0) {
            receipt.problems.append(problem)
        }
    }

    // MARK: Way forward, share

    func perform(_ way: ReceiptWayForward, with handler: (@MainActor (ReceiptWayForward) -> Bool)?) {
        guard let handler, handler(way) else { return }
        say(way.startedMessage)
    }

    func share(_ kind: ReceiptShareKind,
               handler: (@MainActor (ReceiptShareKind, ReceiptExportText) async -> String?)?) async {
        isShareMenuOpen = false
        let text = exportText
        if kind == .copySummary {
            ReceiptPasteboard.copy(text.summary)
            say("Summary copied.")
            return
        }
        guard let handler, let message = await handler(kind, text) else { return }
        say(message)
    }

    func say(_ message: String) {
        flash = message
        let id = UUID()
        flashID = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.flashDuration)
            guard let self, self.flashID == id else { return }
            self.flash = nil
        }
    }
}

/// Copy Summary writes plain text to the general pasteboard (no file is touched).
enum ReceiptPasteboard {
    @MainActor
    static func copy(_ text: String) {
        #if os(macOS)
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        #endif
    }
}
