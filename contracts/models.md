# Contracts: shared models

Owned by `core-models` (T01). Every UI agent codes against these names. Change only through an ORCHESTRATION change note (see ORCHESTRATION.md §5). Swift 5.10+, `@Observable` stores, all value types `Codable, Hashable, Sendable`.

```swift
// MARK: Risk and permissions
enum Risk: String, Codable { case low, medium, high }              // blue / orange / red
enum PermissionLevel: String, Codable { case allow, askFirst, never
  // "AI Agent can … / asks before it … / can’t …"
}
enum Tool: String, CaseIterable, Codable { case files, shell, computerUse, notes, web, system }
struct ToolAction: Identifiable, Hashable, Codable {
  let id: String            // "files.trash", "shell.sudo" … (full list: reference/Settings.logic.md static T)
  let tool: Tool
  let label: String         // "Move to Trash"
  let detail: String        // "Put Back from the receipt or the Trash"
  let defaultLevel: PermissionLevel
  let isHighRisk: Bool      // high ⇒ never .allow; loosening needs Touch ID
}
struct AlwaysAllowRule: Identifiable, Hashable, Codable {
  let id: UUID
  let tool: Tool
  var verb: String          // "Run", "Move PDFs into"
  var target: String        // "git status --short"  (exact)
  var scope: String         // "in ~/Code/Local-AI-Assistant" (exact place)
  let origin: String        // "Approved Oct 19 · Push the settings fix"
  var uses: Int
  var lastUsed: Date?
  var removeIfUnused: UnusedExpiry   // .never, .days30, .days90
}
enum UnusedExpiry: String, Codable { case never, days30, days90 }
struct FolderAccess: Identifiable, Hashable, Codable {
  var id: String { path }
  let path: String          // "~/Downloads"
  var mode: Mode
  enum Mode: String, Codable { case readOnly, readWrite }
}
let alwaysBlocked = ["~/Library", "~/.ssh", "Keychains"]

// MARK: Agent run
enum AgentMode: String, Codable { case direct, plan, teacher }
enum StepStatus: String, Codable { case pending, running, waiting, ok, warn, fail, stopped, denied, notRun, undone }
struct StepNode: Identifiable, Hashable, Codable {
  let id: String
  var index: Int            // 1-based, shown as "Step 3 of 6"
  var title: String
  var meta: String          // "48 files · 0.3s"
  var status: StepStatus
  var startedAt: Date?; var duration: TimeInterval?
  var toolCall: StepToolCall?
  var isUserCorrection: Bool   // blue "You" node
}
struct StepToolCall: Hashable, Codable { let tool: Tool; let name: String; let arguments: [String: String] }

// MARK: Approvals
struct ApprovalRequest: Identifiable, Hashable, Codable {
  let id: String            // backend approval_id ("approval-<uuid>"), echoed in tool.confirm
  let risk: Risk
  let tool: String          // "Shell · sudo"
  let icon: String          // prototype key → foundations/icons.md
  let title: String         // "Delete build/ in ~/Code/ledger"
  let sentence: String
  let verbatim: String      // exact command / action, shown with line count
  let target: String
  let whatHappens: String
  let undo: UndoInfo        // .canUndo(String) / .cantUndo(String)
  let permission: String
  let why: String           // agent's reason, own words
  let askedBy: String       // "Step 4 · Move and rename files"
  let deadline: Date?       // host-sent expiry; nil until the backend sends one (STUB(T01)). Host owns auto-deny.
  let offersAlways: Bool    // backend offers_always; Always Allow is shown only when true
  let requiresOwnerAuth: Bool // backend requires_owner_auth; Allow runs owner auth first whatever the risk
}
enum UndoInfo: Hashable, Codable { case canUndo(String), cantUndo(String) }
enum ApprovalDecision: String, Codable { case deny, allowOnce, alwaysAllow, timedOut }  // wire: tool.confirm decision "deny" | "once" | "always"; timedOut is only ever reported by the host

// MARK: Access requests (first run / just-in-time)
enum NeedsAccess: Hashable, Codable { case folder(String), accessibility, screenRecording, notifications }

// MARK: Journal, receipt
struct FileOperation: Identifiable, Hashable, Codable {
  let id: UUID
  let kind: Kind; enum Kind: String, Codable { case move, rename, copy, trash, create }
  let source: String; let destination: String
  let inode: UInt64; let mtime: Date
  var status: Status; enum Status: String, Codable { case done, skipped, locked, kept, undone, cantUndo }
  var note: String?         // "Skipped: open in Preview"
}
enum TaskOutcome: String, Codable { case succeeded, partlySucceeded, failed, stoppedByYou, undone }
enum ReceiptSection: String, CaseIterable, Codable { case changes, commands, approvals, created, usage }
struct CommandRecord: Identifiable, Hashable, Codable { let id: UUID; let command: String; let cwd: String; let exitCode: Int32?; let duration: TimeInterval; let status: StepStatus; let note: String }
struct ApprovalRecord: Identifiable, Hashable, Codable { let id: UUID; let risk: Risk; let what: String; let decision: ApprovalDecision; let viaTouchID: Bool; let at: Date }
struct Problem: Identifiable, Hashable, Codable { let id: UUID; let kind: StepStatus; let step: Int; let title: String; let text: String }
struct TaskReceipt: Identifiable, Hashable, Codable {
  let id: UUID; let title: String          // "Tidy Downloads"
  var outcome: TaskOutcome
  var sentence: String                     // built by ReceiptBuilder from counts ONLY
  var problems: [Problem]                  // shown first
  var operations: [FileOperation]          // grouped by destination folder in UI
  var commands: [CommandRecord]; var approvals: [ApprovalRecord]
  var created: [CreatedItem]               // notes, documents
  var usage: Usage                         // model, tokens in/out, time, steps x of y, mode
  let startedAt: Date; var endedAt: Date?
  var undoneAt: Date? = nil                // when the owner undid the task (R5); nil unless outcome == .undone
}
struct CreatedItem: Hashable, Codable { let name: String; let location: String; let detail: String
  let kind: Kind; enum Kind: String, Codable { case note, folder, file }   // R5 created[].kind; "The note stays." counts .note only
}
struct Usage: Hashable, Codable { let model: String; let tokensIn: Int; let tokensOut: Int; let duration: TimeInterval; let stepsRun: Int; let stepsTotal: Int; let mode: AgentMode; let deepThink: Bool }

// MARK: Notes, documents
enum NoteBlock: Hashable, Codable { case heading(String), paragraph(String), bullets([String]), checklist([NoteChecklistItem]), table([[String]]), keyValue([[String]]), flashcards([NoteFlashcard]), quote(String, source: String) }
struct NoteFlashcard: Hashable, Codable { let front: String; let back: String }
struct NoteChecklistItem: Hashable, Codable { let text: String; var done: Bool }  // ordered; a dictionary would lose order
struct NoteItem: Identifiable, Hashable, Codable { let id: String; var title: String; var kind: String; var group: String; var tags: [String]; var pinned: Bool; var fromTaskID: UUID?; var blocks: [NoteBlock]; var updated: Date }
struct DocCitation: Hashable, Codable { let page: Int; let passageID: String }

// MARK: Events from agent_host
enum RunEvent: Sendable {
  case stepStarted(StepNode), stepUpdated(StepNode), toolOutput(stepID: String, chunk: String)
  case needsApproval(ApprovalRequest), approvalResolved(String, ApprovalDecision)
  case needsAccess(NeedsAccess, reason: String)
  case planReady(planID: UUID, changeCount: Int)
  case computerUse(ComputerUseEvent)
  case finished(TaskReceipt)
  case error(String)
}
enum ComputerUseEvent: Sendable { case cursor(x: Double, y: Double, label: String), step(Int, of: Int, String), paused, resumed, handedBack }
```

## Receipt sentences (exact, from ReceiptBuilder)

Source: `reference/Receipt.logic.md` (`sentence = …`). Counts are substituted; wording is fixed.

| Outcome | Sentence |
|---|---|
| succeeded | Moved {n} files into {f} folders, renamed {r} and moved {t} installer to the Trash. Saved the sorting rules as a note. |
| partlySucceeded | Moved {n} files into {f} folders and renamed {r}. Skipped {s} files and kept {k} installer. |
| failed | Moved {n} invoices, then lost access to {path} at step {i}. The other {m} files weren’t touched. |
| stoppedByYou | You stopped at step {i}. Moved {n} files; the other {m} weren’t touched. |
| undone | You undid this task {when}. {u} of {d} changes are reversed[; {c} file had moved since]. The note stays. |

The examples above are task-specific; ReceiptBuilder must generate the same grammar for any task from operation kinds and counts (use `ListFormatter` for joins).
