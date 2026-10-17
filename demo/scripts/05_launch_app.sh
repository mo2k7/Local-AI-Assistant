#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
# Demo env (AI_AGENT_ALLOWED_ROOTS etc.) is already exported by env.sh and
# inherited by the backend that start_latest_app.sh spawns.
echo "[demo] launching sandboxed app (roots=${AI_AGENT_ALLOWED_ROOTS})…"
( cd "${PROJECT_ROOT}" && bash scripts/start_latest_app.sh --keep-artifacts ) \
  > "${RAW_DIR}/.app_launch.log" 2>&1 &
echo $! > "${RAW_DIR}/.app_pid"

# Wait for the health banner the script prints when ready.
for _ in $(seq 1 180); do
  grep -q "All critical services verified healthy" "${RAW_DIR}/.app_launch.log" 2>/dev/null && { echo "[demo] app healthy"; exit 0; }
  grep -q "FATAL" "${RAW_DIR}/.app_launch.log" 2>/dev/null && { echo "[demo] launch FAILED — see ${RAW_DIR}/.app_launch.log"; tail -20 "${RAW_DIR}/.app_launch.log"; exit 1; }
  sleep 2
done
echo "[demo] timed out waiting for app health"; tail -20 "${RAW_DIR}/.app_launch.log"; exit 1
