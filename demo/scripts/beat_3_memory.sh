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
