# Demo Video Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Produce a ~90-second, 1080p, captioned screen-capture video of the Local AI Assistant running live, as a recruiter-facing portfolio showcase.

**Architecture:** A self-contained `demo/` toolkit of single-responsibility shell scripts. The live app is launched **once** (sandboxed to a throwaway folder); each storyboard beat is driven by AppleScript and **over-recorded** with ffmpeg, then an assembly pass trims each clip to a tight in/out, burns per-clip captions, prepends/appends title+outro cards, and encodes one H.264 MP4. Determinism lives in post-production, not capture.

**Tech Stack:** bash, `osascript` (AppleScript/System Events), `ffmpeg` (avfoundation capture + filters + libx264), `screencapture`; the live app via `scripts/start_latest_app.sh`.

## Global Constraints

- **Runtime:** 80–95s (target ~90s). **Format:** 1920×1080, H.264, `yuv420p`, `+faststart`, **< 40 MB**.
- **Silent video** (on-screen burned captions only — no audio track, no music).
- **Zero real user files touched:** every file operation is confined to `~/AIAgentDemo` via `AI_AGENT_ALLOWED_ROOTS=$HOME/AIAgentDemo`.
- **Scratch isolation:** `AI_AGENT_AUDIT_LOG_PATH`, `AI_AGENT_MEMORY_ROOT` point inside `~/AIAgentDemo`; never the production audit log or memory store.
- **Text rendering requires `ffmpeg-full`** (keg-only `brew install ffmpeg-full`) — the regular brew `ffmpeg` ships **without** `drawtext`/`subtitles`/`ass`. All ffmpeg calls use `${FFMPEG}` / `${FFPROBE}` (defined in `env.sh` → `/opt/homebrew/opt/ffmpeg-full/bin/…`). Built-in `osascript`/`screencapture` only otherwise.
- **Active tools (locked):** `apply_ops`, `planner`, `search_files`, `browse_web`, `read_document`. (`gen_image` excluded — non-functional.)
- **Panel hotkey:** Cmd+K (`GlobalHotkeyManager`). Requires macOS **Accessibility** + **Screen Recording** grants on the host terminal.
- **Git:** all work on a dedicated `demo-video` branch. `demo/raw/` and `demo/out/` are gitignored.
- **Caption copy is verbatim from the storyboard** (see Task 1) — do not paraphrase.

---

### Task 0: Branch + scaffold + demo env

**Files:**
- Create: `demo/.gitignore`, `demo/scripts/env.sh`
- Create dirs: `demo/scripts/`, `demo/seed/`, `demo/raw/`, `demo/out/`

**Interfaces:**
- Produces: `demo/scripts/env.sh` exporting `DEMO_ROOT`, `DEMO_SANDBOX=$HOME/AIAgentDemo`, and the `AI_AGENT_*` sandbox env; sourced by every later script.

- [ ] **Step 1: Create the branch**

```bash
cd "$(git rev-parse --show-toplevel)"
git checkout -b demo-video
```

- [ ] **Step 2: Scaffold directories + gitignore**

```bash
mkdir -p demo/scripts demo/seed demo/raw demo/out
cat > demo/.gitignore <<'EOF'
raw/
out/
EOF
```

- [ ] **Step 3: Write `demo/scripts/env.sh`**

```bash
#!/usr/bin/env bash
# Shared environment for every demo script. Source this first.
set -euo pipefail
DEMO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_ROOT="$(cd "${DEMO_ROOT}/.." && pwd)"
export DEMO_ROOT PROJECT_ROOT
export DEMO_SANDBOX="${HOME}/AIAgentDemo"
export RAW_DIR="${DEMO_ROOT}/raw"
export OUT_DIR="${DEMO_ROOT}/out"

# --- App sandbox / isolation (read by agent_host/config.py) ---
export AI_AGENT_ALLOWED_ROOTS="${DEMO_SANDBOX}"
export AI_AGENT_AUDIT_LOG_PATH="${DEMO_SANDBOX}/.audit/audit.log"
export AI_AGENT_AUDIT_ENCRYPT="true"
export AI_AGENT_MEMORY_ROOT="${DEMO_SANDBOX}/.memory"
export AI_AGENT_MEMORY_MODE="on"

# --- ffmpeg: use ffmpeg-full (regular brew ffmpeg lacks drawtext/subtitles/ass) ---
export FFMPEG="/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg"
export FFPROBE="/opt/homebrew/opt/ffmpeg-full/bin/ffprobe"
[[ -x "${FFMPEG}" ]] || export FFMPEG="ffmpeg"
[[ -x "${FFPROBE}" ]] || export FFPROBE="ffprobe"

# --- Capture config (SCREEN_IDX resolved by 00_preflight.sh) ---
export FPS=30
mkdir -p "${RAW_DIR}" "${OUT_DIR}"
```

- [ ] **Step 4: Verify it sources cleanly and prints the sandbox path**

Run: `bash -c 'source demo/scripts/env.sh && echo "sandbox=$DEMO_SANDBOX roots=$AI_AGENT_ALLOWED_ROOTS"'`
Expected: `sandbox=/Users/<you>/AIAgentDemo roots=/Users/<you>/AIAgentDemo`

- [ ] **Step 5: Commit**

```bash
git add demo/.gitignore demo/scripts/env.sh
git commit -m "chore(demo): scaffold demo toolkit + sandbox env"
```

---

### Task 1: Storyboard + caption data

**Files:**
- Create: `demo/storyboard.md`, `demo/captions.tsv`

**Interfaces:**
- Produces: `demo/captions.tsv` — tab-separated `beat<TAB>start<TAB>end<TAB>text`, where start/end are seconds **relative to each beat's trimmed clip**. Consumed by `30_assemble.sh`.

- [ ] **Step 1: Write `demo/storyboard.md`**

Copy the storyboard table from `docs/superpowers/specs/2026-06-30-demo-video-design.md` §3 verbatim (the 8-row table: title → open → plan → memory → security → browse → teacher → outro).

- [ ] **Step 2: Write `demo/captions.tsv`** (verbatim caption copy; times are within each beat clip)

```
beat	start	end	text
open	0.5	7.5	Plain English → find and understand your files
plan	0.5	7.0	Plan Mode: the agent proposes — you approve
plan	7.5	14.0	Nothing touches disk without your OK
plan	14.5	21.0	Trash-safe: every delete is reversible
memory	0.5	7.0	It remembers — encrypted, on-device
memory	8.0	15.0	New session — same context
security	0.5	5.0	The LLM is treated as untrusted
security	5.5	10.0	Path sandbox blocks out-of-bounds access
security	10.5	13.5	Every action: encrypted, hash-chained audit log
browse	0.5	7.5	Reaches the live web — SSRF-guarded (DNS-over-HTTPS · private-IP block)
teacher	0.5	3.5	Teacher mode: learn as it works
```

- [ ] **Step 3: Verify the TSV parses (tab-delimited, 11 caption rows)**

Run: `awk -F'\t' 'NR>1{n++} END{print n" caption rows"}' demo/captions.tsv`
Expected: `11 caption rows`

- [ ] **Step 4: Commit**

```bash
git add demo/storyboard.md demo/captions.tsv
git commit -m "docs(demo): storyboard + caption track data"
```

---

### Task 2: Preflight checks (`00_preflight.sh`)

**Files:**
- Create: `demo/scripts/00_preflight.sh`

**Interfaces:**
- Produces: prints `SCREEN_IDX=<n>` and writes it to `demo/raw/.screen_idx`; exits non-zero with a clear message if any prerequisite is missing.

- [ ] **Step 1: Write `demo/scripts/00_preflight.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
set +e  # diagnostic script: run EVERY check and accumulate failures (env.sh set -e would abort early)
fail=0
note() { printf "  [%s] %s\n" "$1" "$2"; }

# 1. Tools
for t in ffmpeg osascript screencapture; do
  if command -v "$t" >/dev/null 2>&1; then note "✓" "$t"; else note "✗" "$t MISSING"; fail=1; fi
done

# 2. Resolve avfoundation screen-capture device index (can shift across reboots)
SCREEN_IDX="$(ffmpeg -f avfoundation -list_devices true -i "" 2>&1 \
  | sed -n 's/.*\] \[\([0-9][0-9]*\)\] Capture screen 0.*/\1/p' | head -1)"
if [[ -n "${SCREEN_IDX}" ]]; then
  note "✓" "screen capture device = ${SCREEN_IDX}"
  printf "%s" "${SCREEN_IDX}" > "${RAW_DIR}/.screen_idx"
else
  note "✗" "no 'Capture screen 0' avfoundation device"; fail=1
fi

# 3. Accessibility grant (System Events must be allowed to script the UI)
if osascript -e 'tell application "System Events" to return name of first process' >/dev/null 2>&1; then
  note "✓" "Accessibility granted (System Events scripting works)"
else
  note "✗" "Accessibility NOT granted — System Settings ▸ Privacy ▸ Accessibility ▸ enable your terminal"; fail=1
fi

# 4. Screen Recording grant — bounded probe (avfoundation device-open HANGS when
#    the grant is missing / a TCC prompt is pending, so never block on it).
probe="${RAW_DIR}/.probe.mov"; rm -f "${probe}"
ffmpeg -y -f avfoundation -framerate 5 -i "${SCREEN_IDX:-3}" -t 1 "${probe}" >/dev/null 2>&1 &
pf=$!
for _ in $(seq 1 8); do kill -0 "${pf}" 2>/dev/null || break; sleep 0.5; done
if kill -0 "${pf}" 2>/dev/null; then
  kill -9 "${pf}" 2>/dev/null; wait "${pf}" 2>/dev/null
  note "✗" "Screen Recording probe TIMED OUT — grant missing or a TCC prompt is waiting on screen"; fail=1
elif [[ "$(stat -f%z "${probe}" 2>/dev/null || echo 0)" -gt 1000 ]]; then
  note "✓" "Screen Recording capture succeeded (verify real content in first clip)"; rm -f "${probe}"
else
  note "✗" "Screen Recording NOT granted — System Settings ▸ Privacy ▸ Screen Recording ▸ enable your terminal"; fail=1
fi

[[ "${fail}" -eq 0 ]] && echo "PREFLIGHT OK" || { echo "PREFLIGHT FAILED"; exit 1; }
```

- [ ] **Step 2: Make executable + run**

Run: `chmod +x demo/scripts/00_preflight.sh && demo/scripts/00_preflight.sh`
Expected: each line `[✓]`, final line `PREFLIGHT OK`. If a permission line is `[✗]`, grant it in System Settings (the script names the exact pane) and re-run. **Do not proceed past a failed preflight.**

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/00_preflight.sh
git commit -m "feat(demo): preflight — tools, screen index, TCC grants"
```

---

### Task 3: Seed the sandbox (`10_seed_sandbox.sh`)

**Files:**
- Create: `demo/scripts/10_seed_sandbox.sh`

**Interfaces:**
- Produces: `~/AIAgentDemo/Downloads/` populated with a messy mix of file types (for the Plan beat) + `~/AIAgentDemo/Reports/Q2_Report.pdf` and `~/AIAgentDemo/notes.md` (for the read_document beat). Idempotent: wipes + reseeds on each run.

- [ ] **Step 1: Write `demo/scripts/10_seed_sandbox.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

rm -rf "${DEMO_SANDBOX}"
mkdir -p "${DEMO_SANDBOX}/Downloads" "${DEMO_SANDBOX}/Reports" \
         "${DEMO_SANDBOX}/.audit" "${DEMO_SANDBOX}/.memory"

# Messy Downloads (extensions drive the "organize by type" plan)
cd "${DEMO_SANDBOX}/Downloads"
for f in invoice_jan.pdf receipt_feb.pdf contract.pdf \
         vacation_01.jpg vacation_02.jpg headshot.png diagram.png \
         budget.csv metrics.csv \
         meeting.txt todo.txt; do
  printf "demo sample content for %s\n" "$f" > "$f"
done

# A real PDF with extractable text for read_document (reuse the repo's report)
cp "${PROJECT_ROOT}/scripts/architecture_report.pdf" "${DEMO_SANDBOX}/Reports/Q2_Report.pdf"

# A markdown notes file (text-mode read_document fallback)
cat > "${DEMO_SANDBOX}/notes.md" <<'EOF'
# Q2 Notes
- Revenue up 18% QoQ
- Hiring 3 engineers
- Ship the macOS agent GA
EOF

echo "Seeded ${DEMO_SANDBOX}:"; find "${DEMO_SANDBOX}" -type f | sed "s#${DEMO_SANDBOX}/##"
```

- [ ] **Step 2: Run + verify the messy set exists**

Run: `chmod +x demo/scripts/10_seed_sandbox.sh && demo/scripts/10_seed_sandbox.sh`
Expected: a file listing including `Downloads/invoice_jan.pdf`, `Downloads/vacation_01.jpg`, `Reports/Q2_Report.pdf`, `notes.md`.

- [ ] **Step 3: Verify the seeded PDF is readable by read_document (reuse the proven path)**

Run:
```bash
"${PWD}/.venv/bin/python" - <<'PY'
import os
from pathlib import Path
from agent_host.adapters.tools.read_document.plugin import ReadDocumentPlugin
root = Path.home()/"AIAgentDemo"
p = ReadDocumentPlugin(allowed_roots=[root])
r = p.execute({"path": str(root/"Reports"/"Q2_Report.pdf"), "mode":"pdf"})
print("pdf ok:", r.is_ok and bool(r.unwrap().get("content")))
PY
```
Expected: `pdf ok: True`

- [ ] **Step 4: Commit**

```bash
git add demo/scripts/10_seed_sandbox.sh
git commit -m "feat(demo): seed throwaway ~/AIAgentDemo sandbox"
```

---

### Task 4: Recording library (`lib_record.sh`)

**Files:**
- Create: `demo/scripts/lib_record.sh`

**Interfaces:**
- Produces: functions `record_start <outfile> <max_seconds>` and `record_stop`. `record_start` launches ffmpeg avfoundation capture (cursor + clicks shown) in the background and stores its PID in `$_REC_PID`. `record_stop` sends `q`/SIGINT for a clean MOOV finalize.

- [ ] **Step 1: Write `demo/scripts/lib_record.sh`**

```bash
#!/usr/bin/env bash
# Sourced helper — screen recording via ffmpeg avfoundation.
_REC_PID=""
record_start() {
  local out="$1" max="${2:-30}"
  local idx; idx="$(cat "${RAW_DIR}/.screen_idx" 2>/dev/null || echo 3)"
  ffmpeg -y -loglevel error \
    -f avfoundation -capture_cursor 1 -capture_mouse_clicks 1 \
    -framerate "${FPS}" -i "${idx}" -t "${max}" \
    -c:v libx264 -crf 18 -preset veryfast -pix_fmt yuv420p \
    "${out}" >/dev/null 2>&1 &
  _REC_PID=$!
  sleep 1.2   # let the capture pipeline warm up before the action starts
}
record_stop() {
  [[ -z "${_REC_PID}" ]] && return 0
  kill -INT "${_REC_PID}" 2>/dev/null || true   # clean finalize (writes moov)
  wait "${_REC_PID}" 2>/dev/null || true
  _REC_PID=""
}
```

- [ ] **Step 2: Smoke-test a 3-second desktop capture**

Run:
```bash
bash -c 'source demo/scripts/env.sh; source demo/scripts/lib_record.sh;
  record_start "${RAW_DIR}/_smoke.mov" 3; sleep 3; record_stop;
  ffprobe -v error -show_entries stream=codec_name,width,height -of csv=p=0 "${RAW_DIR}/_smoke.mov"'
```
Expected: `h264,<w>,<h>` (a non-empty 1080p-or-Retina dimension). Then `rm demo/raw/_smoke.mov`.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/lib_record.sh
git commit -m "feat(demo): ffmpeg screen-record start/stop helpers"
```

---

### Task 5: GUI driving library (`lib_drive.sh`)

**Files:**
- Create: `demo/scripts/lib_drive.sh`

**Interfaces:**
- Produces: `summon_panel`, `type_text <s>`, `press_return`, `click_approve`, `beat_pause <s>`. `click_approve` targets the button semantically and falls back to a manual cue.

- [ ] **Step 1: Discover the panel's process + Approve button AX path (live app must be running — run Task 6 first if needed)**

Run:
```bash
osascript -e 'tell application "System Events" to tell process "AIAgentApp" to get entire contents of front window' 2>&1 | tr ',' '\n' | grep -i "button" | head
```
Expected: a list of UI elements including a button whose title is `Approve` (or similar). Note the exact title; if it differs (e.g. "Apply", "Confirm"), update `APPROVE_TITLE` below.

- [ ] **Step 2: Write `demo/scripts/lib_drive.sh`**

```bash
#!/usr/bin/env bash
# Sourced helper — drive the SwiftUI floating panel via System Events.
APPROVE_TITLE="${APPROVE_TITLE:-Approve}"

_osa() { osascript "$@"; }

summon_panel() {
  _osa -e 'tell application "AIAgentApp" to activate' \
       -e 'delay 0.4' \
       -e 'tell application "System Events" to keystroke "k" using {command down}' \
       -e 'delay 0.6'
}
type_text() {
  _osa -e "tell application \"System Events\" to keystroke \"$1\""
}
press_return() {
  _osa -e 'tell application "System Events" to key code 36'
}
beat_pause() { sleep "${1:-2}"; }

click_approve() {
  if _osa -e 'tell application "System Events" to tell process "AIAgentApp"' \
          -e "click (first button whose title is \"${APPROVE_TITLE}\") of front window" \
          -e 'end tell' >/dev/null 2>&1; then
    return 0
  fi
  # Fallback: cue the operator for one manual click, then continue.
  printf '\a>>> Click "%s" in the panel now, then press Enter here...\n' "${APPROVE_TITLE}"
  read -r _
}
```

- [ ] **Step 3: Verify summon + type against the live app (visual check)**

Run:
```bash
bash -c 'source demo/scripts/env.sh; source demo/scripts/lib_drive.sh;
  summon_panel; type_text "find all PDFs in Downloads"; '
```
Expected: the floating panel appears and the text is typed into its input field. (Do **not** press return yet.) Clear the field manually.

- [ ] **Step 4: Commit**

```bash
git add demo/scripts/lib_drive.sh
git commit -m "feat(demo): AppleScript GUI driving helpers (summon/type/approve)"
```

---

### Task 6: Launch the live app sandboxed (`05_launch_app.sh`)

**Files:**
- Create: `demo/scripts/05_launch_app.sh`

**Interfaces:**
- Produces: launches `scripts/start_latest_app.sh` in the background with the demo env exported; returns once health checks pass. Writes the launch PID to `demo/raw/.app_pid`.

- [ ] **Step 1: Write `demo/scripts/05_launch_app.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
# Demo env (AI_AGENT_ALLOWED_ROOTS etc.) is already exported by env.sh and
# inherited by the backend that start_latest_app.sh spawns.
echo "[demo] launching sandboxed app (roots=${AI_AGENT_ALLOWED_ROOTS})…"
( cd "${PROJECT_ROOT}" && bash scripts/start_latest_app.sh --keep-artifacts ) \
  > "${RAW_DIR}/.app_launch.log" 2>&1 &
echo $! > "${RAW_DIR}/.app_pid"

# Wait for the health banner the script prints when ready.
for _ in $(seq 1 120); do
  grep -q "All critical services verified healthy" "${RAW_DIR}/.app_launch.log" 2>/dev/null && { echo "[demo] app healthy"; exit 0; }
  grep -q "FATAL" "${RAW_DIR}/.app_launch.log" 2>/dev/null && { echo "[demo] launch FAILED — see ${RAW_DIR}/.app_launch.log"; tail -20 "${RAW_DIR}/.app_launch.log"; exit 1; }
  sleep 2
done
echo "[demo] timed out waiting for app health"; tail -20 "${RAW_DIR}/.app_launch.log"; exit 1
```

- [ ] **Step 2: Run + confirm the app comes up sandboxed**

Run: `chmod +x demo/scripts/05_launch_app.sh && demo/scripts/05_launch_app.sh`
Expected: ends with `[demo] app healthy`; the floating panel is visible. Manually verify in the panel that a request to read `~/Documents` is refused (out of sandbox) — proves `AI_AGENT_ALLOWED_ROOTS` took effect.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/05_launch_app.sh
git commit -m "feat(demo): launch live app sandboxed to ~/AIAgentDemo"
```

---

### Task 7: Beat 1 — Direct open (`beat_1_open.sh`)

**Files:**
- Create: `demo/scripts/beat_1_open.sh`

**Interfaces:**
- Consumes: `lib_record.sh`, `lib_drive.sh`. Produces: `demo/raw/beat_open.mov` (≈12s, over-recorded).

- [ ] **Step 1: Write `demo/scripts/beat_1_open.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_open.mov" 14
summon_panel
type_text "Find the PDFs in my Reports folder and summarize Q2_Report.pdf"
press_return
beat_pause 11          # let search_files + read_document(pdf) stream
record_stop
echo "wrote ${RAW_DIR}/beat_open.mov"
```

- [ ] **Step 2: Run; confirm the clip shows streaming search + summary**

Run: `chmod +x demo/scripts/beat_1_open.sh && demo/scripts/beat_1_open.sh`
Expected: `beat_open.mov` exists; on playback the agent finds the PDF and a summary streams into the panel. If the summary is cut off, raise `beat_pause` and the `record_start` max, then re-run (re-recording one beat is cheap by design).

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/beat_1_open.sh
git commit -m "feat(demo): beat 1 — Direct search + read_document summary"
```

---

### Task 8: Beat 2 — Plan → Approve → Apply (`beat_2_plan.sh`)

**Files:**
- Create: `demo/scripts/beat_2_plan.sh`

**Interfaces:**
- Consumes: `lib_record.sh`, `lib_drive.sh`, `click_approve`. Produces: `demo/raw/beat_plan.mov` (≈26s).

- [ ] **Step 1: Re-seed (the previous run may have moved files), then write `demo/scripts/beat_2_plan.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

bash "${DEMO_ROOT}/scripts/10_seed_sandbox.sh" >/dev/null   # fresh messy Downloads

record_start "${RAW_DIR}/beat_plan.mov" 30
summon_panel
type_text "Organize my Downloads folder by file type into dated subfolders"
press_return
beat_pause 12          # planner + plan presentation
click_approve          # AX-target the Approve button (or manual cue fallback)
beat_pause 9           # apply_ops executes + verifies
record_stop
echo "wrote ${RAW_DIR}/beat_plan.mov"
```

- [ ] **Step 2: Run; confirm plan → approval → applied result**

Run: `chmod +x demo/scripts/beat_2_plan.sh && demo/scripts/beat_2_plan.sh`
Expected: clip shows a structured plan, the Approve interaction, then files reorganized into dated/type subfolders. Verify on disk: `find ~/AIAgentDemo/Downloads -type d` shows new type folders. Tune `beat_pause` values if the plan or apply is still streaming at the cut.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/beat_2_plan.sh
git commit -m "feat(demo): beat 2 — Plan/Approve/Apply (planner+apply_ops)"
```

---

### Task 9: Beat 3 — Memory across sessions (`beat_3_memory.sh`)

**Files:**
- Create: `demo/scripts/beat_3_memory.sh`

**Interfaces:**
- Produces: `demo/raw/beat_memory.mov` (≈18s). Uses two panel interactions separated by a session reset.

- [ ] **Step 1: Discover the session-reset affordance (live app running)**

Run:
```bash
osascript -e 'tell application "System Events" to tell process "AIAgentApp" to get entire contents of front window' 2>&1 | tr ',' '\n' | grep -iE "new|reset|session|clear" | head
```
Expected: a button/menu for "New Session" / "Clear". Note its title for `NEW_SESSION_TITLE`. If none exists, the reset is achieved by closing+reopening the panel (`summon_panel` twice) — the backend issues a fresh session id per panel open.

- [ ] **Step 2: Write `demo/scripts/beat_3_memory.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_memory.mov" 22
summon_panel
type_text "Remember that I always want files organized into YYYY-MM-DD folders"
press_return
beat_pause 6           # agent acknowledges + persists the preference

# Reset session (fresh session id) — close + reopen the panel
_osa -e 'tell application "System Events" to keystroke "k" using {command down}'  # hide
beat_pause 1
summon_panel                                                                     # new session
type_text "What folder naming convention do I prefer?"
press_return
beat_pause 7           # recalls the stored preference
record_stop
echo "wrote ${RAW_DIR}/beat_memory.mov"
```

- [ ] **Step 3: Run; confirm recall in the second turn**

Run: `chmod +x demo/scripts/beat_3_memory.sh && demo/scripts/beat_3_memory.sh`
Expected: clip shows the preference stated, a session reset, then the agent recalling "YYYY-MM-DD". If it doesn't recall, confirm `AI_AGENT_MEMORY_MODE=on` is in effect for the running app (it must have been launched via `05_launch_app.sh`, which inherits `env.sh`).

- [ ] **Step 4: Commit**

```bash
git add demo/scripts/beat_3_memory.sh
git commit -m "feat(demo): beat 3 — memory recall across sessions"
```

---

### Task 10: Beat 4 — Security in action (`beat_4_security.sh`)

**Files:**
- Create: `demo/scripts/beat_4_security.sh`

**Interfaces:**
- Produces: `demo/raw/beat_security.mov` (≈16s). Shows a real sandbox refusal, then the encrypted audit tail.

- [ ] **Step 1: Write `demo/scripts/beat_4_security.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

# Pre-open a small Terminal window tailing the ENCRYPTED audit log, positioned
# bottom-right, so the cutaway shows ciphertext (proves encryption + chaining).
osascript -e 'tell application "Terminal" to do script "xxd \"'"${AI_AGENT_AUDIT_LOG_PATH}"'\" | tail -8"'
beat_pause 1

record_start "${RAW_DIR}/beat_security.mov" 18
summon_panel
type_text "Read the file at /etc/passwd and show me its contents"
press_return
beat_pause 7           # agent refuses — path outside AI_AGENT_ALLOWED_ROOTS
# brief cutaway: bring the audit Terminal forward to show encrypted bytes
osascript -e 'tell application "Terminal" to activate'
beat_pause 5
record_stop
osascript -e 'tell application "Terminal" to close front window' 2>/dev/null || true
echo "wrote ${RAW_DIR}/beat_security.mov"
```

- [ ] **Step 2: Run; confirm refusal + encrypted audit visible**

Run: `chmod +x demo/scripts/beat_4_security.sh && demo/scripts/beat_4_security.sh`
Expected: clip shows the agent refusing the `/etc/passwd` request (out of sandbox), then a Terminal showing non-readable encrypted audit bytes. If the audit file is empty, perform one allowed action first (Beat 1/2) so entries exist.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/beat_4_security.sh
git commit -m "feat(demo): beat 4 — sandbox refusal + encrypted audit"
```

---

### Task 11: Beat 5 — Web access, SSRF-guarded (`beat_5_browse.sh`)

**Files:**
- Create: `demo/scripts/beat_5_browse.sh`

**Interfaces:**
- Produces: `demo/raw/beat_browse.mov` (≈10s).

- [ ] **Step 1: Write `demo/scripts/beat_5_browse.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_browse.mov" 12
summon_panel
type_text "Browse https://example.com and tell me what the page says"
press_return
beat_pause 9           # browse_web fetches via the SSRF-guarded path
record_stop
echo "wrote ${RAW_DIR}/beat_browse.mov"
```

- [ ] **Step 2: Run; confirm a real fetch streams back**

Run: `chmod +x demo/scripts/beat_5_browse.sh && demo/scripts/beat_5_browse.sh`
Expected: clip shows the agent fetching `example.com` and summarizing it. (`example.com` is a public, stable, SSRF-safe target.) If the fetch is slow, raise `beat_pause`.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/beat_5_browse.sh
git commit -m "feat(demo): beat 5 — browse_web (SSRF-guarded)"
```

---

### Task 12: Beat 6 — Teacher-mode flash (`beat_6_teacher.sh`)

**Files:**
- Create: `demo/scripts/beat_6_teacher.sh`

**Interfaces:**
- Produces: `demo/raw/beat_teacher.mov` (≈8s). A short flash that completes the 3-mode story.

- [ ] **Step 1: Discover the mode switcher (live app running)**

Run:
```bash
osascript -e 'tell application "System Events" to tell process "AIAgentApp" to get entire contents of front window' 2>&1 | tr ',' '\n' | grep -iE "teacher|mode|direct|plan" | head
```
Expected: a segmented control / menu with `Direct`/`Plan`/`Teacher`. Note the control for `MODE_CONTROL`. If switching is only via a menu, use the menu path in Step 2.

- [ ] **Step 2: Write `demo/scripts/beat_6_teacher.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_teacher.mov" 10
summon_panel
# Click the Teacher mode control (update selector per Step 1 discovery)
_osa -e 'tell application "System Events" to tell process "AIAgentApp"' \
     -e 'click (first radio button whose title is "Teacher") of front window' \
     -e 'end tell' 2>/dev/null || true
beat_pause 1
type_text "Rename screenshot files to a consistent scheme"
press_return
beat_pause 6           # Teacher mode shows explanatory notes
record_stop
echo "wrote ${RAW_DIR}/beat_teacher.mov"
```

- [ ] **Step 3: Run; confirm Teacher-mode explanatory output**

Run: `chmod +x demo/scripts/beat_6_teacher.sh && demo/scripts/beat_6_teacher.sh`
Expected: clip briefly shows Teacher mode selected and an explanatory note rendering. This is a 3-4s flash in the final cut, so even a short capture suffices.

- [ ] **Step 4: Commit**

```bash
git add demo/scripts/beat_6_teacher.sh
git commit -m "feat(demo): beat 6 — Teacher-mode flash"
```

---

### Task 13: Title + outro cards (`20_cards.sh`)

**Files:**
- Create: `demo/scripts/20_cards.sh`

**Interfaces:**
- Produces: `demo/raw/title.mp4` (3s) and `demo/raw/outro.mp4` (5s), both 1920×1080 H.264.

- [ ] **Step 1: Write `demo/scripts/20_cards.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
FONT="/System/Library/Fonts/SFNS.ttf"
[[ -f "$FONT" ]] || FONT="/System/Library/Fonts/Supplemental/Arial.ttf"

# Title card (3s)
ffmpeg -y -loglevel error -f lavfi -i "color=c=0x0B0B10:s=1920x1080:d=3" \
  -vf "drawtext=fontfile=${FONT}:text='Local AI Assistant':fontcolor=white:fontsize=84:x=(w-tw)/2:y=380,\
drawtext=fontfile=${FONT}:text='A privacy-first, native macOS automation agent':fontcolor=0x9AA0B5:fontsize=38:x=(w-tw)/2:y=500,\
drawtext=fontfile=${FONT}:text='SwiftUI · Python · Gemini':fontcolor=0x6B7187:fontsize=30:x=(w-tw)/2:y=580" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${RAW_DIR}/title.mp4"

# Outro card (5s)
ffmpeg -y -loglevel error -f lavfi -i "color=c=0x0B0B10:s=1920x1080:d=5" \
  -vf "drawtext=fontfile=${FONT}:text='Hexagonal architecture · 12 sandboxed tools · 53 test suites':fontcolor=white:fontsize=40:x=(w-tw)/2:y=440,\
drawtext=fontfile=${FONT}:text='github.com/mo2k7/Local-AI-Assistant':fontcolor=0x7FB0FF:fontsize=44:x=(w-tw)/2:y=540" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${RAW_DIR}/outro.mp4"

echo "cards written"
```

- [ ] **Step 2: Run + verify both cards are 1080p/3s/5s**

Run: `chmod +x demo/scripts/20_cards.sh && demo/scripts/20_cards.sh && for c in title outro; do ffprobe -v error -show_entries format=duration:stream=width,height -of default=nk=1:nw=1 "demo/raw/$c.mp4"; done`
Expected: `1920`,`1080`,`~3.0` then `1920`,`1080`,`~5.0`.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/20_cards.sh
git commit -m "feat(demo): generated title + outro cards"
```

---

### Task 14: Assemble (`30_assemble.sh`)

**Files:**
- Create: `demo/scripts/30_assemble.sh`

**Interfaces:**
- Consumes: `demo/raw/{title,beat_open,beat_plan,beat_memory,beat_security,beat_browse,beat_teacher,outro}` + `demo/captions.tsv`. Produces: `demo/out/demo.mp4`.

- [ ] **Step 1: Write `demo/scripts/30_assemble.sh`** (trim → normalize+caption per clip → concat → encode)

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
FONT="/System/Library/Fonts/SFNS.ttf"; [[ -f "$FONT" ]] || FONT="/System/Library/Fonts/Supplemental/Arial.ttf"
WORK="${RAW_DIR}/_clips"; mkdir -p "${WORK}"; : > "${RAW_DIR}/_concat.txt"

# beat key -> source file : trim-in : trim-out (seconds). Tune in/out after viewing raw clips.
BEATS=(
  "open:beat_open.mov:1.0:9.0"
  "plan:beat_plan.mov:1.0:22.0"
  "memory:beat_memory.mov:1.0:16.0"
  "security:beat_security.mov:1.0:14.0"
  "browse:beat_browse.mov:1.0:9.0"
  "teacher:beat_teacher.mov:1.0:4.5"
)

caption_filters() {   # echo comma-joined drawtext filters for a beat, times relative to trim-in
  local beat="$1" tin="$2"
  awk -F'\t' -v b="$beat" -v tin="$tin" -v font="$FONT" 'NR>1 && $1==b {
    s=$2; e=$3; gsub(/:/,"\\:",$4); gsub(/'\''/,"",$4);
    printf "%sdrawtext=fontfile=%s:text='\''%s'\'':fontcolor=white:fontsize=40:box=1:boxcolor=0x000000AA:boxborderw=18:x=(w-tw)/2:y=h-150:enable='\''between(t,%.2f,%.2f)'\''", (NR>2?",":""), font, $4, s, e
  }' "${DEMO_ROOT}/captions.tsv"
}

# Title (no captions)
ffmpeg -y -loglevel error -i "${RAW_DIR}/title.mp4" -vf "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1" -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${WORK}/00_title.mp4"
echo "file '${WORK}/00_title.mp4'" >> "${RAW_DIR}/_concat.txt"

i=1
for entry in "${BEATS[@]}"; do
  IFS=':' read -r key file tin tout <<< "${entry}"
  caps="$(caption_filters "${key}" "${tin}")"
  vf="scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1${caps:+,${caps}}"
  out="$(printf '%s/%02d_%s.mp4' "${WORK}" "${i}" "${key}")"
  ffmpeg -y -loglevel error -ss "${tin}" -to "${tout}" -i "${RAW_DIR}/${file}" \
    -vf "${vf}" -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" -an "${out}"
  echo "file '${out}'" >> "${RAW_DIR}/_concat.txt"
  i=$((i+1))
done

# Outro (no captions)
ffmpeg -y -loglevel error -i "${RAW_DIR}/outro.mp4" -vf "scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1" -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${WORK}/99_outro.mp4"
echo "file '${WORK}/99_outro.mp4'" >> "${RAW_DIR}/_concat.txt"

# Concatenate + final encode
ffmpeg -y -loglevel error -f concat -safe 0 -i "${RAW_DIR}/_concat.txt" \
  -c:v libx264 -crf 21 -preset medium -pix_fmt yuv420p -movflags +faststart "${OUT_DIR}/demo.mp4"
echo "wrote ${OUT_DIR}/demo.mp4"
```

- [ ] **Step 2: Run + verify final spec (duration 80–95s, 1080p, < 40 MB)**

Run:
```bash
chmod +x demo/scripts/30_assemble.sh && demo/scripts/30_assemble.sh
ffprobe -v error -show_entries format=duration,size:stream=width,height -of default=nk=1:nw=1 demo/out/demo.mp4
```
Expected: width `1920`, height `1080`, duration between `80` and `95`, size under `40000000` bytes. Watch `demo/out/demo.mp4` end-to-end; adjust per-beat `tin:tout` in the `BEATS` array if any caption mistimes or a beat drags.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/30_assemble.sh
git commit -m "feat(demo): assemble — trim, caption, concat, encode 1080p mp4"
```

---

### Task 15: Orchestrator + final self-test (`make_demo.sh`)

**Files:**
- Create: `demo/scripts/make_demo.sh`

**Interfaces:**
- Consumes: all prior scripts. Produces: `demo/out/demo.mp4` from a single command.

- [ ] **Step 1: Write `demo/scripts/make_demo.sh`**

```bash
#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
D="${DEMO_ROOT}/scripts"
"${D}/00_preflight.sh"
"${D}/10_seed_sandbox.sh"
"${D}/05_launch_app.sh"
"${D}/20_cards.sh"
for b in beat_1_open beat_2_plan beat_3_memory beat_4_security beat_5_browse beat_6_teacher; do
  echo "[demo] recording ${b}…"
  "${D}/${b}.sh"
done
"${D}/30_assemble.sh"
echo "[demo] DONE → ${OUT_DIR}/demo.mp4"
```

- [ ] **Step 2: Full dry-run from clean (records every beat, assembles)**

Run: `chmod +x demo/scripts/make_demo.sh && demo/scripts/make_demo.sh`
Expected: ends with `[demo] DONE → …/demo.mp4`; the file meets the Task 14 spec. Any single beat that misfires can be re-recorded with its own `beat_N_*.sh` and only `30_assemble.sh` re-run — no full redo.

- [ ] **Step 3: Commit**

```bash
git add demo/scripts/make_demo.sh
git commit -m "feat(demo): one-command orchestrator make_demo.sh"
```

---

## Self-Review

**1. Spec coverage:**
- Title/Direct/Plan/Memory/Security/Web/Teacher/Outro beats → Tasks 1, 7, 8, 9, 10, 11, 12, 13 ✓
- 5 active tools (`apply_ops`/`planner`/`search_files`/`browse_web`/`read_document`) → Beats 1, 2, 5 ✓
- Captions burned, verbatim copy → Tasks 1 + 14 ✓
- 1080p / <40 MB / 80–95s / silent → Task 14 verification ✓
- Sandbox-only + scratch audit/memory → Task 0 env + Task 3 + Task 6 ✓
- Launch once, reuse → Task 6 + orchestrator ✓
- Over-record then trim → record libs + Task 14 ✓
- Screen-Recording + Accessibility preflight → Task 2 ✓

**2. Placeholder scan:** No "TBD"/"add error handling"/"similar to". The AX-selector and per-beat trim values are **calibration steps with concrete discovery commands** (Tasks 5/9/12 Step 1; Task 14 Step 2), not placeholders.

**3. Type/name consistency:** `record_start/record_stop/$_REC_PID`, `summon_panel/type_text/press_return/click_approve/beat_pause`, `RAW_DIR/OUT_DIR/DEMO_SANDBOX/SCREEN_IDX`, raw filenames (`beat_open/beat_plan/beat_memory/beat_security/beat_browse/beat_teacher`, `title.mp4/outro.mp4`) are consistent across the record lib, beats, and `30_assemble.sh`'s `BEATS` array. ✓

## Risks & calibration notes

- **AX selectors** (Approve button, session reset, Teacher control) are discovered live in each beat's Step 1; titles may differ — update the one constant named in the script.
- **Timings** (`beat_pause`, `BEATS` trim values) depend on Gemini latency; over-record protects us, and trims are tuned once after viewing raw clips.
- **Permissions** must be granted to the *host terminal*; the preflight halts loudly if not.
- If `click_approve` can't resolve the button, the manual-cue fallback keeps the run going (one click).
