# T01 · Core models, stores and event contract

| | |
|---|---|
| **Agent** | `core-models` (`.claude/agents/core-models.md`) |
| **Wave** | 0 |
| **Depends on** | nothing |
| **Owns (may create/edit)** | `ui/AIAgentUI/Models/Redesign/*`<br>`ui/AIAgentUI/Services/Journal/*`<br>`ui/AIAgentUI/Services/Permissions/*`<br>`ui/Tests/AIAgentUITests/Redesign/T01/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T01.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md` |
| **Branch** | `redesign/01-core-models` |

Implement the types in `contracts/models.md` exactly (names, cases, fields). Every UI agent codes against these; changing a signature after wave 0 requires an ORCHESTRATION change note.

### Deliverables
1. All enums/structs in `contracts/models.md` with `Codable`, `Hashable`, `Sendable`.
2. `RunEventStream` (`AsyncStream<RunEvent>`) adapter from the Python `agent_host` messages (map existing tool-call / stream / error messages; add new event kinds as needed).
3. `PermissionStore` (`@Observable`): levels per `ToolAction`, `AlwaysAllowRule` list, `FolderAccess` list, `isBlocked(url)`, persistence (UserDefaults for levels, JSON in Application Support for rules/folders). Loosening a `high` action throws `.needsTouchID` unless called through `TouchIDGate`.
4. `Journal` — append-only `FileOperation` log per task; `canUndo(op)` = file exists at `dest` with same inode; `undo(ops)` returns per-op results.
5. `ReceiptBuilder` — builds `TaskReceipt` (incl. the sentence) purely from journal counts. Unit tests for all 5 outcomes using the exact sentences in `reference/Receipt.copy.md`.
6. Mock fixtures reproducing the prototype data (Tidy Downloads 48 files; PHYS 210 syllabus; notes from notes-data.js) for previews.

### Acceptance
- `swift test` green: permission rules, undo eligibility, receipt sentences.
- Fixtures load in previews with no network.

### Done when
1. Builds with zero warnings on the repo's current Xcode/Swift version.
2. Previews and tests above pass.
3. `handoff/status/T01.md` written: what shipped, deviations from prototype (with reason), open questions.
