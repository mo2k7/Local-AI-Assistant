#!/usr/bin/env bash
# Sourced helper — screen recording via ffmpeg avfoundation.
_REC_PID=""
record_start() {
  local out="$1" max="${2:-30}"
  local idx; idx="$(cat "${RAW_DIR}/.screen_idx" 2>/dev/null || echo 3)"
  "${FFMPEG}" -y -loglevel error \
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
