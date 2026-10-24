import Foundation
import Testing
@testable import AIAgentApp

// Copy and rules from reference/Receipt.copy.md / Receipt.logic.md (variant b).

@Suite("T10 Receipt presentation")
@MainActor
struct ReceiptPresentationTests {
    private func receipt(_ outcome: TaskOutcome) -> TaskReceipt {
        RedesignFixtures.tidyDownloadsReceipt(outcome)
    }

    private func allEligible(_ r: TaskReceipt) -> [FileOperation.ID: UndoEligibility] {
        Dictionary(uniqueKeysWithValues: r.operations.filter { $0.status == .done }.map { ($0.id, UndoEligibility.canUndo) })
    }

    @Test func outcomeLabelsIconsAndTones() {
        let expected: [(TaskOutcome, String, IconKey)] = [
            (.succeeded, "Succeeded", .ok), (.partlySucceeded, "Partly Succeeded", .warn),
            (.failed, "Failed", .fail), (.stoppedByYou, "Stopped by You", .hand), (.undone, "Undone", .undo),
        ]
        for (outcome, label, icon) in expected {
            let style = ReceiptOutcomeStyle(outcome: outcome)
            #expect(style.label == label)
            #expect(style.caps == label.uppercased())
            #expect(style.icon == icon)
        }
        #expect(ReceiptOutcomeStyle(outcome: .succeeded).token == \ThemePalette.success)
        #expect(ReceiptOutcomeStyle(outcome: .stoppedByYou).token == \ThemePalette.statusIdle)
        #expect(ReceiptOutcomeStyle(outcome: .undone).token == \ThemePalette.primaryBlue)
    }

    @Test func groupsByDestinationFolderInOrder() {
        let r = receipt(.succeeded)
        let groups = ReceiptChanges.groups(r.operations, eligibility: allEligible(r))
        #expect(groups.map(\.label) == ["Invoices", "Screenshots", "PHYS 210", "Imports", "Renamed in Place", "Moved to Trash"])
        #expect(groups.map(\.path) == ["~/Documents/Invoices", "~/Pictures/Screenshots/2026-10", "~/Documents/PHYS 210",
                                       "~/Pictures/Imports", "~/Downloads", "Recoverable until you empty the Trash"])
        #expect(groups.map(\.meta) == ["12 moved", "17 moved", "8 moved", "4 moved", "6 renamed", "1 trashed"])
        #expect(groups[0].groupUndoLabel == "Undo 12")
        #expect(groups[2].groupUndoLabel == "Undo 7")      // Lab-report-draft.pdf moved since
        #expect(groups[5].showsGroupUndo == false)          // one row: per-file Put Back only
        #expect(groups[0].moreLabel(expanded: false) == "Show All 12")
        #expect(groups[0].moreLabel(expanded: true) == "Show Fewer")
        #expect(groups[0].shownRows(expanded: false).count == 3)
    }

    @Test func partlySucceededMetaAndProblemRowsFirst() {
        let r = receipt(.partlySucceeded)
        let groups = ReceiptChanges.groups(r.operations, eligibility: allEligible(r))
        let shots = groups[1]
        #expect(shots.meta == "15 moved · 2 skipped")
        #expect(shots.rows[0].note == "Skipped: open in Preview")
        #expect(shots.rows[0].noteTone == .warn)
        #expect(groups[0].meta == "11 moved · 1 skipped")
        #expect(groups[0].rows[0].note == "Skipped: file is locked")
        let trash = groups.last
        #expect(trash?.meta == "Kept in ~/Downloads")
        #expect(trash?.rows.first?.note == "Kept: you denied Move to Trash")
        #expect(trash?.rows.first?.trailing == ReceiptChangeRow.Trailing.none)
    }

    @Test func rowNotesAndButtons() {
        let r = receipt(.succeeded)
        let groups = ReceiptChanges.groups(r.operations, eligibility: allEligible(r))
        let renamed = groups[4].rows[0]
        #expect(renamed.name == "Lease renewal 2026.pdf")
        #expect(renamed.note == "was document(3).pdf")
        #expect(renamed.trailing == .undo("Undo"))
        let trashed = groups[5].rows[0]
        #expect(trashed.name == "Zoom-installer.dmg")
        #expect(trashed.note == "from ~/Downloads")
        #expect(trashed.trailing == .undo("Put Back"))
        let moved = groups[2].rows[0]
        #expect(moved.name == "Lab-report-draft.pdf")
        #expect(moved.note == "Can't undo: you moved it after this task")
        #expect(moved.trailing == .none)
    }

    @Test func undoneRowsReadReversed() {
        let r = receipt(.undone)
        let groups = ReceiptChanges.groups(r.operations, eligibility: [:])
        #expect(groups[0].meta == "12 moved · 12 undone")
        #expect(groups[0].rows[0].note == "Back in ~/Downloads")
        #expect(groups[2].meta == "8 moved · 7 undone")
        #expect(groups[4].rows[0].note == "Name restored (document(3).pdf)")
        #expect(groups[5].rows[0].note == "Put back in ~/Downloads")
        #expect(groups.allSatisfy { !$0.showsGroupUndo })
    }

    @Test func backendRefusalReadsCantUndoWithReason() {
        let r = receipt(.succeeded)
        let reason = UnavailableUndoBackend.reason
        let refused = Dictionary(uniqueKeysWithValues: r.operations.filter { $0.status == .done }
            .map { ($0.id, UndoEligibility.cantUndo(reason: reason)) })
        let groups = ReceiptChanges.groups(r.operations, eligibility: refused)
        #expect(groups.allSatisfy { $0.undoable.isEmpty && !$0.showsGroupUndo })
        #expect(groups[0].rows[0].trailing == .cantUndo(reason: reason))
        #expect(ReceiptChanges.sharedCantUndoReason(r.operations, eligibility: refused) == reason)
        #expect(ReceiptChanges.sharedCantUndoReason(r.operations, eligibility: [:]) == nil)
    }

    @Test func wayForwardPerOutcome() {
        #expect(ReceiptWayForward.forReceipt(receipt(.succeeded)) == nil)
        #expect(ReceiptWayForward.forReceipt(receipt(.partlySucceeded))?.label == "Retry 3 Skipped")
        #expect(ReceiptWayForward.forReceipt(receipt(.failed))?.label == "Retry from Step 4")
        #expect(ReceiptWayForward.forReceipt(receipt(.stoppedByYou))?.label == "Resume from Step 4")
        #expect(ReceiptWayForward.forReceipt(receipt(.undone))?.label == "Run Again")
        #expect(ReceiptWayForward.retrySkipped(count: 3).startedMessage == "Retrying the 3 skipped files in a new run.")
        #expect(ReceiptWayForward.resumeFromStep(4).startedMessage == "Resuming from step 4 with the same approved plan.")
        #expect(ReceiptWayForward.runAgain.startedMessage == "Started a new run in the panel. It will ask for approval again.")
        #expect(ReceiptWayForward.retryFromStep(4).icon == .retry)
        #expect(ReceiptWayForward.runAgain.icon == .play)
    }

    @Test func commandLinesMatchCopy() {
        func metas(_ o: TaskOutcome) -> [String] { receipt(o).commands.map { ReceiptCommandLine($0).meta } }
        #expect(metas(.succeeded) == ["exit 0 · 0.3s · 48 files", "exit 0 · 1.1s", "exit 0 · 4.2s", "exit 0 · 0.6s"])
        #expect(metas(.partlySucceeded) == ["exit 0 · 0.3s · 48 files", "exit 0 · 1.1s",
                                            "exit 1 · 3 files failed · 4.6s", "Denied by you · not run"])
        #expect(metas(.failed).last == "exit 1 · Operation not permitted · 1.9s")
        #expect(metas(.stoppedByYou).last == "Stopped by you · 2.4s")
        #expect(ReceiptCommandLine(receipt(.failed).commands[2]).tone == .danger)
        #expect(ReceiptCommandLine(receipt(.succeeded).commands[0]).usesInk == false)
    }

    @Test func approvalLinesAreRiskColorLabelAndIcon() {
        let lines = receipt(.succeeded).approvals.map(ReceiptApprovalLine.init)
        #expect(lines.map(\.result) == ["Approved with Touch ID", "Allowed with Touch ID"])
        #expect(lines.allSatisfy { $0.riskLabel == "HIGH" && $0.icon == .fp && $0.allowed })
        let denied = ReceiptApprovalLine(receipt(.partlySucceeded).approvals[1])
        #expect(denied.result == "Denied")
        #expect(denied.icon == .minus)
        #expect(!denied.allowed)
        // Risk is never colour alone: label + icon + colour from RiskStyle.
        let risk = RiskStyle(Risk.high)
        #expect(risk.level == .high)
    }

    @Test func usageRowsFromFixture() {
        let rows = ReceiptUsage.rows(receipt(.succeeded), capabilities: .preview, clock: .fixture)
        #expect(rows.map(\.key) == ["Model", "Tokens", "Time", "Steps", "Mode", "Started"])
        #expect(rows.map(\.value) == ["Gemini 2.5 Pro", "18,420 (14,906 in · 3,514 out)", "2m 14s · 10:40–10:42",
                                      "6 of 6", "Plan, Deep Think off", "Today 10:40"])
        let failed = ReceiptUsage.rows(receipt(.failed), capabilities: .preview, clock: .fixture)
        #expect(failed[2].value == "1m 02s · 10:40–10:41")
        #expect(failed[3].value == "4 of 6")
    }

    @Test func usageIsHonestlyUnavailableLive() {
        let rows = ReceiptUsage.rows(receipt(.succeeded), capabilities: .live, clock: .fixture)
        #expect(!rows.contains { $0.key == "Tokens" || $0.key == "Model" })
        #expect(rows.last == ReceiptUsageRow(key: "Model and Tokens", value: ReceiptUsage.unavailableText))
        #expect(ReceiptCapabilities.live.usageAvailable == false)
        let line = ReceiptUsage.line(receipt(.succeeded), capabilities: .live, clock: .fixture)
        #expect(line == "2m 14s")
    }

    @Test func undoAllConfirmCopy() {
        let r = receipt(.succeeded)
        let undoable = r.operations.filter { $0.status == .done }
        #expect(ReceiptUndoCopy.confirmTitle(47) == "Undo 47 changes?")
        #expect(ReceiptUndoCopy.confirmTitle(1) == "Undo 1 change?")
        #expect(ReceiptUndoCopy.confirmButton(47) == "Undo 47")
        #expect(ReceiptUndoCopy.busy(47) == "Undoing 47 changes…")
        #expect(ReceiptUndoCopy.confirmBody(undoable: undoable, all: r.operations, noteCount: 1)
            == "Files go back to where they were before this task, and Zoom-installer.dmg is put back from the Trash. Lab-report-draft.pdf stays where you moved it. The note stays.")
    }

    @Test func summaryAndMarkdown() {
        let text = ReceiptExportText(receipt(.succeeded), capabilities: .preview, clock: .fixture)
        #expect(text.summary == """
            Tidy Downloads · Succeeded
            Moved 41 files into 4 folders, renamed 6 and moved 1 installer to the Trash. Saved the sorting rules as a note.
            Gemini 2.5 Pro · 18,420 tokens (14,906 in · 3,514 out) · 2m 14s · Plan mode
            """)
        #expect(text.suggestedName == "Tidy Downloads receipt")
        #expect(text.markdown.hasPrefix("# Tidy Downloads\n\n**Succeeded**\n\n"))
        #expect(text.markdown.contains("## Commands"))
        #expect(ReceiptShareKind.allCases.map(\.label) == ["Copy Summary", "Export as Markdown…", "Export as PDF…", "Share…"])
    }

    @Test func notificationTiming() {
        #expect(ReceiptNotificationTiming.autoHideAfter == 8)
        #expect(ReceiptNotificationTiming.autoHides(receipt(.succeeded)))
        #expect(ReceiptNotificationTiming.autoHides(receipt(.undone)))
        #expect(!ReceiptNotificationTiming.autoHides(receipt(.partlySucceeded)))
        #expect(!ReceiptNotificationTiming.autoHides(receipt(.failed)))
        #expect(!ReceiptNotificationTiming.autoHides(receipt(.stoppedByYou)))
        #expect(ReceiptNotificationTiming.caption(autoHides: true)
            == "Hides after 8 seconds unless you hover over it. Also saved to Task History.")
        #expect(ReceiptNotificationTiming.caption(autoHides: false)
            == "Stays until you dismiss it, because something needs your attention. Also saved to Task History.")
    }

    @Test func durations() {
        #expect(ReceiptFormat.duration(134) == "2m 14s")
        #expect(ReceiptFormat.duration(62) == "1m 02s")
        #expect(ReceiptFormat.duration(48) == "48s")
        #expect(ReceiptFormat.commandDuration(0.3) == "0.3s")
    }

    @Test func undoConfirmButtonsAreEqualWithEscCancelAndNoDefault() {
        let items = ReceiptUndoConfirm.items(count: 47, cancel: {}, confirm: {})
        #expect(items.map(\.title) == ["Cancel", "Undo 47"])
        #expect(EqualButtonRow.keyBinding(for: items[0], in: items, escapeTriggersDeny: true) == .cancelAction)
        #expect(EqualButtonRow.keyBinding(for: items[1], in: items, escapeTriggersDeny: true) == nil)
        #expect(items.allSatisfy { !EqualButtonRow.isFocusable($0, allowsKeyboardActivation: false) })
        #expect(ReceiptUndoConfirm.items(count: 0, cancel: {}, confirm: {})[1].isEnabled == false)
    }
}
