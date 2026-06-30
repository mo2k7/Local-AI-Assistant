# Demo Video — Design Spec

**Date:** 2026-06-30
**Topic:** Automated 60–90s production showcase video of the Local AI Assistant
**Status:** Awaiting user review → implementation plan

---

## 1. Goal & audience

Produce a polished **~90-second** screen-capture video that showcases the app running **live** (real backend, real Gemini calls, real file operations), for a **recruiter / portfolio** audience.

- **Tone:** confident, clean, "this person ships a coherent, safe system."
- **Narration:** **on-screen captions only** (burned in). No voiceover, no music (music is an optional later add). Video is silent by design.
- **Automation level:** *Maximize automation.* I (Claude Code) drive launch, GUI interaction, screen recording, and all post-production. The user performs at most one fallback click and grants two one-time macOS permissions.

## 2. Constraints & success criteria

**Constraints**
- Runtime **80–95s** (target ~90s).
- 16:9, **1920×1080** H.264 MP4, `+faststart`, `yuv420p`, target **< 40 MB** (portable / embeddable in a README or LinkedIn).
- **Zero real user files touched** — all file operations run inside a disposable seeded sandbox.
- Built only from tooling already present: `ffmpeg` 8.1.2, `osascript`, `screencapture`, Homebrew. No new runtime deps.

**Success criteria**
1. `demo/out/demo.mp4` exists, 80–95s, 1920×1080, plays in QuickTime + Chrome.
2. Contains, in order: title card → Direct open → Plan/Approve/Apply → Memory → Security → web/SSRF → Teacher flash → outro card.
3. Captions are legible (lower-third, readable on a phone), correctly timed to each beat.
4. No file outside `~/AIAgentDemo` is created, moved, or trashed.
5. **Reproducible:** re-running `demo/scripts/make_demo.sh` regenerates the video end-to-end; a single bad beat can be re-recorded in isolation.

## 3. Final storyboard (~90s)

**Active tool set (locked, ranked):** `apply_ops` (1) · `planner` (2) · `search_files` (3) · `browse_web` (4) · `read_document` (5). `gen_image` is **excluded — non-functional**. `plan_ops`/`create_dir` run under the hood in Beat 2; `metadata`/`notes` appear implicitly.

> **Verification (2026-06-30):** `read_document` confirmed working in all 4 modes (text/code/metadata/pdf) by running the plugin directly. PDF mode previously failed (`pypdf` undeclared) — fixed by `poetry add pypdf` (`^6.14.2`), so Beat 1 can summarize a **real PDF report**.

| # | Beat | ~sec | Tools / features | On-screen captions |
|---|------|:----:|------------------|--------------------|
| 0 | **Title card** | 3 | — | **Local AI Assistant** — *A privacy-first, native macOS automation agent* · SwiftUI · Python · Gemini |
| 1 | **Direct-mode open** — NL query streams into the floating panel; agent finds files **and summarizes a PDF report** | 10 | Direct mode, `search_files`, `read_document` (pdf), `metadata`, streaming UI | *Plain English → find and understand your files* |
| 2 | **Plan → Approve → Apply** — "organize this folder by type into dated folders"; agent plans; user approves; trash-safe apply + verify | 22 | Plan mode, `planner`, `plan_ops`, `create_dir`, `apply_ops`, approval gate | *Plan Mode: the agent proposes — you approve* → *Nothing touches disk without your OK* → *Trash-safe: every delete is reversible* |
| 3 | **Memory across sessions** — state a preference; restart the session; agent recalls it | 16 | Semantic memory, encrypted SQLite, memory guardrails | *It remembers — encrypted, on-device* → *New session — same context* |
| 4 | **Security in action** — request a path outside the sandbox; agent blocks it; show the encrypted hash-chained audit entry | 14 | `_path_security`, approval/refusal, encrypted audit log | *The LLM is treated as untrusted* → *Path sandbox blocks out-of-bounds access* → *Every action: encrypted, hash-chained audit log* |
| 5 | **Web access, SSRF-guarded** — agent fetches a live page; caption surfaces the hardening (security cluster with Beat 4) | 8 | `browse_web` (DNS-over-HTTPS, private-IP block, redirect audit) | *Reaches the live web — SSRF-guarded* → *private-IP blocking · DNS-over-HTTPS · redirect auditing* |
| 6 | **Teacher-mode flash** — completes the 3-mode story | 4 | Teacher mode, `notes` | *Teacher mode: learn as it works* |
| 7 | **Outro card** | 5 | — | *Hexagonal architecture · 12 sandboxed tools · 53 test suites* · **github.com/mo2k7/Local-AI-Assistant** |

Sub-total ≈ 82s + crossfades/padding ≈ **88–92s**. Best thumbnail frame: the **Plan-Mode approval card** (Beat 2).

## 4. Coverage matrix (what this cut shows)

**Tools (12):** ✅ `apply_ops`, `planner`, `search_files`, `browse_web`, `read_document`, `plan_ops`, `create_dir`; 🟡 `metadata` (implied), `notes` (Teacher flash); ❌ `read_screen`, `open_item` (off by secure default), `gen_image` (**excluded — non-functional**). → **~8/12 shown.**

**Modes (3):** ✅ Direct, ✅ Plan, ✅ Teacher (montage flash). → **3/3.**

**Security layers:** ✅ path sandbox, ✅ approval gate, ✅ encrypted/hash-chained audit, ✅ SSRF prevention (montage caption); ❌ rate-limiting, keychain, schema-validation (mentioned only on the outro/README). → headline layers covered.

**Deliberately out:** autonomous computer-use finale (most scroll-stopping but least controllable on camera; sends screen to Google) — may revisit.

## 5. Capture approach — segmented over-record + trim

Each beat is recorded as its **own clip**, over-recorded with a few seconds of padding, then trimmed precisely in post.

- **Why segmented:** an LLM's streaming latency is unpredictable. A single continuous take has to *guess* timing for the whole chain and drift compounds; segmenting makes determinism a *post-production* concern (trim to tight in/out) instead of a *capture* concern. A bad beat is re-recorded alone.
- **Launch once, reuse:** `start_latest_app.sh` does a *clean* build every launch (slow). We launch it once, keep the process alive, and drive the GUI repeatedly.

**Per-beat record command (pattern):**
```bash
ffmpeg -y -f avfoundation -capture_cursor 1 -capture_mouse_clicks 1 \
  -framerate 30 -i "${SCREEN_IDX}" -t "${DUR}" \
  -c:v libx264 -crf 18 -preset veryfast -pix_fmt yuv420p \
  "demo/raw/beat_N.mov"
```
`SCREEN_IDX` ("Capture screen 0", currently index `3`) is resolved dynamically in preflight by parsing `ffmpeg -f avfoundation -list_devices true -i ""` — the index can shift when cameras/iPhone Continuity devices come and go.

## 6. GUI automation mechanics (AppleScript / System Events)

Driving the SwiftUI floating panel:
```applescript
tell application "AIAgentApp" to activate
tell application "System Events"
  keystroke "k" using {command down}        -- summon panel (global Cmd+K hotkey)
  delay 0.6
  keystroke "find all PDFs in AIAgentDemo modified this week"
  key code 36                                -- Return
end tell
```
**Approve button (the one fragile step)** — target *semantically* so it survives the window moving:
```applescript
tell application "System Events" to tell process "AIAgentApp"
  click (first button whose title is "Approve") of front window
end tell
```
- The exact AX path is **discovered at runtime** (dump UI elements of `front window`) the first time, then pinned.
- **Fallback:** if the AX target can't be resolved, the driver emits a terminal bell + on-screen "click Approve now" and pauses for a keypress — the user does *one* click. Because beats are isolated and over-recorded, this never blocks the rest of the run.

## 7. Post-production pipeline (ffmpeg)

1. **Trim** each `raw/beat_N.mov` to its tight in/out (timestamps recorded by the driver, refined by inspection).
2. **Normalize** to 1920×1080: `scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2`.
3. **Captions** via a styled **ASS subtitle** file (`subtitles=demo/captions.ass`) — lower-third, semi-opaque box, fade in/out. ASS chosen over chained `drawtext` for cleaner multi-caption timing + styling.
4. **Cards** (title/outro): generated from `lavfi` color + `drawtext` (dependency-free). Optional nicer route: render an SVG → PNG (repo already ships SVG mockups) for a branded card.
5. **Concatenate** beats + cards. v1: concat demuxer (hard cuts). Optional polish: `xfade` crossfades (~0.3s) between segments.
6. **Final encode:** `libx264 -crf 20 -preset medium -pix_fmt yuv420p -movflags +faststart` → `demo/out/demo.mp4`.

## 8. Deliverable structure (`demo/` toolkit)

Each script does one job and is independently runnable (mirrors the project's isolation discipline):
```
demo/
  storyboard.md            # source of truth for captions + timing (from §3)
  captions.ass             # styled, timed caption track
  seed/                    # template files copied into the sandbox
  scripts/
    00_preflight.sh        # verify ffmpeg, Screen-Recording + Accessibility grants, app health, resolve SCREEN_IDX
    10_seed_sandbox.sh     # build ~/AIAgentDemo with throwaway files (NEVER real Downloads)
    lib_record.sh          # ffmpeg avfoundation start/stop helpers
    lib_drive.sh           # AppleScript helpers: summon panel, type, Enter, click Approve (+ fallback)
    beat_1_open.sh         # Beat 1: Direct open — search_files + read_document (over-records w/ padding)
    beat_2_plan.sh         # Beat 2: Plan → Approve → Apply
    beat_3_memory.sh       # Beat 3: memory across sessions
    beat_4_security.sh     # Beat 4: sandbox refusal + encrypted audit
    beat_5_browse.sh       # Beat 5: browse_web (SSRF-guarded)
    beat_6_teacher.sh      # Beat 6: Teacher-mode flash
    20_cards.sh            # generate title + outro cards
    30_assemble.sh         # trim → caption → concat → H.264 1080p mp4
    make_demo.sh           # orchestrator: preflight → seed → launch app → beats → assemble
  raw/   (gitignored)      # over-recorded clips
  out/   (gitignored)      # final demo.mp4
```

## 9. Safety & sandbox

- **Beat 2 (Plan/Apply)** operates only on a seeded **`~/AIAgentDemo`** folder added to the agent's `allowed_roots` for the demo run. Real files are never in scope.
- **Beat 4 (Security)** deliberately requests a path *outside* that sandbox (e.g. a system path) so the refusal is **real and reproducible**, not staged.
- `apply_ops` already uses trash-based deletion — even within the sandbox nothing is hard-deleted.
- The demo uses a dedicated run config; it must not touch production Keychain entries or the real audit log (use a demo run-id / scratch audit path).

## 10. Prerequisites & risks

| Item | Impact | Mitigation |
|------|--------|-----------|
| **Screen Recording grant** for the host terminal | Without it, recordings are black/desktop-only | `00_preflight.sh` detects + reports; user flips it once in System Settings |
| **Accessibility grant** for the host terminal | Without it, `System Events` can't send ⌘K / keystrokes / Approve-click | Same; detect + report, user grants once |
| Clean-build launch is slow | Wastes time if relaunched per beat | Launch once, keep alive |
| Approve-button AX targeting | Main automation fragility | Semantic AX target + manual-click fallback |
| Captions-only = silent video | Can feel "dead" | Accepted; optional music bed later |
| Retina capture is large/high-DPI | Big intermediates | Downscale to 1080p in assembly |

## 11. Out of scope / future

- Autonomous computer-use finale (revisit).
- Optional royalty-free music bed.
- Voiceover / TTS track.
- Branded SVG-rendered cards (vs. ffmpeg `drawtext` cards).
- Vertical (9:16) social cut.

## 12. Open questions for spec review

1. **Caption copy** (§3) — recruiter tone right, or want punchier / more technical?
2. **Spec location** — kept at `docs/superpowers/specs/` (skill default). Prefer the repo's `plans/` dir instead?
3. **Commit** — repo is on `main` with a large pre-existing uncommitted diff. Leave this spec uncommitted, or commit it on a dedicated branch?
4. **Demo run isolation** — confirm OK to launch the live app and create `~/AIAgentDemo`; confirm a scratch audit path so the real audit log stays untouched.
