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
