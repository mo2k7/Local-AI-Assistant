# Computer-Use — Live Voice & Human-Default Procedures

> **SUPERSEDED (2026-10-17 live redesign).** This document describes the retired computer-use loop
> (Gemini's computer-use tool, coordinate replay, `ActionApprovalClient`, server-side voice). None of
> it is the current design. See `docs/computer-use.md` (runbook and safety model) and
> `docs/computer-use-live-protocol.md` (wire contract). Kept for history only.

*Addendum to the ambition doc — continues the section numbering from §8 (the acceptance
test). Assumes that context and doesn't repeat it. For the operational how-to, see the
companion `computer-use.md` runbook, same as the parent doc.*

**Status (updated 2026-07-03):** implemented and tested. The §7 precondition is closed — the
`computer_use` tool is now intercepted in the active orchestrator path
(`orchestrator.py` → `InfrastructureHandlers.run_computer_session`), so the loop runs for real
and the model is answered with the real outcome, not a fabricated one. On top of that:

- **Reasoning brain rewritten and calibrated against the live preview model.** Multi-turn
  `build_contents`, the real function vocabulary (`click_at`, `type_text_at`, `navigate`,
  `scroll_at`/`scroll_document`, `drag_and_drop`, `key_combination`, …), 0-999 coordinates, PNG
  screenshots, and the per-turn `url` requirement — all verified end-to-end against
  `gemini-2.5-computer-use-preview-10-2025`. It runs through the **existing** Gemini client
  (`GeminiClient.computer_use_generate`, async), not a separate client.
- **§9 voice** is built: the ternary `ask_user` outcome, the `VoiceControlClient` port
  (`poll_signal`/`speak`/`wait_for_reply`), the double-poll session integration (hard_stop
  preempts a reasoning call in flight; interjections queue, never drop), a backend voice
  pipeline (STT/TTS/VAD behind gated lazy adapters — faster-whisper / Kokoro-MLX / Silero), and
  the Swift audio layer (16 kHz mic streaming, TTS playback, listening/asking overlay states).
- **§10 grounding** is enforced two ways: the system instruction, plus a runtime check that
  nudges once when a `done` carries zero substantive actions.

What still needs a real Mac: the on-device acceptance run (real cursor/screen) and the voice
ML models installed (the pipeline degrades to silent without them — voice is opt-in). The
sections below are the design of record; the earlier "aspirational" framing is now the built
system.

---

## 9. Live voice — extending perceive→reason→act→observe

Voice is a concurrent channel bolted onto the existing loop, not a new mode. It hangs off a
new third port alongside `GeminiCUClient` and `OSActionClient`, the same way the kill switch
already hangs off the loop as an out-of-band signal rather than living inside it.

### 9.1 Two more faculties, one reflex

| Human faculty | Agent equivalent | Where it'd live |
|---|---|---|
| Ears — hear the user, know *when* they're talking | Continuous mic capture + turn detection | New Swift `AudioIOClient` (mic) + Silero VAD |
| Mouth — talk back mid-task, not just at the end | Local TTS | Kokoro-82M via MLX |
| Reflex — flinch the instant the user starts talking, before the sentence finishes | VAD speech-onset firing a control signal independent of the reasoning call | New `VoiceControlClient` port, checked at every step boundary |

The third row is the important one. It's faster and dumber than the reasoning loop, on
purpose — it can't wait on a Gemini round-trip to decide whether to pause.

### 9.2 Where the pause plugs in

The kill switch is already the right pattern: an out-of-band signal the session polls,
rather than a mode it enters. Voice interrupts generalize the same pattern.

```
mic (always on)
   │
   ▼
Silero VAD ── speech onset ──► VoiceControl signal
   │                                  │
   ▼                                  ▼
whisper.cpp / WhisperKit      checked in session.py right before
   │ (STT)                    every dispatch — not just loop-top,
   ▼                          since a reasoning call can be in flight
transcript ──► spliced into next_actions(history, user_interjection=...)
                        │
              Gemini replans from a fresh screenshot + the interjection
                        │
        ┌───────────────┼────────────────────┐
        ▼               ▼                     ▼
    actions         final answer          ask_user  (NEW)
   (as today)        (as today)     → Kokoro-MLX speaks it,
                                       loop pauses for the reply
```

Two scoping decisions worth making deliberately rather than by default:

- **Don't interrupt an atomic action mid-flight for v1.** A `type_text_at` finishes typing
  before the next action is blocked. True mid-action cancellation needs cooperative
  cancellation inside `MacActionExecutor`, which is real work and isn't required to hit the
  ambition as stated.
- **Check the signal twice per iteration, not once.** A `next_actions()` round-trip takes
  real time; a signal that arrives mid-call still has to preempt the plan before it's
  dispatched, not just before the call starts.

The presence overlay is a one-line extension here too — it already tracks per-action state,
so a "listening" indicator during an open mic window costs almost nothing.

### 9.3 What the reasoning contract needs to grow

Three changes on the Gemini side of the loop:

1. `task` stops being a fixed string set at `computer.start` and becomes append-only — an
   interjection amends it, doesn't replace it.
2. `next_actions()` needs a third outcome distinct from "actions" and "done": `ask_user`,
   for when the model wants to talk without ending the session. The contract is currently
   binary (calls, or final text = done); this makes it ternary.
3. The interjection rides in alongside the next screenshot, not as a separate call — the
   model replans from actual current screen state plus what was just said, the same way it
   already replans turn to turn.

```python
# ports.py — a third leg alongside GeminiCUClient / OSActionClient
class VoiceControlClient(Protocol):
    async def poll_signal(self) -> VoiceSignal | None: ...   # non-blocking
    async def speak(self, text: str) -> None: ...

@dataclass
class VoiceSignal:
    kind: Literal["interject", "hard_stop"]
    transcript: str | None = None

# session.py — sketch of the added checks, not a diff
while not done:
    if (sig := await voice.poll_signal()) and sig.kind == "hard_stop":
        await self._stop("voice_stop")          # same path as ⌘⌥Esc
        break

    screenshot = await os_client.capture()
    result = await gemini.next_actions(
        task=self.task, screenshot=screenshot, history=self.history,
        user_interjection=sig.transcript if sig else None,
    )

    if (sig := await voice.poll_signal()) and sig.kind == "hard_stop":
        await self._stop("voice_stop"); break    # reasoning took time — recheck

    match result.kind:
        case "ask_user":
            await voice.speak(result.text)
            continue                              # next poll_signal() waits on the reply
        case "actions":
            for call in result.calls:
                await os_client.dispatch(translate_call(call))
        case "done":
            await voice.speak(result.text)
            break
```

### 9.4 The stack

| Layer | Pick | Why |
|---|---|---|
| Turn detection (reflex) | Silero VAD, used directly | Small open model, runs on-device, very low CPU cost — the one piece that can never be allowed to lag. |
| STT | whisper.cpp, or WhisperKit | On Apple Silicon, whisper.cpp taps Metal/Core ML acceleration; faster-whisper has no Metal path on Mac, so it falls back to slower CPU int8 there. WhisperKit goes further still, with Neural Engine tuning from a team of ex-Apple engineers. |
| TTS | Kokoro-82M via MLX (`kokoro-mlx` / `mlx-audio`) | Apache-2.0, 82M params, ~327MB, 54 voices across 8 languages, quick even without a GPU. The MLX port runs fully on-device with no PyTorch/transformers dependency — no cloud round-trip, no cloning needed since the agent doesn't need to impersonate anyone. |
| Orchestration | Hand-rolled, mirroring `session.py` | See below. |

Pipecat is the tempting single-library answer, and it's worth being precise about what it
buys: when it detects speech starting, its pipeline cancels whatever the LLM/TTS stages were
mid-way through rather than letting the bot talk over the user, and Silero paired with its
own SmartTurn model is about as standard a combination as this space has — production
deployments spend real time tuning VAD thresholds against false positives from filler sounds
and background noise, which SmartTurn exists specifically to fix. But Pipecat wants to *be*
the orchestrator, with the LLM call as one processor inside its pipeline; `session.py` is
already the orchestrator here, running its own multi-step cadence, and voice is an
out-of-band interrupt into it rather than a per-turn response generator. Start hand-rolled —
Silero VAD alone is a tiny dependency — and reach for Pipecat's turn-detection substrate
specifically, not its Pipeline abstraction, only if DIY tuning starts eating real time.

Worth knowing about even though it's not open source: Gemini's Live API replaces the whole
STT→LLM→TTS pipeline with a single bidirectional audio stream, sidestepping the turn-taking
latency a stitched pipeline adds, and ships barge-in, tool use, and proactive audio (deciding
when to speak versus stay a silent listener) out of the box. It would mean a second live
Google connection alongside the `gemini-2.5-computer-use-preview` session (a different
model), mic audio joining the screenshots §6 already flags as leaving the machine, and
losing the deterministic local hard-stop. Given the open-source requirement, skip it — but
it's the honest build-vs-buy alternative if the local pipeline ever becomes the long pole.

### 9.5 The actually hard part

"Pauses and listens" while the agent is mid-sentence means the mic has to hear the user over
Kokoro's own output coming out of the speakers — and Silero VAD can't tell a human voice from
a replay of the agent's own without acoustic echo cancellation, a separate and nontrivial
problem from turn detection. Two ways to sidestep it for v1 rather than solve it:

- Mute the mic (or just ignore VAD events) while TTS is playing, so interruption only fires
  between sentences — half-duplex, less magical, ships fast.
- Route a small fixed set of stop-words ("stop," "wait," "hold on") through a keyword check
  on the live partial transcript that fires `hard_stop` regardless of what's playing — a
  false positive there just pauses the agent, cheap; a missed real "stop" isn't.

Ship both. Treat true full-duplex barge-in as a v2 problem once the rest is proven live.

### 9.6 Sequencing

1. Close the §7 interception gap — nothing below is testable against a stub.
2. v1: push-to-talk (hold a key, mic hot; release, end-of-turn), piped straight into
   `user_interjection`. Skips VAD and the barge-in problem entirely, proves the replanning +
   `ask_user` mechanics work.
3. v2: add Kokoro so the agent can talk back.
4. v3: swap push-to-talk for Silero VAD plus the half-duplex barge-in above.
5. v4, if still worth it: real echo cancellation for full-duplex.

---

## 10. Acting like a human when the task doesn't say how

**The problem.** Every example so far in the ambition doc specifies enough that the "how" is
nearly given — "open Safari, go to en.wikipedia.org, search for 'computer mouse'" is a task
that's already been decomposed into steps. Real requests won't be: "check the stock price of
$NVDA," "email John about the meeting," "turn the volume down," "what's on my calendar
tomorrow." None of these name an app, a site, or a sequence — a person fills that in
automatically from ordinary common sense about how computers work. The per-step reasoning
call has to do the same inference from the goal and the current screen alone, often with
nothing in `history` yet to anchor it.

**The real risk isn't inability, it's a subtler fabrication.** Gemini has its own trained
knowledge about a lot of things, plausibly including stock tickers and companies. Nothing
stops the model from answering "check NVDA's price" straight from that knowledge and
returning `done` with a plausible number, without ever opening a browser — same shape as the
delegate-marker fabrication in §7, except the loop is genuinely running this time, which
makes it harder to notice. The fix is the same instinct as the rest of this doc: don't trust
intent, verify with the audit log. A `done` outcome for anything informational — current,
external, or user-specific state — should carry at least one substantive action in that
session's audit trail before it's honored, not just a screenshot: an actual navigate, type,
or click. Zero grounding actions before a confident final answer is exactly as suspicious as
the zero `computer_action` events that proved the §7 bug, and it's checkable the same way —
no new machinery required.

**The fix is a system-instruction requirement, not a new component.** This doesn't need a
new port or a planning stage bolted onto perceive→reason→act→observe — the loop already
re-derives the single next action from task, screenshot, and history every turn, which is
the right shape for this. What's missing is content: what gets baked into the system
instruction that `gemini_cu.py` builds before calling the preview model, which is the same
`_build_contents` work §7 already flags as unfinished.

- **Ground before answering.** Anything about current, external, or user-specific state gets
  checked against the live screen, not answered from training data.
- **Default the way a person with no special tooling would**, when the task doesn't name a
  tool. A general search engine in whichever browser is available, for anything
  informational. The obviously relevant installed app for anything else — Mail for email,
  Calendar for schedule, System Settings for device state.
- **Treat that default as a soft prior, not a rule the code enforces.** It stays overridable
  by whatever's actually on screen or whatever the user says next, the same way §5's stance
  against a `run_shell` allowlist keeps the agent generally capable rather than boxed into a
  decision tree. Hard-coding "stock question → this URL" would be exactly the scripted-RPA
  macro this project explicitly isn't building.

**It generalizes past search.** "Check a stock price," "turn down the volume," and "reply to
that email" are the same problem — an intent with no procedure attached. The instruction
above doesn't special-case search; it says default to the generically obvious tool and
confirm by looking, which covers all three the same way.

---

## 11. Where §9 and §10 meet

- **The grounding rule binds `ask_user` too.** §9 lets the model pause and talk without
  ending the session; §10's don't-answer-from-memory rule has to constrain that outcome as
  well as `done` — a spoken clarifying question is fine, a spoken answer that skipped
  grounding is the same fabrication with a voice attached.
- **Voice-sourced tasks get the same procedural inference as typed ones.** A
  `user_interjection` like "actually check AMD instead" is exactly as unspecified about *how*
  as the original task string. It goes through the same reasoning call, so it gets the same
  default-tool inference and the same grounding requirement — no separate code path for
  voice-originated goals versus typed ones.