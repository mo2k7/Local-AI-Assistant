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
