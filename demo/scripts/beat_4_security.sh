#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

# Pre-open a small Terminal window tailing the ENCRYPTED audit log so the cutaway
# shows ciphertext (proves encryption + chaining).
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
