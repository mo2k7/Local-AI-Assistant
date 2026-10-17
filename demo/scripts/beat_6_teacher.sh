#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_teacher.mov" 10
summon_panel
# Click the Teacher mode control (selector confirmed via live AX discovery).
_osa -e 'tell application "System Events" to tell process "AIAgentApp"' \
     -e 'click (first radio button whose title is "Teacher") of front window' \
     -e 'end tell' 2>/dev/null || true
beat_pause 1
type_text "Rename screenshot files to a consistent scheme"
press_return
beat_pause 6           # Teacher mode shows explanatory notes
record_stop
echo "wrote ${RAW_DIR}/beat_teacher.mov"
