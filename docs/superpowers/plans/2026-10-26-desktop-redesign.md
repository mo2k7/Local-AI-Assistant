# Desktop Redesign (Workspaces → Runs) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (owner chose: work alone, no subagents). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the macOS workspace window around Workspaces → Runs: Run board + run inspector, Detailed run cards, a composer that becomes the selected agent's steer box, a Mail-style Inbox, Mission Control and a Skills library, at 60 fps with 8 streaming runs.

**Architecture:** Pure, tested models in `ui/AIAgentUI/Workspace/Model/` (workspaces + access mode, ⌘ numbering, board columns, steering presentation/routing, layout intents, inbox, mission) drive SwiftUI views in `ui/AIAgentUI/Workspace/Views/`. Run data comes from Session 1's `RunStore`/`RunEntry` (one `@Observable` object per run, ids in `orderedIDs`) through the `RunCardSource` seam, so each card observes only its own run. Session 3's layout and mission types enter through `RunLayoutProviding` / `SpendProviding`. Engines from Sessions 2/3/5 enter through small source protocols with in-memory fakes until they land.

**Tech Stack:** Swift 6 / SwiftUI + AppKit (macOS 14), Observation, swift-testing, `OSSignposter`; existing Theme/Motion/shared controls.

**Spec:** `docs/superpowers/specs/2026-10-26-desktop-redesign-design.md`

## Global Constraints

- Native SwiftUI/AppKit only, no web views. Colors/fonts only from `Theme`/`Motion`/shared controls (QA source scan). SF Symbols only, no emoji.
- Light primary; dark must work; every Preview in light, dark and Reduce Motion (`.forceReducedMotion()`).
- Motion: layout springs `response 0.4, dampingFraction 0.86`; chips `.easeOut(duration: 0.18)`; list inserts staggered 0.03 s/row (max 6 rows); nothing > 0.5 s; Reduce Motion → `Motion.reducedFade` (0.15 s).
- Shared rules: decision buttons equal width/style, Esc = Deny, Return does nothing on decisions, no default button; risk = color + CAPS + icon.
- Copy: Title Case buttons, sentence case body, no "I", key hints as glyphs (`⏎`, `⌥⏎`, `⌘.`).
- Stay in lane: only `ui/AIAgentUI/Workspace/**`, its tests `ui/Tests/AIAgentUITests/Workspace/**`, plus small appended blocks in `RedesignWindowControllers.swift`, `AppDelegate.swift`, `AppState.swift`, `PaletteLiveCatalog.swift`, `FloatingPanelController.swift`, the QA source-rules scan list. Never define run wire types (Session 1 owns them).
- Build/test: `swift build --package-path ui`, `swift test --package-path ui` (never `xcodebuild test`). Commit per task with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

- More than 9 live runs: ⌘ numbers 1–9 go to the 9 oldest live runs; the 10th has no number until one frees; no crash, no duplicate number. → Task 2 test `tenthLiveRunHasNoNumberUntilOneFrees`.
- Steer target finishes while the owner is typing: the draft is kept and the composer switches to "Start a follow-up"; Return sends `run.start{continues:}` not `run.steer`. → Task 4 test `targetEndingMidDraftTurnsSendIntoFollowUp`.
- Empty / whitespace-only steer text: no RPC, buttons disabled. → Task 4 test `blankDraftSendsNothing`.
- Selected run removed (evicted) while its inspector is open: inspector falls back to empty state, target cleared, no stale id. → Task 8 test `removedRunClearsSelectionAndTarget`.
- Owner-auth cancelled while loosening a workspace's mode: mode unchanged, no RPC. → Task 1 test `cancelledAuthLeavesModeUnchanged`.

---

### Task 1: Workspace registry and per-workspace access mode

**Files:**
- Create: `ui/AIAgentUI/Workspace/Model/WorkspaceStore.swift`
- Test: `ui/Tests/AIAgentUITests/Workspace/WorkspaceStoreTests.swift`

**Interfaces:**
- Produces:
  - `enum AccessMode: String, Codable, CaseIterable, Sendable { case readOnly = "read_only", edit, full }` with `title` ("Read Only" / "Edit Approved Files" / "Full Access"), `symbol` ("eye" / "pencil" / "bolt"), `rank` (0/1/2), `func isLoosening(to:) -> Bool` (`to.rank > rank`).
  - `struct Workspace: Identifiable, Codable, Hashable, Sendable { let id: String; var name: String; var folderPath: String?; var mode: AccessMode; var lastNonFullMode: AccessMode }`; `static let generalID = "general"`.
  - `protocol WorkspacePersisting { func load() -> [Workspace]; func save(_ ws: [Workspace]) }` + `final class InMemoryWorkspacePersistence` + `final class FileWorkspacePersistence(url:)` (JSON, atomic write).
  - `protocol OwnerAuthorizing { func authorize(reason: String) async -> Bool }`.
  - `@MainActor @Observable final class WorkspaceStore { private(set) var workspaces: [Workspace]; var selectedID: String; init(persistence:, auth:); func addFolder(_ path: String) -> Workspace; func setMode(_ m: AccessMode, for id: String) async -> Bool; func workspace(_ id: String) -> Workspace?; static func slug(forFolder path: String, taken: Set<String>) -> String }`.
- Copy: General name "General"; auth reason "Allow more access for this workspace".

- [ ] **Step 1: Write failing tests**: `generalAlwaysExistsFirstAndReadOnly` (fresh store → `workspaces.first?.id == "general"`, mode `.readOnly`); `addFolderSlugsUniqueIDs` (`/Users/x/Ledger App` → `ledger-app`, second → `ledger-app-2`, mode `.edit`); `tighteningIsInstantWithoutAuth` (edit→readOnly returns true, auth never called); `looseningNeedsAuth` (readOnly→edit calls auth once, true → mode `.edit`); `cancelledAuthLeavesModeUnchanged` (auth false → returns false, mode unchanged, persistence not saved); `fullAccessResetsOnReload` (set `.full` then new store over same persistence → mode == `lastNonFullMode`); `roundTripsThroughFilePersistence` (temp dir).
- [ ] **Step 2: Run** `swift test --package-path ui --filter WorkspaceStoreTests` → FAIL (types missing).
- [ ] **Step 3: Implement** in `WorkspaceStore.swift` (persist `full` as its `lastNonFullMode`; slug = lowercase, non `[a-z0-9._-]` → `-`, collapse dashes, trim, max 64, fallback "workspace").
- [ ] **Step 4: Run** the filter → PASS.
- [ ] **Step 5: Commit** `feat(workspace): workspace registry with per-workspace access mode`.

### Task 2: Stable ⌘ numbering for live runs

**Files:** Create `ui/AIAgentUI/Workspace/Model/RunNumbering.swift`; Test `ui/Tests/AIAgentUITests/Workspace/RunNumberingTests.swift`

**Interfaces:**
- Produces: `struct RunNumbering: Equatable, Sendable { mutating func reconcile(live: [String]) ; func number(for id: String) -> Int? ; func run(forNumber n: Int) -> String? }` (`live` in admission order).

- [ ] **Step 1: Failing tests**: `assignsLowestFreeInAdmissionOrder` (a,b,c → 1,2,3); `numberSurvivesReorderAndColumnMoves` (reconcile [c,a,b] keeps a=1); `doneReleasesNumberAndNextLiveTakesLowest` (a done; d admitted → d=1); `tenthLiveRunHasNoNumberUntilOneFrees` (10 live → 10th nil; one ends → 10th gets the freed number); `lookupByNumber` (`run(forNumber: 2) == "b"`).
- [ ] **Step 2–4:** run → FAIL, implement (dictionary id→n; drop ids not live; assign 1…9 lowest free in admission order), run → PASS.
- [ ] **Step 5: Commit** `feat(workspace): stable command-number per live run`.

### Task 3: Board columns

**Files:** Create `ui/AIAgentUI/Workspace/Model/BoardModel.swift`; Test `.../Workspace/BoardModelTests.swift`

**Interfaces:**
- Produces: `enum BoardColumn: String, CaseIterable, Sendable { case queued, working, needsYou, done }` with `title` ("Queued", "Working", "Needs You", "Done"); `struct BoardRunInfo: Equatable, Sendable { id: String; workspaceID: String; state: String /* wire value */; startedMs: Int; endedMs: Int? }`; `static func column(forWireState: String) -> BoardColumn` (queued→queued; working, paused→working; needs_you→needsYou; done, failed, stopped→done); `enum BoardModel { static func columns(_ runs: [BoardRunInfo], workspaceID: String) -> [BoardColumn: [String]] }`.

- [ ] **Step 1: Failing tests**: `mapsEveryWireState`; `filtersToWorkspace`; `ordersLiveByStartAndDoneNewestFirst` (queued/working/needsYou ascending `startedMs`, done descending `endedMs`); `doneStaysForever` (100 done runs from days ago all present); `unknownWireStateFallsIntoWorking`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): board column model`.

### Task 4: Steering controller (routing + delivery presentation)

**Files:** Create `ui/AIAgentUI/Workspace/Model/SteeringController.swift`; Test `.../Workspace/SteeringControllerTests.swift`

**Interfaces:**
- Consumes: Task 2 `RunNumbering`.
- Produces:
  - `protocol SteeringSending: AnyObject { func steer(runID: String, text: String, how: String) async throws -> String; func pin(runID: String, rule: String) async throws -> String; func startFollowUp(of runID: String, task: String) async throws -> String }` (`how` is the wire value `next_step` / `queue` / `interrupt`).
  - `struct SteerTargetInfo: Equatable { id: String; task: String; isLive: Bool; stepLabel: String }`.
  - `enum SteerKey { case returnKey, optionReturn, commandPeriod }`.
  - `@MainActor @Observable final class SteeringController { var draft: String; private(set) var target: SteerTargetInfo?; init(sender:); func select(_ info: SteerTargetInfo?); func letGo(); var headerTitle: String /* "Steer “<task>”" */; var placeholder: String; var canSend: Bool; func handle(_ key: SteerKey) async; func send(how: String) async; func pinDraftAsRule() async; private(set) var lastError: String? }`.
  - `struct SteerChip: Equatable { text: String; tone: Tone; symbol: String }` + `enum Tone { accent, success, warning, neutral, danger }` + `static func chip(status: String, step: Int?) -> SteerChip?` (sent → "Sent"/accent/spinner flag, applied → "Applied at step N"/success/"checkmark", queued → "Queued"/neutral/"clock", interrupted → "Interrupted"/warning/"bolt", dropped → "Ended first · Start Follow-Up"/danger/"arrow.uturn.right").
- Placeholders: live "Tell it what to change…"; ended "This run has finished. Your note starts a follow-up."; no target "Describe a new run in <workspace>…".

- [ ] **Step 1: Failing tests** (fake sender records calls): `returnSteersAtNextStep` (`next_step`, draft cleared); `optionReturnQueues` (`queue`); `commandPeriodInterrupts` (`interrupt`); `blankDraftSendsNothing` (`"  \n"` → no call, `canSend == false`); `headerNamesTheTarget` (`Steer “Compare M4 laptop prices”`); `letGoClearsTargetKeepsDraft`; `targetEndingMidDraftTurnsSendIntoFollowUp` (select live, type, select same id with `isLive false`, Return → `startFollowUp` with the draft, no `steer`); `pinDraftAsRuleCallsPin`; `sendErrorKeepsDraftAndReportsError`; `chipMapsEveryStatus`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): steering controller and delivery chips`.

### Task 5: Layout seam and panel arrangement

Session 3 owns `LayoutIntent`, `PanelKind`, `PanelSpec`, `RunLayout`, `FocusModeModel` (`ui/AIAgentUI/Mission/`) and the `run.layout` / `layout.*` engine (pin, unpin, undo, remember per workspace). Never define those names. Views read layouts through wire strings.

**Files:** Create `ui/AIAgentUI/Workspace/Model/PanelArrangement.swift`; Test `.../Workspace/PanelArrangementTests.swift`

**Interfaces:**
- Produces: `struct PanelSlot: Identifiable, Equatable, Sendable { id: String /* "<run_id>.<kind>" */; kind: String; isPrimary: Bool }`; `struct RunLayoutInfo: Equatable, Sendable { intent: String; slots: [PanelSlot]; pinned: Bool; canUndo: Bool; reason: String }`; `@MainActor protocol RunLayoutProviding: AnyObject { func layout(runID: String, toolNames: [String]) -> RunLayoutInfo; func pin(_ runID: String); func unpin(_ runID: String); func undo(_ runID: String) }`; `@MainActor @Observable final class LocalLayoutProvider: RunLayoutProviding` (fallback until Session 3 lands: intent from tool names, Session 3's table, in-memory pin/undo); `enum PanelArrangement { static func columns(_ slots: [PanelSlot], narrow: Bool) -> [[PanelSlot]] }` (narrow: one column in order; wide: primary column + side column).
- Session 3's table (first = primary): chat = timeline · code = timeline, terminal, diff · research = timeline, sources, notes · document = document, timeline · data = table, chart, timeline · computer = screen, checklist, timeline. Intent from tools: shell/files edits → code; browse_web → research; read_document → document; table/csv → data; computer_use → computer; else chat.

- [ ] **Step 1: Failing tests**: `fallbackTableMatchesSessionThree`; `slotIDsAreStablePerRunAndKind`; `firstSlotIsPrimary`; `inferIntentFromTools` (5 cases); `pinnedLayoutIgnoresNewTools`; `undoRestoresPreviousIntent`; `narrowStacksWideSplitsPrimary`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): layout seam and panel arrangement`.

### Task 6: Inbox list model (Session 2 owns `inbox.*`; its Swift names are not reused here)

**Files:** Create `ui/AIAgentUI/Workspace/Model/InboxListModel.swift`; Test `.../Workspace/InboxListModelTests.swift`

**Interfaces:**
- Produces: `enum InboxRowKind: String, Sendable { case question, approval, result }` (group titles "Questions", "Approvals", "Results"); `struct InboxRow: Identifiable, Equatable, Sendable { id: String; kind: InboxRowKind; runID: String?; workspaceID: String; title: String; from: String; createdMs: Int; choices: [String]; questionID: String?; approval: ApprovalRequest?; outcome: String? /* done|failed|stopped|partial */; sentence: String? }`; `protocol InboxRowSource: AnyObject { var items: [InboxRow] { get } }`; `@MainActor @Observable final class InboxListModel { func update(_ items: [InboxRow]); private(set) var groups: [(InboxRowKind, [InboxRow])]; var selectedID: String?; var selected: InboxRow?; var badgeCount: Int; func resolved(_ id: String) }`.

- [ ] **Step 1: Failing tests**: `groupsInFixedOrderNewestFirst`; `emptyGroupsHidden`; `selectionSurvivesReorder`; `resolvingSelectsNextInSameGroupElseNextGroup`; `badgeCountsQuestionsAndApprovalsOnly` (results don't badge); `firstItemSelectedWhenNothingSelected`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): inbox model`.

### Task 7: Mission tally and spend chip

Session 3 owns `MissionSnapshot`, `MissionRunRow`, `MissionTotals`, `SpendStatus`, `MissionClient`; live per-run numbers come from Session 1's run state. Mission Control reads `RunCardSource`s (Task 9) for rows and a spend seam.

**Files:** Create `ui/AIAgentUI/Workspace/Model/MissionTally.swift`; Test `.../Workspace/MissionTallyTests.swift`

**Interfaces:**
- Produces: `struct MissionTally: Equatable { live: Int; needsYou: Int; tokens: Int; costUSD: Double; approvals: Int; files: Int }` + `static func of(_ runs: [(wireState: String, tokens: Int, costUSD: Double, approvals: Int, files: Int)]) -> MissionTally`; `static func order(_ wireStates: [(id: String, wireState: String, startedMs: Int)]) -> [String]` (needs_you, working, queued, paused, then ended newest first); `struct SpendInfo: Equatable, Sendable { spentUSD: Double; limitUSD: Double?; blocked: Bool }` with `label` ("Today $1.35" without a limit, "Today $1.35 of $10.00" with one); `@MainActor protocol SpendProviding: AnyObject { var spend: SpendInfo { get } }`.

- [ ] **Step 1: Failing tests**: `tallyCountsLiveAndNeedsYou`; `orderPutsNeedsYouFirst`; `noLimitLabelAndNeverBlocked` (limit nil → "Today $1.35", `blocked == false` from fallback); `limitLabel`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): mission tally and spend chip`.

### Task 8: Workspace navigation (destinations, selection, ⌘1–9, Esc, focus)

**Files:** Create `ui/AIAgentUI/Workspace/Model/WorkspaceNavigation.swift`; Test `.../Workspace/WorkspaceNavigationTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 2, 4.
- Produces: `enum WorkspaceDestination: Hashable { case inbox, mission, board(String), history(String), skills, settings }`; `@MainActor @Observable final class WorkspaceNavigation { var destination: WorkspaceDestination; private(set) var selectedRunID: String?; var inspectorVisible: Bool; var focusMode: Bool /* ⌘⇧F; switches to Session 3's FocusModeModel when it lands */; var numbering: RunNumbering; func selectRun(_ id: String, workspaceID: String, info: SteerTargetInfo?); func commandNumber(_ n: Int, lookup: (String) -> (workspaceID: String, info: SteerTargetInfo)?); func escape() -> Bool /* true if consumed */; func reconcile(liveIDs: [String], existing: Set<String>) }` — owns the `SteeringController` target via `steering.select`.

- [ ] **Step 1: Failing tests**: `selectRunTargetsAndOpensInspector`; `commandNumberJumpsToItsWorkspaceBoard`; `escapeLetsGoFirstThenLeavesFocusMode` (target set + focus → first Esc clears target, second clears focus, third returns false); `removedRunClearsSelectionAndTarget`; `unknownNumberIsNoop`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): navigation, run selection and command numbers`.

### Task 9: Run source seam + preview engine

Session 1's `RunStore`/`RunEntry` are the production source. Views read through a narrow protocol so previews/tests/perf run on an in-memory engine and production uses Session 1's store via a one-file adapter.

**Files:** Create `ui/AIAgentUI/Workspace/Model/RunSource.swift`, `ui/AIAgentUI/Workspace/Model/PreviewRunsEngine.swift`; Test `.../Workspace/PreviewRunsEngineTests.swift`

**Interfaces:**
- Produces: `@MainActor protocol RunCardSource: AnyObject, Observable { var id: String { get }; var task: String { get }; var workspaceID: String { get }; var wireState: String { get }; var step: String { get }; var stepIndex: Int { get }; var plannedSteps: Int? { get }; var startedMs: Int { get }; var endedMs: Int? { get }; var tokens: Int { get }; var costUSD: Double { get }; var filesTouched: Int { get }; var approvalsWaiting: Int { get }; var hasQuestion: Bool { get }; var pinnedRules: [(id: String, text: String)] { get }; var steerChip: SteerChip? { get }; var timeline: [RunTimelineItem] { get }; var streamingText: String { get }; var toolNames: [String] { get } }`; `enum RunTimelineItem: Identifiable, Equatable { case step(id, title, done: Bool, checkpoint: String?), you(id, text, how), tool(id, name, status, summary), text(id) }`; `@MainActor protocol RunBoardSource: AnyObject, Observable { var orderedIDs: [String] { get }; func card(_ id: String) -> (any RunCardSource)? }`; `PreviewRunsEngine` (`@Observable`, `PreviewRun: RunCardSource`) with `static func demo() -> PreviewRunsEngine` (the prototype's 9 runs) and `func tick(seconds: Double)`, `func stream(runID:, tokens: Int)`; also conforms to `SteeringSending`.

- [ ] **Step 1: Failing tests**: `demoHasNineRunsAcrossFourColumns`; `tickAdvancesWorkingRunsOnly`; `steerProducesSentThenAppliedAtNextStep`; `streamAppendsTextWithoutTouchingOrderedIDs` (orderedIDs identity unchanged — use a change counter).
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): run source seam and preview engine`.

### Task 10: Run card (Detailed) and board view

**Files:** Create `ui/AIAgentUI/Workspace/Views/RunCardView.swift`, `RunBoardView.swift`, `WorkspaceStyle.swift` (chip/ring/progress-strip styles from Theme); Test `.../Workspace/WorkspaceRenderTests.swift`

**Interfaces:** Consumes Tasks 3, 4, 9. Produces `RunCardView(run: any RunCardSource, number: Int?, isTarget: Bool, isSelected: Bool, onSelect:, onSteer:, onStop:)`, `RunBoardView(source: any RunBoardSource, workspaceID: String, navigation: WorkspaceNavigation, onStop: (String) -> Void)`. Card = spec "Run card B"; ring 2pt `Theme.primaryBlue`; steer chip under the buttons; board columns `LazyVStack` in `ScrollView`, `ForEach(ids, id: \.self)`, inserts use `RiseInTransition` with stagger; column moves animate with `.spring(response: 0.4, dampingFraction: 0.86)` keyed by id (Reduce Motion → `Motion.reducedFade`). `#if DEBUG` `RenderProbe.count("card", id)` in body for the perf test.

- [ ] **Step 1: Failing tests**: `cardRendersInLightDarkReduceMotion` (ImageRenderer on the static path, width 240, non-nil, dark mean luminance < light); `boardRendersFourColumnsWithDemo`; `targetCardShowsRing` (accessibility value contains "Steer target"); preview struct `RunBoardPreviews` with light/dark/RM.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): detailed run card and run board`.

### Task 11: Steering composer view

**Files:** Create `ui/AIAgentUI/Workspace/Views/SteeringComposerView.swift`; extend `WorkspaceRenderTests.swift`

**Interfaces:** Consumes Task 4 + existing `ComposerTextView` (multi-line field) and `ComposerVoice` (hold fn). Produces `SteeringComposerView(controller: SteeringController, workspaceName: String, onStartRun: (String) -> Void, onOptions: () -> Void)`. Key handling: ⏎ → `.returnKey`, ⌥⏎ → `.optionReturn`, ⌘. → `.commandPeriod` (also a menu command), Esc → let go. Buttons: "Steer at Next Step", "Queue After Turn", "Interrupt", "Pin as Rule", "Let Go"; no-target state "Start Run", "Options…". Ring morph `.easeOut(duration: 0.18)`.

- [ ] **Step 1: Failing tests**: `composerRendersBothStates` (light/dark/RM); `steerButtonsDisabledForBlankDraft` (via controller state); a view-level test that the three buttons' accessibility labels exist.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): steering composer`.

### Task 12: Run inspector with adaptive panels

**Files:** Create `ui/AIAgentUI/Workspace/Views/RunInspectorView.swift`, `RunPanels.swift`, `RunTimelinePanel.swift`; extend render tests.

**Interfaces:** Consumes Tasks 5 (`RunLayoutProviding`, `PanelArrangement`), 9, `RichMarkdownView(text:isStreaming:)` (Session 1; until it lands, `RunAnswerText` wraps existing `ResponseBubble` markdown path behind the same initializer in `Workspace/Views/RichMarkdownSeam.swift`, deleted when Session 1 lands). Produces `RunInspectorView(run: any RunCardSource, layout: RunLayoutModel, workspaceID: String, onSteerTarget:, onRewind: (String) -> Void, onPin: () -> Void)`. Header (dot, task, state chip, step chip, layout chip + Pin / Undo, Focus); pinned rule chips + "Pin a Rule"; panels from `PanelArrangement.columns` with `matchedGeometryEffect(id: slot.id, in: ns)`; timeline rows (✓ step with Rewind on hover when it has a checkpoint, current step with streaming answer, blue "You" nodes, tool rows); terminal panel lists tool rows; other panels show honest empty states ("Sources appear when the agent reads pages.") until Session 3 panel data.

- [ ] **Step 1: Failing tests**: `inspectorRendersEachIntent` (6 intents × light/dark); `timelineShowsYouNodeAfterSteer` (preview engine steer → timeline contains `.you`); `rewindOnlyOnCheckpointedSteps`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): run inspector with task-aware panels`.

### Task 13: New Run sheet

**Files:** Create `ui/AIAgentUI/Workspace/Model/NewRunDraft.swift`, `ui/AIAgentUI/Workspace/Views/NewRunSheet.swift`; Test `.../Workspace/NewRunDraftTests.swift`

**Interfaces:** Produces `struct NewRunDraft: Equatable { var task: String; var skills: [String]; var maxTokens: Int?; var maxMinutes: Int?; var maxCostUSD: Double?; var mode: AgentMode; var bestOf: Int /* 1…4 */; var background: Bool; var deepThink: Bool; func validate() -> String? ; func wireSpec(workspaceID: String) -> [String: Any] }` (keys exactly `task, workspace_id, mode, skills, budget{max_tokens,max_seconds,max_cost_usd}, deep_think`; `max_seconds = minutes*60`; omit nil caps as JSON null).

- [ ] **Step 1: Failing tests**: `blankTaskInvalid` ("Describe the task."); `taskOver20000Invalid`; `moreThan16SkillsInvalid`; `wireSpecUsesProtocolKeys`; `bestOfClampedTo1Through4`.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): new run sheet`.

### Task 14: Inbox view (List + detail)

**Files:** Create `ui/AIAgentUI/Workspace/Views/InboxView.swift`; extend render tests.

**Interfaces:** Consumes Task 6, `ApprovalCardHost(request: .init(approval:), responder:, style: .inline)`. Produces `InboxView(model: InboxListModel, responder: any ApprovalResponding, onAnswer: (InboxRow, String) -> Void, onOpenRun: (String) -> Void, onRetry: (String) -> Void)`. Question detail: text + one equal-width button per choice + reply field ("Answer…") when free text allowed. Result: outcome chip (Succeeded / Partly Succeeded / Failed / Stopped by You) + sentence + Retry (failed) + Open Run.

- [ ] **Step 1: Failing tests**: `inboxRendersEachKind` (light/dark/RM); `approvalDetailUsesApprovalCard` (accessibility identifier "approval-card").
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): inbox list and detail`.

### Task 15: Mission Control, Skills library, History

**Files:** Create `ui/AIAgentUI/Workspace/Views/MissionControlView.swift`, `SkillsLibraryView.swift`, `WorkspaceHistoryView.swift`, `ui/AIAgentUI/Workspace/Model/SkillsShelfModel.swift`; Test `.../Workspace/SkillsShelfModelTests.swift` + render tests.

**Interfaces:** `struct SkillRow: Identifiable, Equatable { id: String /* name */; description: String; scope: String /* global|project */; modes: [String]; enabledIn: Set<String>; lastUsedMs: Int? }`; `protocol SkillRowSource: AnyObject { var skills: [SkillRow] { get }; func setEnabled(_ name: String, workspaceID: String, _ on: Bool) async throws }`; `@MainActor @Observable final class SkillsShelfModel { var query: String; var filtered: [SkillRow]; func toggle(_ name:, workspaceID:) async }`. History lists the workspace's Done runs plus (General only) `AppState.sessions` as "Earlier chats" rows with Continue.

- [ ] **Step 1: Failing tests**: `skillSearchMatchesNameAndDescription`; `toggleFlipsEnabledForWorkspaceOnly`; `lastUsedLabel` ("Used 2 hours ago" / "Never used"); mission/skills/history render light/dark/RM.
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): mission control, skills library and history`.

### Task 16: Workspace window: sidebar, toolbar, root, wiring

**Files:** Create `ui/AIAgentUI/Workspace/Views/WorkspaceRootView.swift`, `WorkspaceSidebar.swift`, `WorkspaceToolbar.swift` (AccessModePill, LanesStatus, SpendChip, InboxBell), `ui/AIAgentUI/Workspace/WorkspaceEnvironment.swift` (composition: stores + sources + availability probe); Modify `Window/RedesignWindowControllers.swift` (AgentWindowView: `WorkspaceRootView` when `RunsAvailability.isAvailable`, else existing `DesktopWorkspaceView`), `App/AppDelegate.swift` (create `WorkspaceEnvironment`, menu commands ⌘N New Run, ⌘1–⌘9, ⌘., Esc, ⌘⇧F Focus Mode); Test `.../Workspace/RunsAvailabilityTests.swift`.

**Interfaces:** `@MainActor final class RunsAvailability { private(set) var isAvailable: Bool; func probe(_ list: () async throws -> Void) async }` (method-not-found / transport error → false). `WorkspaceRootView(env: WorkspaceEnvironment)` = `NavigationSplitView(sidebar:content:detail:)` → sidebar | destination | inspector (canvas A), composer pinned under the board.

- [ ] **Step 1: Failing tests**: `probeFalseOnMethodNotFound`; `probeTrueOnSuccess`; `rootRendersBoardInspectorComposer` (light/dark/RM with demo engine).
- [ ] **Step 2–4:** FAIL → implement → PASS; `swift build --package-path ui` green.
- [ ] **Step 5: Commit** `feat(workspace): workspace window root, sidebar and toolbar`.

### Task 17: Compact panel quick capture + steer; ⌘K runs and skills

**Files:** Create `ui/AIAgentUI/Workspace/Views/QuickCaptureView.swift`; Modify `Window/FloatingPanelController.swift` (host QuickCaptureView when runs are available), `Views/Palette/PaletteLiveCatalog.swift` (append "Runs" and "Skills" items via `WorkspaceEnvironment.paletteItems()`); Test `.../Workspace/QuickCaptureTests.swift`.

- [ ] **Step 1: Failing tests**: `quickCaptureSharesSteeringController` (same controller instance → same draft/target); `paletteListsLiveRunsWithNumbers` (title "⌘2 Compare M4 laptop prices").
- [ ] **Step 2–4:** FAIL → implement → PASS.
- [ ] **Step 5: Commit** `feat(workspace): quick capture panel and palette runs`.

### Task 18: Performance gate

**Files:** Create `ui/Tests/AIAgentUITests/Workspace/BoardPerformanceTests.swift`, `ui/AIAgentUI/Workspace/Model/RenderProbe.swift` (DEBUG-only counters + `OSSignposter(subsystem: "com.aiagent.ui", category: "Workspace")`).

- [ ] **Step 1: Failing test** `eightStreamingRunsStayUnderFrameBudget`: demo engine with 8 working runs; host `RunBoardView` + inspector in an offscreen `NSWindow` 1440×900 via `NSHostingView`; simulate 3 s at 60 Hz: each frame streams 20/60 tokens per run (fractional accumulator), updates tokens/cost, then `layoutSubtreeIfNeeded()` + `displayIfNeeded()` inside a signpost interval; collect durations; `#expect(p95 < .milliseconds(8))`. Second test `oneRunUpdateReEvaluatesOnlyItsCard`: after settle, change run r1 tokens → `RenderProbe.count("card", "r1")` +1 and every other card +0.
- [ ] **Step 2:** run → FAIL (probe missing).
- [ ] **Step 3:** implement probe; fix any regressions the test exposes (e.g. a view reading `orderedIDs` per card).
- [ ] **Step 4:** run → PASS; record numbers in the handoff.
- [ ] **Step 5: Commit** `test(workspace): 8-run streaming frame-budget gate`.

### Task 19: QA matrix + source rules + docs + merge

**Files:** Modify `ui/Tests/AIAgentUITests/Redesign/QA/QASourceRulesTests.swift` (scan `Workspace/`), `CLAUDE.md` (append "Workspaces → Runs UI" block), `docs/superpowers/plans/2026-10-26-power-features-sessions.md` (Session 4 status), `handoff/status/S4-desktop-redesign.md`.

- [ ] **Step 1:** add `Workspace/` to the QA scan; run QA filter → fix any literal colours/emoji/non-SF symbols.
- [ ] **Step 2:** delete legacy `DesktopSessionOutputs`/`DesktopContextInspector` only if the runs UI is the default and nothing references them (else note why kept).
- [ ] **Step 3:** full verification in worktree: `swift build --package-path ui`, `swift test --package-path ui`, `poetry run ruff check .`, `poetry run mypy agent_host`, `scripts/start_latest_app.sh frontend --assemble-only` (with `AI_AGENT_APP_BUNDLE`/`AI_AGENT_SWIFT_BUILD_DIR` pointing into the scratchpad).
- [ ] **Step 4:** merge `main` + latest `codex/desktop-reliability`; take the merge lock; `merge --ff-only` into main; in the main checkout run the full Python suite (`poetry run pytest tests --ignore=tests/integration -q -p no:cacheprovider --no-cov`), `swift build`, `swift test`; release the lock.
- [ ] **Step 5: Commit** docs + status `docs(workspace): Session 4 status and CLAUDE.md notes`.
