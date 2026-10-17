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
