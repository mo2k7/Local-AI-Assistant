# T02 · Main panel live log + composer (01 · 2a, 02 · 1b)

| | |
|---|---|
| **Agent** | `timeline` (`.claude/agents/timeline.md`) |
| **Wave** | 1 |
| **Depends on** | T00, T01 |
| **Owns (may create/edit)** | `ui/AIAgentUI/Views/MainPanelView.swift`<br>`ui/AIAgentUI/Views/MainContentAreaView.swift`<br>`ui/AIAgentUI/Views/MainInputAreaView.swift`<br>`ui/AIAgentUI/Views/Timeline/*`<br>`ui/AIAgentUI/Views/Composer/*`<br>`ui/AIAgentUI/Views/Components/InputField.swift`<br>`ui/AIAgentUI/Views/Components/MessageListView.swift`<br>`ui/AIAgentUI/Views/Components/WelcomeView.swift`<br>`ui/Tests/AIAgentUITests/Redesign/T02/*` |
| **Must not edit** | anything outside "Owns", except adding a single import line; request changes to shared code via `handoff/requests/T02.md` |
| **Reads** | `CLAUDE.md`, `foundations/*`, `contracts/models.md`, `reference/TimelinePanelv2.*`, `reference/Composer.*` |
| **Branch** | `redesign/02-timeline-composer` |

### Decision
> Surface 01 Main panel: **2a Live log** (TimelinePanel.dc.html, variant "live"), **light theme** primary. Dark still supported.
>
> Surface 02 Input: **1b refined** = Composer.dc.html, wired into TimelinePanel v2.dc.html (state-aware: running → Stop + corrections as blue "You" nodes; waiting → "tell it what to change"). Mode always visible (pill), Deep Think persistent, hold mic or fn to talk (live words in field), + quick actions, / commands, @ files, ↑ edit.

### Spec
| | |
|---|---|
| **WHAT** | The floating panel. A live step log: each step is a node with a status dot, title, meta and timer; tool calls expand to show arguments. Corrections you type while it runs appear as blue “You” nodes. Composer sits at the bottom. |
| **SIZE** | 400 × 600 ideal, 300 × 400 minimum, no max. Header 48, composer grows 34 → 260. Radius 20. |
| **STATES** | Idle (welcome + suggestions) · Thinking · Running a tool · Waiting on you (approval inline) · Done (receipt at the end) · Failed · Stopped. |
| **COMPOSER** | Mode pill always visible (Direct / Plan / Teacher), Deep Think toggle persists. Hold mic or fn to talk, live words in the field. + quick actions, / commands, @ files, ↑ edits the last message. Running: Send becomes Stop. |
| **MOTION** | New nodes rise 4pt and fade (250ms). The running dot breathes. Status ring rotates while streaming. Reduced motion: fades only, static dot. |
| **SWIFTUI** | ScrollViewReader + LazyVStack of StepNode keyed by step id; auto-scroll unless the user scrolled up. NSPanel(.nonactivatingPanel, .hudWindow) with edge snapping. |
| **A11Y** | Each node is one accessibility element: “Step 3, Move files, running, 12 seconds”. Stop is ⌘. as well as Esc. |

### From the 01 Main Panel exploration page (chosen 2a: Live log)
The chat with the agent: header context, streaming replies, inline tool activity and the thinking indicator. Round 2 takes the step timeline from 1b and makes it live: one continuous run you can play, pause, speed up, interrupt and approve. Round 1 is kept below for reference.

- Grounded in the repo. BlueTheme tokens, the 20/12/8 radii, glass depth levels, AmbientRing and the brain mark are unchanged. Lucide stands in for SF Symbols.
- Contrast. Secondary text goes from 55% to 60% opacity and accent text is mixed from #007AFF toward the label color, so both pass AA on glass.
- Placeholders. The input is today's composer (surface 02 redesigns it). The approval card is a medium-risk first pass (surface 05 covers all three levels).
- Size. 420 × 680 pt floating panel. The full-window layout follows once a direction is picked.

- **Idea:** The thread shows only what has happened. The running step opens its own live view: scan progress, streaming terminal output, or moving file by file. When it finishes it folds back to one line with its result and duration. Only the current node moves. Approval arrives as a node on the thread, and the run waits there.
- **Motion:** A finished node swaps the spinner for the tool icon with a 0.6→1 pop (.snappy 220 ms). Live views open with a 260 ms fade and 4 pt rise. Progress is linear per event. The current node emits a slow halo (1.6 s). The thread follows the live step; scrolling up stops following and shows Jump to Live.Reduced Motion: no halo, pop or rise. The spinner is a static arc and the timer still counts.
- **SwiftUI:** `ScrollViewReader` + `scrollTo(liveID, anchor: .bottom)` while following. A bottom sentinel’s `.onAppear`/`.onDisappear` toggles following (macOS 14 safe). The live view is a `@ViewBuilder` per tool kind, driven by a `ToolProgress` enum from the host’s streamed events. Terminal: `Text(verbatim:)` lines, monospaced, last 6 shown. Halo: `.phaseAnimator`, gated by `accessibilityReduceMotion`.

### From the 02 Input Area exploration page (chosen 1b: Controls under the text)
Round 2 (top) is the pick, 1b, refined inside the live panel. Round 1 is kept below. The field below the 2a Live log panel. All three options have the same behaviour: the mode is always visible, Deep Think stays on until you turn it off, voice is hold-to-talk with live words in the field, and six quick actions plus / commands, @ files and ↑ to edit. They differ in where the controls sit.

- Plain by default. You picked both the shortcuts and "keep it plain", so the shortcuts never take up space. / and @ menus appear only when typed, and hints live in the small line under the field.
- Talking. Hold the mic button, or hold fn (⌥ stands in for fn here; hover the panel first). Words land in the field in blue and turn into normal text on release. Nothing is sent until you press ⏎. Esc cancels.
- Mode colors come from the repo's ModePicker: Direct blue, Plan purple, Teacher green. Deep Think uses the system's indigo info color.

- **Idea:** The text gets the full width on top. Every control sits on one row inside the field below it: +, a mode pill, a Deep Think pill, then mic and send on the right. The mode is still always visible, just in a capsule tinted by mode. One rounded container holds the whole composer, which keeps the panel calm.
- **Motion:** The mode pill opens a small menu with ⌘1–3 shown, and its tint crossfades 150 ms on change. Deep Think toggles its fill with a 150 ms fade. The send button takes the mode color when there is something to send.Reduced Motion: fades only.
- **SwiftUI:** `VStack { attachments; TextField; HStack { controls } }` inside one `RoundedRectangle(12)` on `.thinMaterial`. Mode pill: `Menu` with `.menuStyle(.button)` and `.buttonStyle(.borderless)`, which gives native keyboard handling. Deep Think: `Toggle(.button)` persisted with `@AppStorage`.

### Interface notes
Renders `ApprovalCard(.inline)` and `ReceiptView(.timelineEnd)` as timeline items; until T05/T10 merge, use placeholders with the same frame.

### Exact references (read all before coding)
- `reference/TimelinePanelv2.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/TimelinePanelv2.copy.md` — every string; use verbatim
- `reference/TimelinePanelv2.logic.md` — props, state, timings, full behaviour source
- `reference/Composer.anatomy.md` — every element and its verbatim style (sizes, paddings, radii, colors, fonts)
- `reference/Composer.copy.md` — every string; use verbatim
- `reference/Composer.logic.md` — props, state, timings, full behaviour source
- Prototype to run: `design/components/01 Main Panel.dc.html`, `design/components/02 Input Area.dc.html` (variant 2a / 1b). Only the chosen variant is in scope; ignore the others in the same file.

### Acceptance
- Every element in the anatomy for the chosen variant exists with the same size, spacing, radius, font size/weight and color token (±0.5 pt).
- Every state reachable in the prototype (use its demo switcher) is reachable in a SwiftUI Preview with fixture data, in light and dark.
- All motion per spec; Reduce Motion replaces it with 150 ms fades.
- All copy matches `copy.md` exactly.
- Shared rules in `foundations/shared-rules.md` hold (equal buttons, Esc = Deny, risk = color + label + icon, etc.).
- VoiceOver: each row/node/card is one element with a full label.

### Done when
1. Builds with zero warnings on the repo's current Xcode/Swift version.
2. Previews and tests above pass.
3. `handoff/status/T02.md` written: what shipped, deviations from prototype (with reason), open questions.
