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
