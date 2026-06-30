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
SCREEN_IDX="$("${FFMPEG}" -f avfoundation -list_devices true -i "" 2>&1 \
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
"${FFMPEG}" -y -f avfoundation -framerate 5 -i "${SCREEN_IDX:-3}" -t 1 "${probe}" >/dev/null 2>&1 &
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
