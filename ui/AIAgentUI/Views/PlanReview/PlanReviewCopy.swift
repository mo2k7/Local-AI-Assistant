//
//  PlanReviewCopy.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): every string the window draws, from
//  reference/PlanReview.copy.md where it is true of the live backend. Lines that would promise
//  something the backend can't do yet (drag, rename, include/exclude, revise, receipts, undo)
//  are replaced with honest copy; each is listed under Deviations in handoff/status/T04.md.
//

import Foundation

enum PlanReviewCopy {
    // Header
    static func title(taskTitle: String?, count: Int) -> String {
        if let taskTitle, !taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ApprovalDisplayText.visible(taskTitle)
        }
        return "Review \(count) \(count == 1 ? "Change" : "Changes")"
    }

    static func subtitle(proposedAt: Date, now: Date) -> String {
        "Plan · " + PlanReviewFormat.proposedAgo(proposedAt, now: now)
    }

    static let steps = ["Clarify", "Discover", "Propose", "Approve", "Apply"]
    static let list = "List"
    static let tree = "Tree"
    static let filterPlaceholder = "Filter by name"

    // Filter bar
    static func chip(_ filter: PlanReviewModel.Filter) -> String {
        switch filter {
        case .all: return "All"
        case .move: return "Moves"
        case .rename: return "Renames"
        case .copy: return "Copies"
        case .trash: return "Trash"
        }
    }

    /// Prototype: "Drag rows onto a folder · ⏎ renames · Space includes or excludes". Drag,
    /// rename and include/exclude have no IPC yet (R4), so the hint names what works.
    static let listHint = "↑ ↓ moves through the changes"
    static let treeHint = "Click a file to find it on both sides"

    // Banner
    static func banner(_ banner: PlanReviewModel.Banner) -> String {
        switch banner {
        case .waitingForAgent:
            return "Nothing is applied yet. Tell the agent to go ahead in the chat. When it asks to apply these changes, Approve turns on here."
        case .cardDiffers:
            return "The agent asked to apply changes that differ from its proposal. The list shows exactly what Approve allows."
        case .cardUnreadable:
            return "The changes in the agent’s request couldn’t be read here. Answer it on the card in the chat, which shows the exact list."
        }
    }
    static let dismiss = "Dismiss"

    // Sidebar
    static let destinations = "Destinations"
    static let allChanges = "All Changes"
    static let needsTouchID = "Needs Touch ID"
    static let allIncluded = "All included"
    /// Prototype: "Drag changes onto a folder to send them there. Double-click a folder to
    /// rename it." Neither has IPC yet (R4); changing the plan goes through the chat.
    static let sidebarFoot = "To change where things go, tell the agent in the chat. It proposes a new plan for you to review."

    // List
    static func shown(_ n: Int) -> String { "\(n) shown" }
    static func noMatch(_ query: String) -> String { "No changes match “\(query)”." }
    static let noneOfType = "No changes of this type here."
    static let folderRoot = "Folder root"

    static func opLabel(_ category: PlanReviewCategory) -> String {
        switch category {
        case .move: return "Move"
        case .rename: return "Move and rename"
        case .copy: return "Copy"
        case .trash: return "Move to Trash"
        }
    }

    /// The row's first line. Prototype Trash rows read "Trash · <reason>" with the reason as the
    /// second line; there is no per-op reason (R4), so Trash rows show the file's name.
    static func afterName(_ change: PlanReviewChange) -> String {
        change.category == .trash ? change.beforeName : change.afterName
    }

    static func secondLine(_ change: PlanReviewChange, rootName: String) -> String {
        let from = "from " + (change.beforeDir.isEmpty ? rootName : change.beforeDir)
        switch change.category {
        case .rename:
            return "was " + change.beforeName + (change.beforeDir.isEmpty ? "" : " · in " + change.beforeDir)
        case .copy:
            return "copy · the original stays in " + rootName
        case .move:
            return from
        case .trash:
            return "Trash · " + from
        }
    }

    // Inspector
    static let include = "Include"
    static let name = "Name"
    static let was = "Was"
    static let folder = "Folder"
    static let before = "Before"
    static let after = "After"
    static let why = "Why"
    static let kind = "Kind"
    static let size = "Size"
    static let modified = "Modified"
    static let ifTaken = "If taken"
    static let inspectorEmpty = "Select a change to see where it comes from and where it goes."
    static let copyAt = "Copy at "

    static func conflict(_ policy: String) -> String? {
        switch policy {
        case "overwrite": return "Replace it; the old one goes to the Trash"
        case "rename": return "Keep both"
        default: return nil
        }
    }

    // Stubs (R4): visible, disabled, and say why.
    static let includeUnavailable = "Leaving out single changes isn’t available yet. To change the plan, tell the agent in the chat."
    static let retargetUnavailable = "Moving a change to another folder isn’t available yet. To change the plan, tell the agent in the chat."
    static let renameUnavailable = "Renaming here isn’t available yet. To change a name, tell the agent in the chat."
    static let reviseUnavailable = "Revising in this window isn’t available yet. Tell the agent what to change in the chat; it proposes a new plan."

    // Footer
    static let highRisk = "High risk"
    static let mediumRisk = "Medium risk"

    static func riskText(high: Bool, trash: Int, overwrites: Int, root: String, staysInside: Bool) -> String {
        let inside = staysInside ? " Everything else stays inside \(root)." : ""
        if high {
            if trash > 0 {
                return "Includes \(trash) \(trash == 1 ? "item" : "items") to Trash, so approving needs Touch ID.\(inside)"
            }
            if overwrites > 0 {
                return "Replaces \(overwrites) existing \(overwrites == 1 ? "item" : "items"), which go to the Trash, so approving needs Touch ID.\(inside)"
            }
            return "Approving needs Touch ID."
        }
        // Prototype adds "and every change can be undone": plan applies keep no undo yet (R5).
        return staysInside
            ? "Moves, renames and copies inside \(root). Nothing is deleted."
            : "Moves, renames and copies. Nothing is deleted."
    }

    static let revisePlaceholder = "Tell the agent what to change in the plan…"
    static let sendToAgent = "Send to the agent"
    static let cancelPlan = "Cancel Plan"

    static func approve(_ n: Int) -> String { "Approve \(n) \(n == 1 ? "Change" : "Changes")" }
    static let approveHelp = "Return never approves"
    static let approveTouchIDHelp = "Asks for Touch ID or your password first · Return never approves"
    static let approveWaitingHelp = "The agent asks before it applies anything. Approve turns on when it does."
    static let approveUnreadableHelp = "Answer the agent’s request on the card in the chat."
    static let cancelHelp = "Cancel Plan · Esc"

    // Sheets
    static func authTitle(_ n: Int) -> String { "AI Agent wants to apply \(n) \(n == 1 ? "change" : "changes")" }

    static func authText(trash: Int) -> String {
        trash > 0
            ? "This includes \(trash) \(trash == 1 ? "item" : "items") moved to Trash. Use Touch ID or enter your password to allow it."
            : "Use Touch ID or enter your password to allow it."
    }

    static let cancel = "Cancel"
    static let applying = "Applying changes"
    static func applyingCount(_ n: Int) -> String { "\(n) \(n == 1 ? "change" : "changes")" }
    static let applyingNow = "The agent is applying the changes you approved."
    static let stop = "Stop"

    static func applied(_ counts: PlanReviewApplyOutcome.Counts?, total: Int) -> String {
        guard let counts else { return "Applied the plan" }
        return "Applied \(counts.applied) of \(total) \(total == 1 ? "change" : "changes")"
    }

    /// Prototype: "Every change finished. The receipt lists each one." There is no per-task
    /// receipt yet (R5).
    static let allFinished = "Every change finished."

    static func someProblems(failed: Int, skipped: Int) -> String {
        "\(failed) failed and \(skipped) skipped. The agent’s reply in the chat lists each one."
    }

    static let countsUnread = "The agent’s reply in the chat lists each change."
    static let notApplied = "The plan wasn’t applied"
    static let moved = "Moved"
    static let renamed = "Renamed"
    static let copied = "Copied"
    static let toTrash = "To Trash"
    static let appliedFact = "Applied"
    static let failedFact = "Failed"
    static let skippedFact = "Skipped"
    static let undoAll = "Undo All"
    static let openReceipt = "Open Receipt"
    static let close = "Close"
    static let undoUnavailable = "Undo is unavailable for this plan."
    static let reviewUndo = "Review which changes to undo in this task’s receipt."
    static let receiptUnavailable = "Receipts for plans aren’t available yet."
    static let cancelled = "Plan cancelled"
    static let cancelledText = "Nothing changed on disk. The plan stays in this session if you want it back."
    static let reopenPlan = "Reopen Plan"

    static func seconds(_ interval: TimeInterval) -> String {
        String(format: "%.1fs", interval)
    }
}
