# Desktop Redesign (Session 4): Workspaces → Runs

Status: owner-approved picks 2026-10-26. Prototype: `docs/design/desktop-redesign/index.html`
(`python3 -m http.server 8779 --bind 127.0.0.1 --directory docs/design/desktop-redesign`).

## Intent

Rebuild the macOS app (`ui/AIAgentUI`) for heavy multi-agent use, parallel work and everyday
assistant work. Many agents run at once; the owner watches all of them, steers any one of them
in a word, and handles everything that needs them from one Inbox. It must feel native and
fast: 8+ runs streaming at 60 fps.

## Information architecture

Sidebar (NavigationSplitView): **Inbox** (badge) · **Mission Control** · **Workspaces**
(each: Run Board, History) · **Skills** · **Settings** (existing inline Settings 1a).

- A **Workspace** is a name + one granted project folder. Built-in **General** (id `general`,
  no folder) holds everyday assistant work and the old chat sessions (General › History).
- A **Run** is one agent on one task (Session 1 `run.*`), with its own timeline, terminal,
  files, receipt and cost.

## Owner picks (binding)

| Surface | Pick |
|---|---|
| Canvas | **A · Board + run inspector.** Board (Queued · Working · Needs You · Done) fills the content column; the selected run opens in a resizable trailing inspector (header, pinned rules, task-aware panels). |
| Run card | **B · Detailed.** Dot, name, ⌘N, "Step N of M · live step", step progress strip, time · tokens · cost · files, chips (approval waiting, question, pinned rules), equal Steer / Stop buttons, steer delivery chip. |
| Steering | **A · Composer morphs.** No target: "Describe a new run in <workspace>…" (Start Run, Options… → New Run sheet). Target: blue ring, header `Steer “<task>”` + live step chip + Let Go (esc); field; buttons **Steer at Next Step ⏎ · Queue After Turn ⌥⏎ · Interrupt ⌘.** + Pin as Rule; hold fn to talk. |
| Inbox | **A · List + detail.** Groups Questions · Approvals · Results; detail shows the question with its choices / reply, approval card 1b (`ApprovalCardHost`), or the receipt sentence with Retry / Open Run. |

Further owner decisions: ⌥Space panel = quick capture + steer (shares selection and draft) ·
access mode is **per workspace** (pill in the toolbar; loosening needs owner auth, tightening
instant, Full Access resets on relaunch) · typing to a Done run **continues the conversation**
(`RunSpec.continues`; old chats `continues_session`) · ⌘1–⌘9 = **stable number per live run**
(lowest free number at admission, kept while Queued/Working/Needs You, released at Done) ·
**no default spend limit** (unset, never block; toolbar shows today's spend + Set Limit) ·
**Done runs stay in the Done column forever**.

## Behaviour

- **Steer target:** click a card, its inspector header, a timeline row, or its computer-use
  cursor; ⌘1–9 by number; Esc lets go. The target card gets a 2pt blue ring; the composer
  names it. Every action has a visible button.
- **Delivery:** `run.steer` → `steer_id`; `run.steer.status` drives the card chip: Sent (blue,
  spinner) → Applied at step N (green) · Queued (neutral) · Interrupted (orange) · Dropped →
  "Ended first · Start Follow-Up". Every steer lands in the run's timeline as a blue "You" node.
- **Follow-up:** a note to a Done/Failed/Stopped run starts `run.start{continues: id}` and the
  card shows the follow-up as the same thread.
- **Pinned rules** show as chips on the card and in the inspector; Pin as Rule = `run.pin`.
- **Rewind:** each completed step row with a checkpoint has Rewind → `run.rewind`.
- **Adaptive layout:** panel set per `LayoutIntent` (code: timeline + diff + terminal;
  research: timeline + sources; document: document + notes + timeline; data: table + chart +
  timeline; computer: screen + timeline; chat: timeline). Pin keeps the current layout; Undo
  restores the previous; remembered per workspace. Matched-geometry panel moves (spring
  response 0.4, damping 0.86); Reduce Motion → 0.15 s cross-fade.
- **Mission Control:** every run in every workspace: step, tokens, cost, files, approvals
  waiting, Stop / Steer; totals; spend chip.
- **Skills:** library (Session 2 `skill.*`): browse, enable per workspace, import (folder,
  zip, GitHub URL), New Skill (folder + SKILL.md template), last used.
- **Toolbar:** title (workspace + "N working · M need you"), ⌘K palette field, access mode
  pill (Read Only neutral · Edit Approved Files blue · Full Access red), lanes status, today's
  spend, Inbox bell + count, New Run.

## Motion

Layout springs response 0.35–0.45, damping 0.8–0.9; state chips 0.18 s ease-out; staggered
list inserts (30 ms per row, max 6); nothing longer than 0.5 s; all interruptible. Reduce
Motion: every move/scale becomes a 0.15 s opacity fade.

## Performance

8 runs streaming at 20 tokens/s each: board cards observe only their own `RunEntry`; the
board's ForEach is over ids; no full-list re-renders. Gate: a test fixture drives the board
for 3 s of simulated time; main-thread work per 16.7 ms frame p95 < 8 ms, measured with
`OSSignposter` intervals in the test.

## Constraints

CLAUDE.md Redesign rules (native SwiftUI/AppKit only, Theme tokens only, SF Symbols only,
light primary + dark, previews in light/dark/Reduce Motion), shared rules (approval buttons
equal, Esc = Deny, Return does nothing on decisions, 2:00 auto-deny by the host), state split
(AppState / ChatState / ConnectionState / UIThemeState untouched in role), security
invariants unchanged (no new agent tools; access mode not claimed as enforced until Session 5's
`access.*` lands).

## Engines (other sessions) and seams

| Engine | Owner | Until it lands |
|---|---|---|
| `run.*`, Swift `Runs/` (RunStore, RunEntry, RunsClient, SteerTargetModel, SteeringComposerModel), `RichMarkdownView(text:isStreaming:)` | Session 1 | in-memory `PreviewRunsEngine` for previews/tests; runs UI shown only when the backend answers `run.list` |
| `inbox.*`, `skill.*`, `run.background` | Session 2 | `InboxSource` / `SkillSource` protocols with in-memory fakes |
| `run.layout`, `mission.*`, `spend.*` | Session 3 | intent from the run's tools (local rule) ; mission computed from RunStore |
| `access.get/list/set`, `access.changed` | Session 5 | UI-side mode store, "Not enforced yet" |

## Left to the builder

Exact pixel layout within the tokens; panel internals beyond the listed content; palette row
copy; empty states.
