#!/usr/bin/env bash
# start_latest_app.sh — Fresh-build startup for the AI Agent.
#
# Guarantees every launch runs against freshly compiled code with no
# stale threads, listeners or Python caches from previous runs. The Swift
# build is incremental (SwiftPM recompiles what changed); --clean wipes it.
#
# iCloud:  The checkout lives in iCloud Drive, which offloads files and makes
#          reads of them block. Swift build output and toolchain caches go to
#          ~/Library/Caches, the Python env to .venv.nosync (iCloud skips
#          *.nosync), and Python env checks run under a timeout.
#
# Safety:  SIGTERM first, SIGKILL only after grace period.
#          Process-group kill so child trees die too.
#          Lock-file prevents concurrent startup races.
# Perf:   Parallel poetry-install + swift-clean when both are needed.
#          Artifact rotation keeps disk bounded.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# ──────────────────────────────────────────────────────────────
# Arguments
# ──────────────────────────────────────────────────────────────
RUN_ID=""
SKIP_BACKEND=0
# Default: the app manages its own backend (start/restart/stop, Settings API
# key, free port, own token). --external-backend restores the old flow where
# this script launches the backend and the app only connects to it.
APP_MANAGED=1
KEEP_ARTIFACTS=0
CLEAN_BUILD=0
RUN_HEALTHCHECK=1
# Per-check upper bound (each phase polls until healthy or this elapses).
HEALTHCHECK_TIMEOUT_MS="${AI_AGENT_HEALTHCHECK_TIMEOUT_MS:-30000}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --run-id)
      RUN_ID="${2:-}"
      shift 2
      ;;
    --skip-backend)
      SKIP_BACKEND=1
      shift
      ;;
    --keep-artifacts)
      KEEP_ARTIFACTS=1
      shift
      ;;
    --clean)
      CLEAN_BUILD=1
      shift
      ;;
    --external-backend)
      APP_MANAGED=0
      shift
      ;;
    --no-healthcheck)
      RUN_HEALTHCHECK=0
      shift
      ;;
    --healthcheck-timeout)
      HEALTHCHECK_TIMEOUT_MS="${2:-30000}"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: bash scripts/start_latest_app.sh [--run-id <id>] [--clean] [--external-backend] [--skip-backend] [--keep-artifacts] [--no-healthcheck] [--healthcheck-timeout <ms>]" >&2
      exit 1
      ;;
  esac
done

if [[ -n "${RUN_ID}" ]]; then
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/dev_env.sh" --run-id "${RUN_ID}"
else
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/dev_env.sh"
fi

export AI_AGENT_BOOTSTRAPPED=1

_resolve_poetry_bin() {
  if command -v poetry >/dev/null 2>&1; then
    command -v poetry
    return 0
  fi
  if [[ -x "${HOME}/.local/bin/poetry" ]]; then
    printf "%s\n" "${HOME}/.local/bin/poetry"
    return 0
  fi
  if [[ -x "${HOME}/.poetry/bin/poetry" ]]; then
    printf "%s\n" "${HOME}/.poetry/bin/poetry"
    return 0
  fi
  return 1
}

# Run "$@" with a hard time limit (macOS ships no `timeout`). The alarm
# survives exec, so the command itself is killed by SIGALRM when time is up.
TIMED_OUT_RC=142  # 128 + SIGALRM
_run_with_timeout() {
  local secs="$1"
  shift
  perl -e 'alarm shift; exec @ARGV or exit 127' "${secs}" "$@"
}

_resolve_runtime_python() {
  if [[ -x "${PROJECT_ROOT}/.venv/bin/python" ]]; then
    printf "%s\n" "${PROJECT_ROOT}/.venv/bin/python"
    return 0
  fi
  if [[ -n "${VIRTUAL_ENV:-}" ]] && [[ -x "${VIRTUAL_ENV}/bin/python" ]]; then
    printf "%s\n" "${VIRTUAL_ENV}/bin/python"
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    command -v python3
    return 0
  fi
  return 1
}

RUNTIME_PYTHON="$(_resolve_runtime_python || true)"

POETRY_BIN=""
if POETRY_BIN="$(_resolve_poetry_bin)"; then
  :
elif [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ -z "${RUNTIME_PYTHON}" ]]; then
  if ! command -v python3 >/dev/null 2>&1; then
    echo "[prereq] Poetry missing and python3 unavailable for Poetry install." >&2
    exit 1
  fi
  echo "[prereq] Poetry not found; installing Poetry..." >&2
  python3 -m pip install --user "poetry>=1.8,<2.0" >&2
  hash -r
  if ! POETRY_BIN="$(_resolve_poetry_bin)"; then
    echo "[prereq] Poetry install completed but poetry binary is still unavailable." >&2
    exit 1
  fi
fi

# ──────────────────────────────────────────────────────────────
# Lock file — prevent concurrent startup races
# ──────────────────────────────────────────────────────────────
LOCK_FILE="${AI_AGENT_LOCK_FILE:-/tmp/ai-agent-start-latest.lock}"

_read_lock_pid() {
  local raw
  raw="$(cat "${LOCK_FILE}" 2>/dev/null || true)"
  raw="${raw%%[^0-9]*}"
  printf "%s" "${raw}"
}

# ──────────────────────────────────────────────────────────────
# PID collection — finds ALL related processes (including children)
# ──────────────────────────────────────────────────────────────
TARGET_PIDS=()
TARGET_PGIDS=()

CURRENT_PGID="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]' || true)"

_pid_command() {
  local pid="${1:-}"
  [[ -z "${pid}" ]] && return 0
  ps -p "${pid}" -o command= 2>/dev/null | head -n 1 || true
}

_is_agent_process_command() {
  local cmd="${1:-}"
  [[ -z "${cmd}" ]] && return 1
  [[ "${cmd}" == *"${PROJECT_ROOT}/scripts/start_latest_app.sh"* ]] && return 0
  [[ "${cmd}" == *"${PROJECT_ROOT}/scripts/run_backend.sh"* ]] && return 0
  [[ "${cmd}" == *"${PROJECT_ROOT}/scripts/run_frontend.sh"* ]] && return 0
  [[ "${cmd}" == *"agent_host.main"* ]] && return 0
  [[ "${cmd}" == *"swift run --package-path ui"* ]] && return 0
  [[ "${cmd}" == *"AIAgentApp"* ]] && return 0
  [[ "${cmd}" == *"${AI_AGENT_RUN_DIR}"* ]] && return 0
  return 1
}

_has_target_pid() {
  local needle="$1"
  local pid
  for pid in "${TARGET_PIDS[@]:-}"; do
    [[ "${pid}" == "${needle}" ]] && return 0
  done
  return 1
}

_add_target_pid() {
  local candidate="${1:-}"
  candidate="${candidate//[^0-9]/}"
  [[ -z "${candidate}" ]] && return
  [[ "${candidate}" == "$$" ]] && return
  _has_target_pid "${candidate}" && return
  TARGET_PIDS+=("${candidate}")
}

_add_target_pid_if_agent() {
  local candidate="${1:-}"
  candidate="${candidate//[^0-9]/}"
  [[ -z "${candidate}" ]] && return
  [[ "${candidate}" == "$$" ]] && return
  kill -0 "${candidate}" 2>/dev/null || return 0
  local cmd
  cmd="$(_pid_command "${candidate}")"
  _is_agent_process_command "${cmd}" || return 0
  _add_target_pid "${candidate}"
}

_has_target_pgid() {
  local needle="$1"
  local pgid
  for pgid in "${TARGET_PGIDS[@]:-}"; do
    [[ "${pgid}" == "${needle}" ]] && return 0
  done
  return 1
}

_collect_target_pgids() {
  local pid pgid
  for pid in "${TARGET_PIDS[@]:-}"; do
    pgid="$(ps -o pgid= -p "${pid}" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -z "${pgid}" ]] && continue
    [[ "${pgid}" == "${CURRENT_PGID}" ]] && continue
    _has_target_pgid "${pgid}" && continue
    TARGET_PGIDS+=("${pgid}")
  done
}

_collect_pids_from_pid_files() {
  local pid_file pid
  shopt -s nullglob
  for pid_file in "${PROJECT_ROOT}"/artifacts/*/*.pid; do
    pid="$(cat "${pid_file}" 2>/dev/null || true)"
    _add_target_pid_if_agent "${pid}"
  done
  shopt -u nullglob
  if [[ -f "${LOCK_FILE}" ]]; then
    _add_target_pid_if_agent "$(_read_lock_pid)"
  fi
  return 0
}

_collect_pids_by_substring() {
  local needle="$1"
  local line pid cmd
  while IFS= read -r line; do
    pid="${line%% *}"
    cmd="${line#* }"
    pid="${pid//[^0-9]/}"
    [[ -z "${pid}" ]] && continue
    [[ "${cmd}" == *"${needle}"* ]] && _add_target_pid "${pid}"
  done < <(ps -axo pid=,command= 2>/dev/null || true)
  return 0
}

# Collect descendants of every collected PID (recursive BFS).
_collect_child_pids() {
  local queue=("${TARGET_PIDS[@]:-}")
  local parent child
  while [[ ${#queue[@]} -gt 0 ]]; do
    parent="${queue[0]}"
    queue=("${queue[@]:1}")
    while IFS= read -r child; do
      child="${child//[^0-9]/}"
      [[ -z "${child}" ]] && continue
      if ! _has_target_pid "${child}"; then
        _add_target_pid "${child}"
        queue+=("${child}")
      fi
    done < <(pgrep -P "${parent}" 2>/dev/null || true)
  done
  return 0
}

_collect_pids_from_backend_port() {
  command -v lsof >/dev/null 2>&1 || return 0
  local pid
  while IFS= read -r pid; do
    _add_target_pid_if_agent "${pid}"
  done < <(lsof -tiTCP:"${AI_AGENT_BACKEND_PORT}" -sTCP:LISTEN 2>/dev/null || true)
  return 0
}

_collect_related_pids() {
  TARGET_PIDS=()
  TARGET_PGIDS=()
  _collect_pids_from_pid_files
  _collect_pids_from_backend_port
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/start_latest_app.sh"
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/run_backend.sh"
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/run_frontend.sh"
  _collect_pids_by_substring "-m agent_host.main"
  _collect_pids_by_substring "swift run --package-path ui AIAgentApp"
  _collect_pids_by_substring "swift run AIAgentApp"
  _collect_pids_by_substring "AIAgentApp"
  # Also catch poetry-spawned python subprocesses
  _collect_pids_by_substring "agent_host.main --server"
  # Walk the process tree to catch nested children
  _collect_child_pids
  _collect_target_pgids
  return 0
}

# ──────────────────────────────────────────────────────────────
# Process termination — SIGTERM → grace → SIGKILL
# ──────────────────────────────────────────────────────────────
_terminate_collected_pids() {
  local target_pids=()
  local target_pgids=()
  local pid
  local pgid

  if [[ "${TARGET_PIDS+x}" == "x" ]]; then
    for pid in "${TARGET_PIDS[@]-}"; do
      [[ -n "${pid:-}" ]] && target_pids+=("${pid}")
    done
  fi
  if [[ "${TARGET_PGIDS+x}" == "x" ]]; then
    for pgid in "${TARGET_PGIDS[@]-}"; do
      [[ -n "${pgid:-}" ]] && target_pgids+=("${pgid}")
    done
  fi
  [[ ${#target_pids[@]} -eq 0 && ${#target_pgids[@]} -eq 0 ]] && return

  if [[ ${#target_pgids[@]} -gt 0 ]]; then
    echo "[cleanup] Stopping process groups: ${target_pgids[*]}"
    for pgid in "${target_pgids[@]}"; do
      kill -TERM -- "-${pgid}" 2>/dev/null || true
    done
  fi
  if [[ ${#target_pids[@]} -gt 0 ]]; then
    echo "[cleanup] Stopping ${#target_pids[@]} AI Agent process(es): ${target_pids[*]}"
    kill "${target_pids[@]}" 2>/dev/null || true
  fi

  local alive=()
  local alive_groups=()
  for _ in {1..30}; do
    alive=()
    for pid in ${target_pids[@]+"${target_pids[@]}"}; do
      kill -0 "${pid}" 2>/dev/null && alive+=("${pid}")
    done
    alive_groups=()
    for pgid in ${target_pgids[@]+"${target_pgids[@]}"}; do
      pgrep -g "${pgid}" >/dev/null 2>&1 && alive_groups+=("${pgid}")
    done
    [[ ${#alive[@]} -eq 0 && ${#alive_groups[@]} -eq 0 ]] && break
    sleep 0.2
  done

  if [[ ${#alive_groups[@]} -gt 0 ]]; then
    echo "[cleanup] Force-killing stubborn process groups: ${alive_groups[*]}"
    for pgid in "${alive_groups[@]}"; do
      kill -9 -- "-${pgid}" 2>/dev/null || true
    done
    sleep 0.3
  fi
  if [[ ${#alive[@]} -gt 0 ]]; then
    echo "[cleanup] Force-killing stubborn processes: ${alive[*]}"
    kill -9 "${alive[@]}" 2>/dev/null || true
    sleep 0.3
  fi
}

# ──────────────────────────────────────────────────────────────
# Listener cleanup
# ──────────────────────────────────────────────────────────────
_assert_backend_port_released() {
  command -v lsof >/dev/null 2>&1 || return 0
  local pid
  while IFS= read -r pid; do
    [[ -n "${pid}" ]] || continue
    echo "[cleanup] Releasing stale backend listener on port ${AI_AGENT_BACKEND_PORT} (pid ${pid})"
    kill -TERM "${pid}" 2>/dev/null || true
  done < <(lsof -tiTCP:"${AI_AGENT_BACKEND_PORT}" -sTCP:LISTEN 2>/dev/null || true)
  sleep 0.2
  while IFS= read -r pid; do
    [[ -n "${pid}" ]] || continue
    kill -9 "${pid}" 2>/dev/null || true
  done < <(lsof -tiTCP:"${AI_AGENT_BACKEND_PORT}" -sTCP:LISTEN 2>/dev/null || true)
}

# ──────────────────────────────────────────────────────────────
# Python bytecache flush
# ──────────────────────────────────────────────────────────────
_clean_python_cache() {
  # Prune the venv (and its .nosync home), git and build output: walking them
  # under iCloud is slow and they hold no project bytecode.
  find "${PROJECT_ROOT}" \
    \( -name ".venv*" -o -name ".git" -o -name ".build" -o -name "artifacts" \) -prune -o \
    -type d -name "__pycache__" -exec rm -rf {} + 2>/dev/null || true
  find "${PROJECT_ROOT}" \
    \( -name ".venv*" -o -name ".git" -o -name ".build" -o -name "artifacts" \) -prune -o \
    -name "*.pyc" -delete 2>/dev/null || true
  rm -rf "${PROJECT_ROOT}/.pytest_cache" "${PROJECT_ROOT}/.mypy_cache" "${PROJECT_ROOT}/.ruff_cache" 2>/dev/null || true
  echo "[clean] Purged Python caches"
}

_clean_swift_build_dir() {
  local build_dir="$1"
  [[ -d "${build_dir}" ]] || return 0

  local attempt
  for attempt in {1..6}; do
    rm -rf "${build_dir}" 2>/dev/null || true
    if [[ ! -e "${build_dir}" ]]; then
      return 0
    fi
    # If files were left read-only or created mid-delete, retry.
    chmod -R u+w "${build_dir}" 2>/dev/null || true
    sleep 0.2
  done

  echo "[build] FATAL: Unable to remove Swift build dir: ${build_dir}" >&2
  return 1
}

# ──────────────────────────────────────────────────────────────
# Artifact rotation — keep only the N most recent run dirs
# ──────────────────────────────────────────────────────────────
MAX_ARTIFACT_RUNS="${AI_AGENT_MAX_ARTIFACT_RUNS:-10}"

_rotate_artifacts() {
  [[ "${KEEP_ARTIFACTS}" -eq 1 ]] && return
  local artifact_root="${PROJECT_ROOT}/artifacts"
  [[ ! -d "${artifact_root}" ]] && return

  local dirs=()
  while IFS= read -r d; do
    dirs+=("${d}")
  done < <(ls -1dt "${artifact_root}"/*/ 2>/dev/null || true)

  local count=${#dirs[@]}
  if [[ ${count} -gt ${MAX_ARTIFACT_RUNS} ]]; then
    local excess=$(( count - MAX_ARTIFACT_RUNS ))
    echo "[clean] Rotating ${excess} old artifact dir(s)"
    for (( i = count - excess; i < count; i++ )); do
      rm -rf "${dirs[${i}]}"
    done
  fi
}

# ──────────────────────────────────────────────────────────────
# Full pre-launch cleanup
# ──────────────────────────────────────────────────────────────
_fresh_start_cleanup() {
  _collect_related_pids
  _terminate_collected_pids

  rm -f "${LOCK_FILE}"

  local pid_file
  shopt -s nullglob
  for pid_file in "${PROJECT_ROOT}"/artifacts/*/*.pid; do
    rm -f "${pid_file}"
  done
  shopt -u nullglob

  _assert_backend_port_released
  _clean_python_cache
  _rotate_artifacts
}

echo "================================================================"
echo "  AI Agent — Fresh Build Startup"
echo "================================================================"
echo ""

_fresh_start_cleanup

# ──────────────────────────────────────────────────────────────
# Startup lock acquisition
# ──────────────────────────────────────────────────────────────
_acquire_startup_lock() {
  ( set -o noclobber; printf "%s\n" "$$" > "${LOCK_FILE}" ) 2>/dev/null
}

if ! _acquire_startup_lock; then
  existing_pid="$(_read_lock_pid)"
  if [[ -n "${existing_pid}" ]] && [[ "${existing_pid}" != "$$" ]] && kill -0 "${existing_pid}" 2>/dev/null; then
    echo "[lock] Replacing active startup process (pid=${existing_pid})."
    kill "${existing_pid}" 2>/dev/null || true
    for _ in {1..25}; do
      kill -0 "${existing_pid}" 2>/dev/null || break
      sleep 0.2
    done
    kill -0 "${existing_pid}" 2>/dev/null && kill -9 "${existing_pid}" 2>/dev/null || true
  else
    echo "[lock] Removing stale lock file."
  fi

  rm -f "${LOCK_FILE}"
  if ! _acquire_startup_lock; then
    echo "[lock] FATAL: Failed to acquire startup lock." >&2
    exit 1
  fi
fi

# ──────────────────────────────────────────────────────────────
# Paths
# ──────────────────────────────────────────────────────────────
BACKEND_PID_FILE="${AI_AGENT_RUN_DIR}/startup_backend.pid"
FRONTEND_PID_FILE="${AI_AGENT_RUN_DIR}/startup_frontend.pid"
BUILD_LOG="${AI_AGENT_RUN_DIR}/startup_build.log"

cleanup() {
  set +e
  if [[ -f "${LOCK_FILE}" ]] && [[ "$(cat "${LOCK_FILE}" 2>/dev/null || true)" == "$$" ]]; then
    rm -f "${LOCK_FILE}"
  fi
  # Frontend first (it depends on the backend), then backend.
  if [[ -f "${FRONTEND_PID_FILE}" ]]; then
    fpid="$(cat "${FRONTEND_PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${fpid}" ]] && kill -0 "${fpid}" 2>/dev/null; then
      kill -TERM -- "-${fpid}" 2>/dev/null || true
      kill "${fpid}" 2>/dev/null || true
    fi
  fi
  if [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ -f "${BACKEND_PID_FILE}" ]]; then
    pid="$(cat "${BACKEND_PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      kill -TERM -- "-${pid}" 2>/dev/null || true
      kill "${pid}" 2>/dev/null || true
      wait "${pid}" 2>/dev/null || true
    fi
  fi
}
trap cleanup EXIT INT TERM

# ──────────────────────────────────────────────────────────────
# Prerequisites
# ──────────────────────────────────────────────────────────────
if ! command -v swift >/dev/null 2>&1; then
  echo "[prereq] swift is required but was not found in PATH." >&2
  exit 1
fi
if [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ -z "${POETRY_BIN}" ]] && [[ -z "${RUNTIME_PYTHON}" ]]; then
  echo "[prereq] no usable Python runtime or Poetry toolchain was found." >&2
  exit 1
fi

mkdir -p "${AI_AGENT_RUN_DIR}"
echo "[config] run_id    = ${AI_AGENT_RUN_ID}"
echo "[config] run_dir   = ${AI_AGENT_RUN_DIR}"
echo "[config] backend   = ${AI_AGENT_BACKEND_URL}"
echo "[config] build_log = ${BUILD_LOG}"

# Code provenance — surface exactly which source revision this fresh build is
# compiling, so "most up-to-date code" is verifiable rather than assumed.
if command -v git >/dev/null 2>&1 && git -C "${PROJECT_ROOT}" rev-parse --git-dir >/dev/null 2>&1; then
  _git_branch="$(git -C "${PROJECT_ROOT}" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
  _git_head="$(git -C "${PROJECT_ROOT}" rev-parse --short HEAD 2>/dev/null || echo '?')"
  _git_dirty="$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null | wc -l | tr -d '[:space:]')"
  if [[ "${_git_dirty}" == "0" ]]; then
    echo "[config] code      = ${_git_branch}@${_git_head} (clean working tree)"
  else
    echo "[config] code      = ${_git_branch}@${_git_head} (+${_git_dirty} uncommitted change(s) — building working-tree state)"
  fi
fi

PROJECT_CACHE_ROOT="${PROJECT_ROOT}/.ai-agent-cache"
POETRY_DEPS_STAMP="${PROJECT_CACHE_ROOT}/poetry-deps.stamp"
mkdir -p "${PROJECT_CACHE_ROOT}"

_compute_file_sha256() {
  local path="$1"
  if [[ -f "${path}" ]]; then
    shasum -a 256 "${path}" | awk '{print $1}'
    return 0
  fi
  printf "missing\n"
}

_compute_poetry_deps_fingerprint() {
  local poetry_version python_version lock_hash pyproject_hash
  poetry_version="$("${POETRY_BIN:-poetry-missing}" --version 2>/dev/null | tr -s ' ' || printf "unknown")"
  python_version="$(
    cd "${PROJECT_ROOT}" \
      && [[ -n "${RUNTIME_PYTHON}" ]] \
      && _run_with_timeout 20 "${RUNTIME_PYTHON}" -c "import sys; print('.'.join(map(str, sys.version_info[:3])))" 2>/dev/null \
      || printf "unknown"
  )"
  lock_hash="$(_compute_file_sha256 "${PROJECT_ROOT}/poetry.lock")"
  pyproject_hash="$(_compute_file_sha256 "${PROJECT_ROOT}/pyproject.toml")"
  printf "poetry=%s\npython=%s\nlock=%s\npyproject=%s\n" \
    "${poetry_version}" "${python_version}" "${lock_hash}" "${pyproject_hash}"
}

PY_ENV_CHECK_TIMEOUT_S="${AI_AGENT_PY_ENV_CHECK_TIMEOUT_S:-60}"

# 0 = ready, 1 = deps missing (a Poetry sync fixes it), 2 = timed out (an
# import blocked, almost always on a file iCloud offloaded).
_poetry_env_check() {
  [[ -n "${RUNTIME_PYTHON}" ]] || return 1
  local rc=0
  (
    cd "${PROJECT_ROOT}" \
      && _run_with_timeout "${PY_ENV_CHECK_TIMEOUT_S}" "${RUNTIME_PYTHON}" -c "import importlib; [importlib.import_module(name) for name in ('agent_host','google.genai','jsonschema','dotenv','cryptography','bs4','websockets','pypdf','trafilatura','playwright','docx','openpyxl','pptx','charset_normalizer','httpx')]"
  ) >/dev/null 2>&1 || rc=$?
  [[ "${rc}" -eq 0 ]] && return 0
  [[ "${rc}" -eq "${TIMED_OUT_RC}" ]] && return 2
  return 1
}

# iCloud offloads files in a synced .venv, and an import of an offloaded file
# blocks until it downloads. Keep the env in .venv.nosync (iCloud never syncs a
# *.nosync name) behind a .venv symlink, so .venv/bin/python, Poetry's
# in-project env and the app's BackendLauncher all keep working unchanged.
_ensure_venv_outside_icloud() {
  [[ "${PROJECT_ROOT}" == "${HOME}/Library/Mobile Documents/"* ]] || return 0
  local venv="${PROJECT_ROOT}/.venv"
  local real="${PROJECT_ROOT}/.venv.nosync"
  local stale

  # Old envs moved aside by an earlier launch whose background delete didn't finish.
  shopt -s nullglob
  for stale in "${PROJECT_ROOT}"/.venv.icloud-old-*; do
    nohup rm -rf "${stale}" >/dev/null 2>&1 &
  done
  shopt -u nullglob

  [[ -L "${venv}" ]] && return 0

  local base_python
  base_python="$(command -v python3.13 || true)"
  if [[ -z "${base_python}" ]]; then
    echo "[env] WARNING: python3.13 not found; leaving the Python env inside iCloud sync." >&2
    return 0
  fi

  if [[ -e "${venv}" ]]; then
    echo "[env] One-time move: rebuilding the Python env outside iCloud sync (.venv.nosync)…"
    # A rename is instant even when iCloud has offloaded the files; deleting the
    # synced copy is slow, so it runs in the background.
    stale="${PROJECT_ROOT}/.venv.icloud-old-$(date +%s)"
    mv "${venv}" "${stale}"
    nohup rm -rf "${stale}" >/dev/null 2>&1 &
  fi
  if [[ ! -x "${real}/bin/python" ]]; then
    rm -rf "${real}"
    "${base_python}" -m venv "${real}"
  fi
  ln -s ".venv.nosync" "${venv}"
}

if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
  _ensure_venv_outside_icloud
  RUNTIME_PYTHON="$(_resolve_runtime_python || true)"
fi

# Toolchain caches sit next to the Swift build output, outside iCloud, and
# persist across runs like the build itself (--clean wipes both).
CACHE_ROOT="${AI_AGENT_LOCAL_CACHE_ROOT}/toolchain-cache"
CLANG_CACHE_DIR="${CACHE_ROOT}/clang-module-cache"
SWIFT_CACHE_DIR="${CACHE_ROOT}/swift-module-cache"
export CLANG_MODULE_CACHE_PATH="${CLANG_CACHE_DIR}"
export SWIFT_MODULE_CACHE_PATH="${SWIFT_CACHE_DIR}"
SWIFT_BUILD_DIR="${AI_AGENT_SWIFT_BUILD_DIR}"

_wipe_swift_build() {
  _clean_swift_build_dir "${SWIFT_BUILD_DIR}" && _clean_swift_build_dir "${CACHE_ROOT}"
}

_swift_build() {
  mkdir -p "${CLANG_CACHE_DIR}" "${SWIFT_CACHE_DIR}"
  (
    cd "${PROJECT_ROOT}"
    swift build --package-path ui -c debug --scratch-path "${SWIFT_BUILD_DIR}" 2>&1
  ) | tee -a "${BUILD_LOG}"
}

# A wedged asset-catalog daemon (ibtoold) left over from an earlier build makes every
# build fail on the asset catalog ("Each TDDistiller instance can be distilled only one
# time" / no permission to write assetcatalog_dependencies_thinned) — a clean rebuild
# alone doesn't help. It is an Xcode helper that relaunches on demand, so restart it.
ASSET_DAEMON_RESTARTED=0
_recover_asset_compiler() {
  if tail -n 400 "${BUILD_LOG}" 2>/dev/null | grep -qE "TDDistiller|assetcatalog_dependencies_thinned"; then
    echo "[build] The asset-catalog compiler (ibtoold) is wedged; restarting it…"
    pkill -x ibtoold 2>/dev/null || true
    sleep 1
    ASSET_DAEMON_RESTARTED=1
  fi
}

# Products directory, asked from SwiftPM (layouts differ between toolchains).
_swift_products_dir() {
  local dir
  dir="$(cd "${PROJECT_ROOT}" && swift build --package-path ui -c debug \
    --scratch-path "${SWIFT_BUILD_DIR}" --show-bin-path 2>/dev/null || true)"
  if [[ -n "${dir}" ]] && [[ -d "${dir}" ]]; then printf '%s' "${dir}"; else printf '%s' "${SWIFT_BUILD_DIR}/debug"; fi
}

# ──────────────────────────────────────────────────────────────
# Phase 1: Build (parallel where possible)
# ──────────────────────────────────────────────────────────────
echo ""
echo "[build] Starting build…"
echo "[build] Swift build dir = ${SWIFT_BUILD_DIR}"
BUILD_FAILED=0

if [[ "${CLEAN_BUILD}" -eq 1 ]]; then
  echo "[build] --clean: removing Swift build output and toolchain caches…"
  if ! _wipe_swift_build; then
    BUILD_FAILED=1
  fi
fi

# Sync poetry deps in background while Swift builds
POETRY_INSTALL_REQUIRED=0
POETRY_DEPS_FINGERPRINT=""
if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
  POETRY_DEPS_FINGERPRINT="$(_compute_poetry_deps_fingerprint)"
  PY_ENV_STATUS=0
  _poetry_env_check || PY_ENV_STATUS=$?
  if [[ "${PY_ENV_STATUS}" -eq 2 ]]; then
    echo "[build] FATAL: the Python env check didn't finish within ${PY_ENV_CHECK_TIMEOUT_S}s." >&2
    echo "[build] Its files are most likely offloaded by iCloud. Recreate the env, then relaunch:" >&2
    echo "[build]   rm -rf .venv .venv.nosync && ./scripts/start_latest_app.sh" >&2
    exit 1
  elif [[ "${PY_ENV_STATUS}" -eq 0 ]]; then
    if [[ -f "${POETRY_DEPS_STAMP}" ]] \
      && [[ "$(cat "${POETRY_DEPS_STAMP}")" == "${POETRY_DEPS_FINGERPRINT}" ]]; then
      echo "[build] Python dependencies unchanged; using cached Poetry environment."
    else
      printf "%s" "${POETRY_DEPS_FINGERPRINT}" > "${POETRY_DEPS_STAMP}"
      echo "[build] Python environment validated; reusing installed Poetry environment."
    fi
  else
    POETRY_INSTALL_REQUIRED=1
    echo "[build] Syncing Python dependencies (background)…"
    (
      cd "${PROJECT_ROOT}"
      "${POETRY_BIN}" install --no-interaction --sync
    ) > "${AI_AGENT_RUN_DIR}/poetry_install.log" 2>&1 &
    POETRY_PID=$!
  fi
fi

# Swift build (foreground — this is the long pole). An incremental build that
# fails is retried once from clean, so stale build state can't wedge a launch.
echo "[build] Compiling Swift frontend…"
BUILD_START_TS=$(date +%s)
if [[ "${BUILD_FAILED}" -eq 0 ]] && ! _swift_build; then
  _recover_asset_compiler
  if [[ "${CLEAN_BUILD}" -eq 0 ]]; then
    echo "[build] Incremental build failed; retrying from clean…"
    if ! { _wipe_swift_build && _swift_build; }; then
      BUILD_FAILED=1
    fi
  elif [[ "${ASSET_DAEMON_RESTARTED}" -eq 1 ]]; then
    echo "[build] Retrying after restarting the asset-catalog compiler…"
    _swift_build || BUILD_FAILED=1
  else
    BUILD_FAILED=1
  fi
fi
BUILD_END_TS=$(date +%s)
BUILD_ELAPSED=$(( BUILD_END_TS - BUILD_START_TS ))
echo "[build] Swift build finished in ${BUILD_ELAPSED}s"

# Wait for poetry install if running
if [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ "${POETRY_INSTALL_REQUIRED}" -eq 1 ]] && [[ -n "${POETRY_PID:-}" ]]; then
  if ! wait "${POETRY_PID}"; then
    echo "[build] FATAL: poetry dependency sync failed — see ${AI_AGENT_RUN_DIR}/poetry_install.log" >&2
    BUILD_FAILED=1
  else
    POETRY_DEPS_FINGERPRINT="$(_compute_poetry_deps_fingerprint)"
    printf "%s" "${POETRY_DEPS_FINGERPRINT}" > "${POETRY_DEPS_STAMP}"
    echo "[build] Python dependencies synced"
  fi
fi

if [[ "${BUILD_FAILED}" -eq 1 ]]; then
  echo ""
  echo "[build] FATAL: build/bootstrap failed." >&2
  echo "[build] See Swift log: ${BUILD_LOG}" >&2
  if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
    echo "[build] See Poetry log: ${AI_AGENT_RUN_DIR}/poetry_install.log" >&2
  fi
  exit 1
fi

# ──────────────────────────────────────────────────────────────
# Phase 3.5: Stable code signing
#   SwiftPM emits an ad-hoc-signed binary whose designated requirement is its
#   raw cdhash. The cdhash changes on every rebuild, so TCC grants (Screen
#   Recording, Accessibility, …) are bound to a dead identity and silently
#   reset each launch. Re-signing every build with ONE stable self-signed
#   identity makes the designated requirement reference the certificate
#   instead, so TCC grants persist across rebuilds. Grant once, keep forever.
#
#   Identity resolution (first match wins):
#     1. $AI_AGENT_SIGN_IDENTITY (explicit override)
#     2. a self-signed "AIAgent Local Dev" cert, if you made one
#     3. the first available code-signing identity (e.g. your Apple Development cert)
#   If none exist, the binary keeps its ad-hoc signature and grants reset each build.
#
#   The identifier is pinned to "AIAgentApp" so the designated requirement is
#   identical on every rebuild. After the FIRST run with a real identity, do the
#   one-time grant: quit AI Agent, remove the stale "AI Agent" rows in
#   System Settings → Privacy & Security (Screen Recording + Accessibility),
#   relaunch, and grant once — it then sticks across rebuilds.
# ──────────────────────────────────────────────────────────────
# Must equal the app's CFBundleIdentifier — TCC keys Screen Recording /
# Accessibility on the bundle id, and the codesign identifier should match it.
SIGN_BUNDLE_ID="${AI_AGENT_SIGN_BUNDLE_ID:-com.aiagent.AIAgentApp}"
SIGN_BINARY="$(_swift_products_dir)/AIAgentApp"
_resolve_sign_identity() {
  # Explicit override.
  if [[ -n "${AI_AGENT_SIGN_IDENTITY:-}" ]]; then
    printf '%s' "${AI_AGENT_SIGN_IDENTITY}"; return 0
  fi
  # Preferred self-signed dev cert.
  if security find-identity -v -p codesigning 2>/dev/null | grep -qF "AIAgent Local Dev"; then
    printf '%s' "AIAgent Local Dev"; return 0
  fi
  # Fall back to the first valid code-signing identity (e.g. Apple Development).
  local first
  first="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/^[[:space:]]*[0-9][)][[:space:]]*[0-9A-F]\{40\}[[:space:]]*"\(.*\)"$/\1/p' \
    | head -1)"
  [[ -n "${first}" ]] && { printf '%s' "${first}"; return 0; }
  return 1
}
if [[ -e "${SIGN_BINARY}" ]]; then
  if SIGN_IDENTITY="$(_resolve_sign_identity)"; then
    echo "[sign] Signing with stable identity '${SIGN_IDENTITY}' (id=${SIGN_BUNDLE_ID})…"
    if codesign --force --identifier "${SIGN_BUNDLE_ID}" --sign "${SIGN_IDENTITY}" \
        "${SIGN_BINARY}" 2>"${AI_AGENT_RUN_DIR}/codesign.log"; then
      _dr="$(codesign -d -r- "${SIGN_BINARY}" 2>&1 | sed -n 's/^designated => //p')"
      echo "[sign]  ✓ Signed. TCC grants persist across rebuilds. DR: ${_dr:-<unknown>}"
    else
      echo "[sign]  ✗ codesign failed — see ${AI_AGENT_RUN_DIR}/codesign.log (continuing with ad-hoc)." >&2
    fi
  else
    echo "[sign] NOTE: no code-signing identity found — keeping ad-hoc signature."
    echo "[sign]       Screen Recording / Accessibility grants will reset on every rebuild."
    echo "[sign]       Fix: create a 'AIAgent Local Dev' Code Signing cert (Keychain Access →"
    echo "[sign]       Certificate Assistant → Create a Certificate, Self Signed Root), or set"
    echo "[sign]       AI_AGENT_SIGN_IDENTITY to an existing identity."
  fi
else
  echo "[sign] NOTE: built binary not found at ${SIGN_BINARY}; skipping stable-signing step." >&2
fi

# ──────────────────────────────────────────────────────────────
# Phase 2: Launch backend
# ──────────────────────────────────────────────────────────────
export AI_AGENT_PING_TIMEOUT_MS="${AI_AGENT_PING_TIMEOUT_MS:-5000}"

if [[ "${APP_MANAGED}" -eq 1 ]]; then
  # The app launches the backend itself; nothing for this script to start or
  # health-check on the backend side.
  SKIP_BACKEND=1
  echo ""
  echo "[launch] App-managed backend: the app will start it (and restart it when you save a new API key in Settings)."
fi

# Generate IPC auth token for this run so both backend and frontend share it.
if [[ "${APP_MANAGED}" -eq 0 ]] && [[ -z "${AI_AGENT_IPC_AUTH_TOKEN:-}" ]]; then
  export AI_AGENT_IPC_AUTH_TOKEN
  AI_AGENT_IPC_AUTH_TOKEN="$(uuidgen)"
fi

if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
  echo ""
  echo "[launch] Starting Python backend…"
  (
    cd "${PROJECT_ROOT}"
    bash scripts/run_backend.sh \
      --run-id "${AI_AGENT_RUN_ID}" \
      --background \
      --pid-file "${BACKEND_PID_FILE}"
  )
  echo "[launch] Backend is ready"
fi

# ──────────────────────────────────────────────────────────────
# Phase 3: Launch frontend (background so health checks can run)
# ──────────────────────────────────────────────────────────────
echo ""
echo "[launch] Starting Swift frontend…"
(
  cd "${PROJECT_ROOT}"
  _frontend_mode=()
  [[ "${APP_MANAGED}" -eq 1 ]] && _frontend_mode=(--app-managed)
  bash scripts/run_frontend.sh --run-id "${AI_AGENT_RUN_ID}" --skip-build \
    --background --pid-file "${FRONTEND_PID_FILE}" ${_frontend_mode[@]+"${_frontend_mode[@]}"}
)
FRONTEND_PID="$(cat "${FRONTEND_PID_FILE}" 2>/dev/null || true)"
FRONTEND_LOG="${AI_AGENT_RUN_DIR}/frontend.log"

# ──────────────────────────────────────────────────────────────
# Phase 4: Dynamic health verification
#   Polls each service until healthy (or HEALTHCHECK_TIMEOUT_MS elapses),
#   exercises the live RPC surface, and prints a pass/fail summary.
# ──────────────────────────────────────────────────────────────
HEALTH_CRITICAL_FAILED=0
HEALTH_SUMMARY=()

# _hc_record <ok:0|1> <critical:0|1> <label> [detail]
_hc_record() {
  local ok="$1" critical="$2" label="$3" detail="${4:-}"
  if [[ "${ok}" -eq 0 ]]; then
    echo "  [ ✓ ] ${label}${detail:+ — ${detail}}"
    HEALTH_SUMMARY+=("✓ ${label}")
  elif [[ "${critical}" -eq 1 ]]; then
    echo "  [ ✗ ] ${label}${detail:+ — ${detail}}  (CRITICAL)"
    HEALTH_SUMMARY+=("✗ ${label} (critical)")
    HEALTH_CRITICAL_FAILED=1
  else
    echo "  [ ! ] ${label}${detail:+ — ${detail}}  (warning)"
    HEALTH_SUMMARY+=("! ${label} (warning)")
  fi
}

# _hc_poll "<shell-cmd>" <timeout_ms> — 0 when cmd first succeeds, 1 on timeout
_hc_poll() {
  local cmd="$1" timeout_ms="$2"
  local deadline=$(( SECONDS + (timeout_ms + 999) / 1000 ))
  while :; do
    if eval "${cmd}" >/dev/null 2>&1; then return 0; fi
    [[ ${SECONDS} -ge ${deadline} ]] && return 1
    sleep 0.25
  done
}

_hc_tcp_open() {
  python3 - "$1" "$2" <<'PY' >/dev/null 2>&1
import socket, sys
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
    s.settimeout(0.3); s.connect((sys.argv[1], int(sys.argv[2])))
PY
}

# Full WebSocket + JSON-RPC liveness: auth.hello → ping (both must return a
# "result"); version is informational. Prints backend version/features.
_hc_rpc() {
  [[ -z "${RUNTIME_PYTHON}" ]] && return 2
  AI_AGENT_BACKEND_URL="${AI_AGENT_BACKEND_URL}" \
  AI_AGENT_IPC_AUTH_TOKEN="${AI_AGENT_IPC_AUTH_TOKEN:-}" \
  "${RUNTIME_PYTHON}" - <<'PY'
import asyncio, json, os, sys
try:
    from websockets.asyncio.client import connect
except Exception as exc:  # pragma: no cover
    print(f"websockets import failed: {exc}", file=sys.stderr); sys.exit(4)

URL = os.environ["AI_AGENT_BACKEND_URL"]
TOKEN = (os.environ.get("AI_AGENT_IPC_AUTH_TOKEN") or "").strip()
PROTOCOL_VERSION = "2.0.0"

async def rpc(ws, method, params=None, timeout=5.0):
    rid = f"healthcheck-{method}"
    msg = {"jsonrpc": "2.0", "id": rid, "method": method}
    if params:
        msg["params"] = params
    await ws.send(json.dumps(msg))
    raw = await asyncio.wait_for(ws.recv(), timeout=timeout)
    if isinstance(raw, (bytes, bytearray)):
        raw = raw.decode("utf-8")
    resp = json.loads(raw)
    if resp.get("id") != rid or resp.get("type") != "result":
        raise RuntimeError(f"{method} -> {resp}")
    return resp

async def main():
    async with connect(URL, max_size=16 * 1_048_576) as ws:
        if TOKEN:
            await rpc(ws, "auth.hello", {
                "client_name": "healthcheck", "client_pid": os.getpid(),
                "protocol_version": PROTOCOL_VERSION, "auth_token": TOKEN,
            })
        await rpc(ws, "ping")
        # version is informational (its framing may differ across builds).
        try:
            await ws.send(json.dumps({"jsonrpc": "2.0", "id": "healthcheck-version", "method": "version"}))
            raw = await asyncio.wait_for(ws.recv(), timeout=5.0)
            if isinstance(raw, (bytes, bytearray)):
                raw = raw.decode("utf-8")
            v = json.loads(raw)
            res = v.get("result") or v.get("system") or v
            ver = (res or {}).get("version") or (res or {}).get("protocol_version") or PROTOCOL_VERSION
            feats = (res or {}).get("features") or (res or {}).get("capabilities") or []
            feats = ",".join(feats) if isinstance(feats, list) else str(feats)
            print(f"v{ver} features=[{feats}]")
        except Exception:
            print("ping-ok (version info unavailable)")

try:
    asyncio.run(asyncio.wait_for(main(), timeout=12.0))
except Exception as exc:
    print(f"rpc healthcheck failed: {exc}", file=sys.stderr); sys.exit(1)
PY
}

if [[ "${RUN_HEALTHCHECK}" -eq 1 ]]; then
  echo ""
  echo "================================================================"
  echo "  Health verification (≤ ${HEALTHCHECK_TIMEOUT_MS}ms per check)"
  echo "================================================================"

  if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
    BPID="$(cat "${BACKEND_PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${BPID}" ]] && kill -0 "${BPID}" 2>/dev/null; then
      _hc_record 0 1 "Backend process" "pid ${BPID}"
    else
      _hc_record 1 1 "Backend process" "not running"
    fi

    if _hc_poll "_hc_tcp_open '${AI_AGENT_BACKEND_HOST}' '${AI_AGENT_BACKEND_PORT}'" "${HEALTHCHECK_TIMEOUT_MS}"; then
      _hc_record 0 1 "Backend listener" "${AI_AGENT_BACKEND_HOST}:${AI_AGENT_BACKEND_PORT}"
    else
      _hc_record 1 1 "Backend listener" "no TCP listener within ${HEALTHCHECK_TIMEOUT_MS}ms"
    fi

    RPC_OUT=""
    if RPC_OUT="$(_hc_rpc 2>/dev/null)"; then
      _hc_record 0 1 "Backend RPC (auth/ping/version)" "${RPC_OUT}"
    else
      sleep 1  # one retry — handshake can race a cold start
      if RPC_OUT="$(_hc_rpc 2>/dev/null)"; then
        _hc_record 0 1 "Backend RPC (auth/ping/version)" "${RPC_OUT}"
      else
        _hc_record 1 1 "Backend RPC (auth/ping/version)" "no valid RPC response"
      fi
    fi
  fi

  if [[ -n "${FRONTEND_PID}" ]] && kill -0 "${FRONTEND_PID}" 2>/dev/null; then
    _hc_record 0 1 "Frontend process" "pid ${FRONTEND_PID}"
  else
    _hc_record 1 1 "Frontend process" "exited during startup (see ${FRONTEND_LOG})"
  fi

  if [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ -f "${FRONTEND_LOG}" ]]; then
    if _hc_poll "grep -qiE 'connected|handshake|auth\\.hello|registered device' '${FRONTEND_LOG}'" "${HEALTHCHECK_TIMEOUT_MS}"; then
      _hc_record 0 0 "Frontend↔backend link" "frontend reports connection"
    else
      _hc_record 1 0 "Frontend↔backend link" "no connection marker yet (may still be connecting)"
    fi
  fi

  echo ""
  echo "----------------------------------------------------------------"
  for line in ${HEALTH_SUMMARY[@]+"${HEALTH_SUMMARY[@]}"}; do
    echo "  ${line}"
  done
  echo "----------------------------------------------------------------"

  if [[ "${HEALTH_CRITICAL_FAILED}" -eq 1 ]]; then
    echo ""
    echo "[health] FATAL: one or more critical services did not come up healthy." >&2
    echo "[health] Backend log:  ${AI_AGENT_RUN_DIR}/backend.log" >&2
    echo "[health] Frontend log: ${FRONTEND_LOG}" >&2
    tail -20 "${AI_AGENT_RUN_DIR}/backend.log" 2>/dev/null || true
    exit 1
  fi
  echo ""
  echo "[health] ✓ All critical services verified healthy."
else
  echo "[health] Health verification skipped (--no-healthcheck)."
fi

# ──────────────────────────────────────────────────────────────
# Block until the frontend exits (preserves Ctrl-C → trap cleanup).
# The frontend is orphaned from run_frontend.sh, so poll-wait on its PID.
# ──────────────────────────────────────────────────────────────
echo ""
echo "[run] App is live. Press Ctrl-C to stop the backend + frontend."
if [[ -n "${FRONTEND_PID}" ]]; then
  while kill -0 "${FRONTEND_PID}" 2>/dev/null; do
    sleep 1
  done
  echo "[run] Frontend exited."
fi
