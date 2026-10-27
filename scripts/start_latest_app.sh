#!/usr/bin/env bash
# start_latest_app.sh — the AI Agent's one launcher.
#
#   ./scripts/start_latest_app.sh [start] [flags]   fresh build + launch (default)
#   ./scripts/start_latest_app.sh frontend [flags]  build, assemble, sign, verify, launch the app
#   ./scripts/start_latest_app.sh backend [flags]   run the Python backend
#   ./scripts/start_latest_app.sh daemon            launchd backend for iOS (TLS, pairing token)
#   ./scripts/start_latest_app.sh stop              stop this checkout's app and backend
#   ./scripts/start_latest_app.sh vm-image          build the agent VM guest image if missing
#   source scripts/start_latest_app.sh [--run-id X] environment only (library mode)
#
# start flags:    --run-id <id> --clean --external-backend --skip-backend --keep-artifacts
#                 --no-healthcheck --healthcheck-timeout <ms>
# frontend flags: --run-id <id> --skip-build --background --pid-file <f> --app-managed --assemble-only
# backend flags:  --run-id <id> --background --pid-file <f>
#
# Guarantees: freshly compiled code (incremental SwiftPM build, one clean retry on failure),
# no stale processes of THIS checkout (ownership-checked, SIGTERM then SIGKILL, never a
# process group), one startup at a time per checkout (lock), a stable signing identity
# (never ad-hoc: TCC and Keychain grants survive rebuilds), a verified bundle before launch.
# Compatible with macOS /bin/bash 3.2.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

_log() { printf '[%s] %s\n' "$1" "${*:2}"; }
_err() { printf '[%s] %s\n' "$1" "${*:2}" >&2; }
_die() { _err "$1" "FATAL: ${*:2}"; exit 1; }

# ──────────────────────────────────────────────────────────────
# Environment (library mode exposes exactly this)
# ──────────────────────────────────────────────────────────────
_setup_env() {
  local run_id=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="${2:-}"; shift 2 ;;
      *) shift ;;
    esac
  done
  [[ -n "${run_id}" ]] || run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  local safe_run_id artifact_root
  safe_run_id="$(printf "%s" "${run_id}" | tr -cs 'A-Za-z0-9._-' '-')"
  artifact_root="${AI_AGENT_ARTIFACT_ROOT:-${PROJECT_ROOT}/artifacts}"
  export AI_AGENT_RUN_ID="${safe_run_id}"
  export AI_AGENT_RUN_DIR="${AI_AGENT_RUN_DIR:-${artifact_root}/${safe_run_id}}"
  export AI_AGENT_BACKEND_HOST="${AI_AGENT_BACKEND_HOST:-127.0.0.1}"
  export AI_AGENT_BACKEND_PORT="${AI_AGENT_BACKEND_PORT:-8765}"
  export AI_AGENT_BACKEND_URL="${AI_AGENT_BACKEND_URL:-ws://${AI_AGENT_BACKEND_HOST}:${AI_AGENT_BACKEND_PORT}}"
  # Derived here, never inherited: an inherited value may belong to another checkout.
  AI_AGENT_CHECKOUT_ID="$(printf '%s' "${PROJECT_ROOT}" | shasum -a 256 | awk '{print $1}')"
  export AI_AGENT_CHECKOUT_ID
  # Build output, toolchain caches and the app bundle live per checkout, outside it.
  export AI_AGENT_LOCAL_CACHE_ROOT="${AI_AGENT_LOCAL_CACHE_ROOT:-${HOME}/Library/Caches/com.aiagent.AIAgentApp}"
  export AI_AGENT_CHECKOUT_CACHE_ROOT="${AI_AGENT_LOCAL_CACHE_ROOT}/checkouts/${AI_AGENT_CHECKOUT_ID}"
  export AI_AGENT_SWIFT_BUILD_DIR="${AI_AGENT_SWIFT_BUILD_DIR:-${AI_AGENT_CHECKOUT_CACHE_ROOT}/swift-build}"
  export AI_AGENT_ARTIFACT_DIR="${AI_AGENT_RUN_DIR}"
  export AI_AGENT_DEBUG_JSON_LOGS="${AI_AGENT_DEBUG_JSON_LOGS:-0}"
  export AI_AGENT_DEBUG_PROTOCOL_TRACE="${AI_AGENT_DEBUG_PROTOCOL_TRACE:-0}"
  export AI_AGENT_DEBUG_DB_METRICS="${AI_AGENT_DEBUG_DB_METRICS:-0}"
  export AI_AGENT_DEBUG_DB_METRICS_INTERVAL_SECONDS="${AI_AGENT_DEBUG_DB_METRICS_INTERVAL_SECONDS:-15}"
  export AI_AGENT_DEBUG_FRONTEND_LOGS="${AI_AGENT_DEBUG_FRONTEND_LOGS:-0}"
  export AI_AGENT_IPC_MAX_CLIENTS="${AI_AGENT_IPC_MAX_CLIENTS:-64}"
  export PYTHONASYNCIODEBUG="${PYTHONASYNCIODEBUG:-0}"
  export PYTHONFAULTHANDLER="${PYTHONFAULTHANDLER:-1}"
  export PYTHONUNBUFFERED="${PYTHONUNBUFFERED:-1}"
APP_BUNDLE="${AI_AGENT_APP_BUNDLE:-${AI_AGENT_CHECKOUT_CACHE_ROOT}/AIAgent.app}"
CACHE_ROOT="${AI_AGENT_CHECKOUT_CACHE_ROOT}/toolchain-cache"
LOCK_FILE="${AI_AGENT_LOCK_FILE:-/tmp/ai-agent-start-latest-${AI_AGENT_CHECKOUT_ID}.lock}"
  SIGN_BUNDLE_ID="${AI_AGENT_SIGN_BUNDLE_ID:-com.aiagent.AIAgentApp}"
  VM_ASSET_DIR="${AI_AGENT_VM_ASSET_DIR:-${HOME}/Library/Application Support/AIAgent/agentvm}"
  if [[ -d "${PROJECT_ROOT}/.venv/bin" ]]; then
    case ":${PATH}:" in
      *":${PROJECT_ROOT}/.venv/bin:"*) ;;
      *) export PATH="${PROJECT_ROOT}/.venv/bin:${PATH}" ;;
    esac
  fi
  mkdir -p "${AI_AGENT_RUN_DIR}"
  env | grep -E '^(AI_AGENT_(RUN_ID|RUN_DIR|BACKEND_(HOST|PORT|URL)|ARTIFACT_DIR|SWIFT_BUILD_DIR|DEBUG_[A-Z_]+|IPC_MAX_CLIENTS)|PYTHON(ASYNCIODEBUG|FAULTHANDLER|UNBUFFERED))=' \
    | sort > "${AI_AGENT_RUN_DIR}/env.snapshot" || true
}

# ──────────────────────────────────────────────────────────────
# Toolchain helpers
# ──────────────────────────────────────────────────────────────
TIMED_OUT_RC=142  # 128 + SIGALRM
# A hard time limit (macOS ships no `timeout`); the alarm survives exec.
_run_with_timeout() {
  local secs="$1"; shift
  perl -e 'alarm shift; exec @ARGV or exit 127' "${secs}" "$@"
}

_resolve_poetry_bin() {
  local candidate
  for candidate in "$(command -v poetry 2>/dev/null || true)" "${HOME}/.local/bin/poetry" "${HOME}/.poetry/bin/poetry"; do
    [[ -n "${candidate}" && -x "${candidate}" ]] && { printf '%s\n' "${candidate}"; return 0; }
  done
  return 1
}

_resolve_runtime_python() {
  if [[ -x "${PROJECT_ROOT}/.venv/bin/python" ]]; then printf '%s\n' "${PROJECT_ROOT}/.venv/bin/python"; return 0; fi
  if [[ -n "${VIRTUAL_ENV:-}" && -x "${VIRTUAL_ENV}/bin/python" ]]; then printf '%s\n' "${VIRTUAL_ENV}/bin/python"; return 0; fi
  command -v python3 2>/dev/null && return 0
  return 1
}

_ensure_poetry() {
  POETRY_BIN="$(_resolve_poetry_bin || true)"
  [[ -n "${POETRY_BIN}" ]] && return 0
  command -v python3 >/dev/null 2>&1 || _die prereq "Poetry is missing and python3 is unavailable to install it."
  _err prereq "Poetry not found; installing Poetry…"
  python3 -m pip install --user "poetry>=1.8,<2.0" >&2
  hash -r
  POETRY_BIN="$(_resolve_poetry_bin || true)"
  [[ -n "${POETRY_BIN}" ]] || _die prereq "Poetry installed but its binary is still unavailable."
}

_compute_file_sha256() {
  if [[ -f "$1" ]]; then shasum -a 256 "$1" | awk '{print $1}'; else printf 'missing\n'; fi
}

_compute_poetry_deps_fingerprint() {
  local poetry_version python_version
  poetry_version="$("${POETRY_BIN:-poetry-missing}" --version 2>/dev/null | tr -s ' ' || printf 'unknown')"
  python_version="$([[ -n "${RUNTIME_PYTHON:-}" ]] && _run_with_timeout 20 "${RUNTIME_PYTHON}" \
    -c "import sys; print('.'.join(map(str, sys.version_info[:3])))" 2>/dev/null || printf 'unknown')"
  printf 'poetry=%s\npython=%s\nlock=%s\npyproject=%s\n' "${poetry_version}" "${python_version}" \
    "$(_compute_file_sha256 "${PROJECT_ROOT}/poetry.lock")" "$(_compute_file_sha256 "${PROJECT_ROOT}/pyproject.toml")"
}

PY_ENV_CHECK_TIMEOUT_S="${AI_AGENT_PY_ENV_CHECK_TIMEOUT_S:-60}"
# 0 = ready, 1 = deps missing (a Poetry sync fixes it), 2 = timed out (a blocked import).
_poetry_env_check() {
  [[ -n "${RUNTIME_PYTHON:-}" ]] || return 1
  local rc=0
  ( cd "${PROJECT_ROOT}" && _run_with_timeout "${PY_ENV_CHECK_TIMEOUT_S}" "${RUNTIME_PYTHON}" -c "import importlib; [importlib.import_module(name) for name in ('agent_host','google.genai','jsonschema','dotenv','cryptography','bs4','websockets','pypdf','trafilatura','playwright','docx','openpyxl','pptx','charset_normalizer','httpx')]" ) >/dev/null 2>&1 || rc=$?
  [[ "${rc}" -eq 0 ]] && return 0
  [[ "${rc}" -eq "${TIMED_OUT_RC}" ]] && return 2
  return 1
}

# iCloud offloads files in a synced .venv and imports then block; keep the env in
# .venv.nosync (never synced) behind a .venv symlink.
_ensure_venv_outside_icloud() {
  [[ "${PROJECT_ROOT}" == "${HOME}/Library/Mobile Documents/"* ]] || return 0
  local venv="${PROJECT_ROOT}/.venv" real="${PROJECT_ROOT}/.venv.nosync" stale base_python
  shopt -s nullglob
  for stale in "${PROJECT_ROOT}"/.venv.icloud-old-*; do nohup rm -rf "${stale}" >/dev/null 2>&1 & done
  shopt -u nullglob
  [[ -L "${venv}" ]] && return 0
  base_python="$(command -v python3.13 || true)"
  [[ -n "${base_python}" ]] || { _err env "WARNING: python3.13 not found; leaving the env inside iCloud sync."; return 0; }
  if [[ -e "${venv}" ]]; then
    _log env "One-time move: rebuilding the Python env outside iCloud sync (.venv.nosync)…"
    stale="${PROJECT_ROOT}/.venv.icloud-old-$(date +%s)"
    mv "${venv}" "${stale}"
    nohup rm -rf "${stale}" >/dev/null 2>&1 &
  fi
  [[ -x "${real}/bin/python" ]] || { rm -rf "${real}"; "${base_python}" -m venv "${real}"; }
  ln -s ".venv.nosync" "${venv}"
}

# CLAUDE.md: Python 3.13 is required. Poetry would build a missing env with Homebrew's default
# python3 (3.14 by now), so a missing or wrong-version env is (re)built on python3.13 first.
_ensure_python_313_venv() {
  local venv="${PROJECT_ROOT}/.venv" target link base version
  base="$(command -v python3.13 || true)"
  [[ -n "${base}" ]] || _die python "Python 3.13 is required but python3.13 isn't on PATH. Install it: brew install python@3.13"
  target="${venv}"
  if [[ -L "${venv}" ]]; then
    link="$(readlink "${venv}")"
    if [[ "${link}" == /* ]]; then target="${link}"; else target="${PROJECT_ROOT}/${link}"; fi
  fi
  # Only this checkout's own env folders are ever replaced.
  [[ -n "${PROJECT_ROOT}" && ( "${target}" == "${PROJECT_ROOT}/.venv" || "${target}" == "${PROJECT_ROOT}/.venv.nosync" ) ]] \
    || _die python "Unexpected Python env location ${target}; recreate it: rm -rf .venv .venv.nosync"
  if [[ -x "${target}/bin/python" ]]; then
    version="$("${target}/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
    [[ "${version}" == "3.13" ]] && return 0
    _log python "The Python env runs ${version:-an unknown Python}, not 3.13: rebuilding it on python3.13…"
  fi
  rm -rf "${target}"
  "${base}" -m venv "${target}" || _die python "Couldn't create the Python 3.13 env at ${target}"
}

# Ready the Python env: reuse it when it imports cleanly, else `poetry install --sync`.
# With $1 = background, the sync runs in the background and PYTHON_SYNC_PID is set.
_prepare_python_env() {
  local mode="${1:-foreground}" stamp="${PROJECT_ROOT}/.ai-agent-cache/poetry-deps.stamp" status=0
  mkdir -p "${PROJECT_ROOT}/.ai-agent-cache"
  _ensure_venv_outside_icloud
  _ensure_python_313_venv
  RUNTIME_PYTHON="$(_resolve_runtime_python || true)"
  PYTHON_SYNC_PID=""
  _poetry_env_check || status=$?
  if [[ "${status}" -eq 2 ]]; then
    _err python "The env check didn't finish within ${PY_ENV_CHECK_TIMEOUT_S}s (files likely offloaded by iCloud)."
    _die python "Recreate it: rm -rf .venv .venv.nosync && ./scripts/start_latest_app.sh"
  fi
  if [[ "${status}" -eq 0 ]]; then
    _compute_poetry_deps_fingerprint > "${stamp}"
    _log python "Environment ready (reused)."
    return 0
  fi
  _ensure_poetry
  _log python "Syncing dependencies (poetry install --sync)…"
  if [[ "${mode}" == background ]]; then
    ( cd "${PROJECT_ROOT}" && "${POETRY_BIN}" install --no-interaction --sync ) \
      > "${AI_AGENT_RUN_DIR}/poetry_install.log" 2>&1 &
    PYTHON_SYNC_PID=$!
  else
    ( cd "${PROJECT_ROOT}" && "${POETRY_BIN}" install --no-interaction --sync ) \
      > "${AI_AGENT_RUN_DIR}/poetry_install.log" 2>&1 \
      || _die python "Dependency sync failed — see ${AI_AGENT_RUN_DIR}/poetry_install.log"
    RUNTIME_PYTHON="$(_resolve_runtime_python || true)"
    _compute_poetry_deps_fingerprint > "${stamp}"
  fi
}

_wait_python_env() {
  [[ -n "${PYTHON_SYNC_PID:-}" ]] || return 0
  wait "${PYTHON_SYNC_PID}" || _die python "Dependency sync failed — see ${AI_AGENT_RUN_DIR}/poetry_install.log"
  PYTHON_SYNC_PID=""
  RUNTIME_PYTHON="$(_resolve_runtime_python || true)"
  _compute_poetry_deps_fingerprint > "${PROJECT_ROOT}/.ai-agent-cache/poetry-deps.stamp"
  _log python "Dependencies synced."
}

# A TCP probe without spawning a process (bash's /dev/tcp; loopback answers at once).
_tcp_open() {
  (exec 3<>"/dev/tcp/$1/$2") 2>/dev/null
}

# ──────────────────────────────────────────────────────────────
# Process ownership: only this checkout's processes and their descendants
# ──────────────────────────────────────────────────────────────
TARGET_PIDS=()

_read_lock_pid() {
  local raw
  raw="$(cat "${LOCK_FILE}" 2>/dev/null || true)"
  printf '%s' "${raw%%[^0-9]*}"
}

_pid_command() {
  local pid="${1:-}"
  [[ -z "${pid}" ]] && return 0
  ps -p "${pid}" -o command= 2>/dev/null | head -n 1 || true
}

_is_agent_process_command() {
  local cmd="${1:-}"
  [[ -z "${cmd}" ]] && return 1
  local script interpreter invocation
  # run_backend.sh / run_frontend.sh: launchers of older checkouts may still be running.
  for script in start_latest_app.sh run_backend.sh run_frontend.sh; do
    invocation="${PROJECT_ROOT}/scripts/${script}"
    [[ "${cmd}" == "${invocation}" || "${cmd}" == "${invocation} "* ]] && return 0
    for interpreter in /bin/bash /bin/zsh /bin/sh bash zsh sh '/usr/bin/env bash'; do
      [[ "${cmd}" == "${interpreter} ${invocation}" || "${cmd}" == "${interpreter} ${invocation} "* ]] && return 0
    done
  done
  if [[ "${cmd}" == "${PROJECT_ROOT}/.venv/bin/"* ]]; then
    local relative="${cmd#"${PROJECT_ROOT}/.venv/bin/"}"
    [[ "${relative}" =~ ^python[0-9.]*[[:space:]]+-m[[:space:]]+agent_host[.]main([[:space:]]|$) ]] && return 0
  fi
  return 1
}

_pid_has_checkout_marker() {
  [[ -n "${AI_AGENT_CHECKOUT_ID:-}" ]] || return 1
  # Process environments can hold credentials: reduce them to an exit status only.
  ps eww -p "$1" -o command= 2>/dev/null | awk -v marker="AI_AGENT_CHECKOUT_ID=${AI_AGENT_CHECKOUT_ID}" '
    { for (i = 1; i <= NF; i++) if ($i == marker) found = 1 }
    END { exit !found }
  '
}

_has_target_pid() {
  local needle="$1" pid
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
  if _is_agent_process_command "${cmd}"; then
    _add_target_pid "${candidate}"
  elif _pid_has_checkout_marker "${candidate}"; then
    _add_target_pid "${candidate}"
  fi
  return 0
}

_collect_pids_from_pid_files() {
  local pid_file
  shopt -s nullglob
  for pid_file in "${PROJECT_ROOT}"/artifacts/*/*.pid; do
    _add_target_pid_if_agent "$(cat "${pid_file}" 2>/dev/null || true)"
  done
  shopt -u nullglob
  [[ -f "${LOCK_FILE}" ]] && _add_target_pid_if_agent "$(_read_lock_pid)"
  return 0
}

_collect_pids_by_substring() {
  local needle="$1"
  local pid cmd
  # ps right-aligns PIDs; read splits the PID and keeps spaces inside the command.
  while read -r pid cmd; do
    [[ "${pid}" =~ ^[1-9][0-9]*$ ]] || continue
    [[ "${cmd}" == *"${needle}"* ]] && _add_target_pid_if_agent "${pid}"
  done < <(ps -axo pid=,command= 2>/dev/null || true)
  return 0
}

_collect_child_pids() {
  local queue=("${TARGET_PIDS[@]:-}")
  local parent child
  while [[ ${#queue[@]} -gt 0 ]]; do
    parent="${queue[0]}"
    queue=("${queue[@]:1}")
    [[ -z "${parent}" ]] && continue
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
  _collect_pids_from_pid_files
  _collect_pids_from_backend_port
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/start_latest_app.sh"
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/run_backend.sh"
  _collect_pids_by_substring "${PROJECT_ROOT}/scripts/run_frontend.sh"
  _collect_pids_by_substring "scripts/start_latest_app.sh"
  _collect_pids_by_substring "scripts/run_backend.sh"
  _collect_pids_by_substring "scripts/run_frontend.sh"
  _collect_pids_by_substring "-m agent_host.main"
  _collect_pids_by_substring "AIAgentApp"
  _collect_pids_by_substring "agent_host.main --server"
  _collect_child_pids
  return 0
}

# SIGTERM, a grace period, then SIGKILL — per PID, never a shared process group.
_terminate_collected_pids() {
  local target_pids=() pid alive=()
  if [[ "${TARGET_PIDS+x}" == "x" ]]; then
    for pid in "${TARGET_PIDS[@]-}"; do
      [[ -n "${pid:-}" ]] && target_pids+=("${pid}")
    done
  fi
  [[ ${#target_pids[@]} -eq 0 ]] && return
  echo "[cleanup] Stopping ${#target_pids[@]} AI Agent process(es): ${target_pids[*]}"
  kill "${target_pids[@]}" 2>/dev/null || true
  for _ in {1..30}; do
    alive=()
    for pid in ${target_pids[@]+"${target_pids[@]}"}; do
      kill -0 "${pid}" 2>/dev/null && alive+=("${pid}")
    done
    [[ ${#alive[@]} -eq 0 ]] && break
    sleep 0.2
  done
  if [[ ${#alive[@]} -gt 0 ]]; then
    echo "[cleanup] Force-killing stubborn processes: ${alive[*]}"
    kill -9 "${alive[@]}" 2>/dev/null || true
    sleep 0.3
  fi
}

_assert_backend_port_released() {
  command -v lsof >/dev/null 2>&1 || return 0
  local pid
  while IFS= read -r pid; do
    [[ -n "${pid}" ]] || continue
    echo "[cleanup] Port ${AI_AGENT_BACKEND_PORT} is still in use (pid ${pid}); close its owner or choose another port." >&2
    return 1
  done < <(lsof -tiTCP:"${AI_AGENT_BACKEND_PORT}" -sTCP:LISTEN 2>/dev/null || true)
  return 0
}

_clean_python_cache() {
  # Prune trees that hold no project bytecode (fast on large checkouts).
  find "${PROJECT_ROOT}" \
    \( -name ".venv*" -o -name ".git" -o -name ".build" -o -name "artifacts" -o -name "node_modules" \
       -o -name ".ai-agent-cache" -o -name "ui" -o -name "runtime" -o -name "design" \) -prune -o \
    \( -type d -name "__pycache__" -exec rm -rf {} + \) -o \( -name "*.pyc" -delete \) 2>/dev/null || true
  rm -rf "${PROJECT_ROOT}/.pytest_cache" "${PROJECT_ROOT}/.mypy_cache" "${PROJECT_ROOT}/.ruff_cache" 2>/dev/null || true
}

MAX_ARTIFACT_RUNS="${AI_AGENT_MAX_ARTIFACT_RUNS:-10}"
_rotate_artifacts() {
  [[ "${KEEP_ARTIFACTS:-0}" -eq 1 ]] && return
  local artifact_root="${PROJECT_ROOT}/artifacts" dirs=() d i
  [[ -d "${artifact_root}" ]] || return
  while IFS= read -r d; do dirs+=("${d}"); done < <(ls -1dt "${artifact_root}"/*/ 2>/dev/null || true)
  if [[ ${#dirs[@]} -gt ${MAX_ARTIFACT_RUNS} ]]; then
    for (( i = MAX_ARTIFACT_RUNS; i < ${#dirs[@]}; i++ )); do rm -rf "${dirs[${i}]}"; done
  fi
}

_fresh_start_cleanup() {
  _collect_related_pids
  _terminate_collected_pids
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

_acquire_startup_lock() {
  ( set -o noclobber; printf '%s\n' "$$" > "${LOCK_FILE}" ) 2>/dev/null
}

# One startup per checkout. A live holder is never signalled: wait for it to exit.
_take_startup_lock() {
  if ! _acquire_startup_lock; then
    local existing_pid
    existing_pid="$(_read_lock_pid)"
    if [[ -n "${existing_pid}" ]] && [[ "${existing_pid}" != "$$" ]] && kill -0 "${existing_pid}" 2>/dev/null; then
      echo "[lock] FATAL: startup lock is held by a live process (pid=${existing_pid}); retry after it exits." >&2
      exit 1
    fi
    echo "[lock] Removing stale lock file."
    rm -f "${LOCK_FILE}"
    _acquire_startup_lock || { echo "[lock] FATAL: Failed to acquire startup lock." >&2; exit 1; }
  fi
}

cleanup() {
  set +e
  if [[ -f "${LOCK_FILE}" ]] && [[ "$(cat "${LOCK_FILE}" 2>/dev/null || true)" == "$$" ]]; then
    rm -f "${LOCK_FILE}"
  fi
  # PID files can be stale: same ownership checks as startup, never a process group.
  TARGET_PIDS=()
  if [[ -f "${FRONTEND_PID_FILE}" ]]; then
    _add_target_pid_if_agent "$(cat "${FRONTEND_PID_FILE}" 2>/dev/null || true)"
  fi
  if [[ "${SKIP_BACKEND}" -eq 0 ]] && [[ -f "${BACKEND_PID_FILE}" ]]; then
    _add_target_pid_if_agent "$(cat "${BACKEND_PID_FILE}" 2>/dev/null || true)"
  fi
  _collect_child_pids
  _terminate_collected_pids
  return 0
}

# ──────────────────────────────────────────────────────────────
# Signing: one stable identity, never ad-hoc (TCC/Keychain grants key on it)
# ──────────────────────────────────────────────────────────────
_resolve_sign_identity() {
  if [[ -n "${AI_AGENT_SIGN_IDENTITY:-}" ]]; then printf '%s' "${AI_AGENT_SIGN_IDENTITY}"; return 0; fi
  if security find-identity -v -p codesigning 2>/dev/null | grep -qF "AIAgent Local Dev"; then
    printf '%s' "AIAgent Local Dev"; return 0
  fi
  local first
  first="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/^[[:space:]]*[0-9][)][[:space:]]*[0-9A-F]\{40\}[[:space:]]*"\(.*\)"$/\1/p' | head -1)"
  [[ -n "${first}" ]] && { printf '%s' "${first}"; return 0; }
  return 1
}

# Fail fast, before minutes of building, when no stable identity exists.
_require_stable_identity() {
  if ! SIGN_IDENTITY="$(_resolve_sign_identity)"; then
    echo "[sign] FATAL: no stable code-signing identity found. Set AI_AGENT_SIGN_IDENTITY to an existing identity." >&2
    exit 1
  fi
  if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "[sign] FATAL: a stable identity is required; ad-hoc signing resets credential access." >&2
    exit 1
  fi
}

# ──────────────────────────────────────────────────────────────
# Swift build
# ──────────────────────────────────────────────────────────────
_clean_swift_build_dir() {
  local build_dir="$1" attempt
  [[ -d "${build_dir}" ]] || return 0
  for attempt in 1 2 3 4 5 6; do
    rm -rf "${build_dir}" 2>/dev/null || true
    [[ ! -e "${build_dir}" ]] && return 0
    chmod -R u+w "${build_dir}" 2>/dev/null || true
    sleep 0.2
  done
  _err build "FATAL: Unable to remove Swift build dir: ${build_dir}"
  return 1
}

_wipe_swift_build() {
  _clean_swift_build_dir "${AI_AGENT_SWIFT_BUILD_DIR}" && _clean_swift_build_dir "${CACHE_ROOT}"
}

# The build's own status decides success: PIPESTATUS is read before anything else runs
# (a trailing `|| true` would replace it with true's status and turn a dead build green).
_swift_build_once() {
  local status
  mkdir -p "${CACHE_ROOT}/clang-module-cache" "${CACHE_ROOT}/swift-module-cache"
  set +e
  ( cd "${PROJECT_ROOT}" \
    && CLANG_MODULE_CACHE_PATH="${CACHE_ROOT}/clang-module-cache" \
       SWIFT_MODULE_CACHE_PATH="${CACHE_ROOT}/swift-module-cache" \
       swift build --package-path ui -c debug --scratch-path "${AI_AGENT_SWIFT_BUILD_DIR}" 2>&1 ) \
    | tee -a "${BUILD_LOG}" | grep -E "error:|warning: unreachable|Compiling AIAgentApp|Build complete"
  status=${PIPESTATUS[0]}
  set -e
  return "${status}"
}

# Incremental build; on failure restart a wedged asset compiler and retry once from clean.
_swift_build() {
  local clean="${1:-0}"
  if [[ "${clean}" -eq 1 ]]; then
    _log build "--clean: removing Swift build output and toolchain caches…"
    _wipe_swift_build || return 1
  fi
  _swift_build_once && return 0
  if tail -n 400 "${BUILD_LOG}" 2>/dev/null | grep -qE "TDDistiller|assetcatalog_dependencies_thinned"; then
    _log build "The asset-catalog compiler (ibtoold) is wedged; restarting it…"
    pkill -x ibtoold 2>/dev/null || true
    sleep 1
  fi
  _log build "Build failed; retrying once from clean…"
  _wipe_swift_build && _swift_build_once
}

# The products directory, asked once from SwiftPM (layouts differ between toolchains).
_products_dir() {
  if [[ -z "${PRODUCTS_DIR:-}" ]]; then
    PRODUCTS_DIR="$(cd "${PROJECT_ROOT}" && swift build --package-path ui -c debug \
      --scratch-path "${AI_AGENT_SWIFT_BUILD_DIR}" --show-bin-path 2>/dev/null || true)"
    [[ -n "${PRODUCTS_DIR}" && -d "${PRODUCTS_DIR}" ]] || PRODUCTS_DIR="${AI_AGENT_SWIFT_BUILD_DIR}/debug"
  fi
  printf '%s' "${PRODUCTS_DIR}"
}

# The Full Access helper (agent environment, Phase G): its own SwiftPM package, built next
# to the app (release), bundled at Contents/MacOS/AIAgentHelper with its LaunchDaemon plist.
_helper_binary() {
  local scratch="${AI_AGENT_SWIFT_BUILD_DIR}/helper"
  # Incremental: a no-op build takes a second or two.
  ( cd "${PROJECT_ROOT}" \
    && swift build --package-path runtime/AIAgentHelper -c release --product AIAgentHelper \
         --scratch-path "${scratch}" >>"${BUILD_LOG:-/dev/null}" 2>&1 ) \
    || _die frontend "the Full Access helper didn't build (see ${BUILD_LOG:-the build log})"
  [[ -x "${scratch}/release/AIAgentHelper" ]] || _die frontend "the Full Access helper binary is missing"
  printf '%s' "${scratch}/release/AIAgentHelper"
}

# The hidden Mac's guest agent (agent environment, Phase H): never run on this Mac; the app
# copies it into the hidden Mac's one-time setup. Bundled at Contents/Helpers/agentd-mac.
_guest_agent_binary() {
  local scratch="${AI_AGENT_SWIFT_BUILD_DIR}/agentvm"
  ( cd "${PROJECT_ROOT}" \
    && swift build --package-path runtime/AgentVM -c release --product agentd-mac \
         --scratch-path "${scratch}" >>"${BUILD_LOG:-/dev/null}" 2>&1 ) \
    || _die frontend "the hidden Mac's guest agent didn't build (see ${BUILD_LOG:-the build log})"
  [[ -x "${scratch}/release/agentd-mac" ]] || _die frontend "the hidden Mac's guest agent binary is missing"
  printf '%s' "${scratch}/release/agentd-mac"
}

# ──────────────────────────────────────────────────────────────
# App bundle: assemble, sign, verify (a real .app via LaunchServices so TCC applies)
# ──────────────────────────────────────────────────────────────
_assemble_bundle() {
  local products binary src_plist app_plist min_macos res nb bn key helper guest_agent
  products="$(_products_dir)"
  binary="${products}/AIAgentApp"
  [[ -x "${binary}" ]] || _die frontend "built binary not found at ${binary}"
  rm -rf "${APP_BUNDLE}"
  mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
  cp "${binary}" "${APP_BUNDLE}/Contents/MacOS/AIAgentApp"
  # The Full Access helper and its daemon plist (SMAppService.daemon finds it there).
  helper="$(_helper_binary)" || exit 1
  cp "${helper}" "${APP_BUNDLE}/Contents/MacOS/AIAgentHelper"
  mkdir -p "${APP_BUNDLE}/Contents/Library/LaunchDaemons"
  cp "${PROJECT_ROOT}/ui/AIAgentUI/App/LaunchDaemons/com.aiagent.helper.plist" \
     "${APP_BUNDLE}/Contents/Library/LaunchDaemons/com.aiagent.helper.plist"
  plutil -lint "${APP_BUNDLE}/Contents/Library/LaunchDaemons/com.aiagent.helper.plist" >/dev/null \
    || _die frontend "the helper's LaunchDaemon plist is malformed"
  # The hidden Mac's guest agent (copied into the hidden Mac at setup, never run here).
  guest_agent="$(_guest_agent_binary)" || exit 1
  mkdir -p "${APP_BUNDLE}/Contents/Helpers"
  cp "${guest_agent}" "${APP_BUNDLE}/Contents/Helpers/agentd-mac"
  # SwiftPM resource bundles go in Contents/Resources: the generated Bundle.module has no
  # build-dir fallback, so anywhere else traps the app on first use.
  for res in "${products}"/*.bundle; do
    [[ -e "${res}" ]] && cp -R "${res}" "${APP_BUNDLE}/Contents/Resources/"
  done
  # Info.plist from the app's source plist (the Xcode build's file), variables filled in.
  src_plist="${PROJECT_ROOT}/ui/AIAgentUI/App/Info.plist"
  app_plist="${APP_BUNDLE}/Contents/Info.plist"
  min_macos="$(sed -n 's/.*\.macOS(\.v\([0-9][0-9]*\)).*/\1/p' "${PROJECT_ROOT}/ui/Package.swift" | head -1)"
  cp "${src_plist}" "${app_plist}"
  plutil -convert xml1 "${app_plist}"
  plutil -replace CFBundleExecutable -string "AIAgentApp" "${app_plist}"
  plutil -replace CFBundleIdentifier -string "${SIGN_BUNDLE_ID}" "${app_plist}"
  plutil -replace CFBundleName -string "AI Agent" "${app_plist}"
  plutil -replace CFBundlePackageType -string "APPL" "${app_plist}"
  plutil -replace CFBundleDevelopmentRegion -string "en" "${app_plist}"
  plutil -replace LSMinimumSystemVersion -string "${min_macos:-14}.0" "${app_plist}"
  for key in NSMainStoryboardFile CFBundleIconFile; do
    if [[ "$(plutil -extract "${key}" raw -o - "${app_plist}" 2>/dev/null)" == "" ]]; then
      plutil -remove "${key}" "${app_plist}" 2>/dev/null || true
    fi
  done
  if plutil -convert json -o - "${app_plist}" | grep -q '\$('; then
    _die frontend "Info.plist still has an unfilled \$(…) build variable."
  fi
  # A missing privacy usage string makes macOS SIGABRT the app on first use of it.
  for key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSAppleEventsUsageDescription; do
    plutil -extract "${key}" raw -o - "${app_plist}" >/dev/null 2>&1 \
      || _die frontend "${key} missing from the app bundle — the app would crash when it uses that resource."
  done
  # Flat (older SwiftPM) resource bundles need an Info.plist to be signable.
  for nb in "${APP_BUNDLE}"/Contents/Resources/*.bundle; do
    [[ -d "${nb}" ]] || continue
    if [[ ! -f "${nb}/Info.plist" ]] && [[ ! -f "${nb}/Contents/Info.plist" ]]; then
      bn="$(basename "${nb}" .bundle)"
      printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
        "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>${SIGN_BUNDLE_ID}.${bn}</string>" \
        '<key>CFBundlePackageType</key><string>BNDL</string></dict></plist>' > "${nb}/Info.plist"
    fi
  done
  # codesign refuses extended attributes / resource forks.
  xattr -cr "${APP_BUNDLE}" 2>/dev/null || true
}

# Sign with a stable identity so the TCC grant attaches and persists. Nested resource
# bundles are signed before the outer app. The app gets exactly one entitlement:
# com.apple.security.virtualization (the agent's Linux VM).
_sign_and_verify_bundle() {
  local identity sign_ok=1 nb assessment res_bundle
  local entitlements="${RUNTIME_ENTITLEMENTS:-${PROJECT_ROOT:-.}/ui/AIAgentUI/App/AIAgentRuntime.entitlements}"
  if ! identity="$(_resolve_sign_identity)"; then
    echo "[frontend] FATAL: no stable code-signing identity found. Set AI_AGENT_SIGN_IDENTITY to an existing code-signing identity." >&2
    exit 1
  fi
  if [[ "${identity}" == "-" ]]; then
    echo "[frontend] FATAL: a stable signing identity is required; ad-hoc signing resets saved credential access." >&2
    exit 1
  fi
  for nb in "${APP_BUNDLE}"/Contents/Resources/*.bundle; do
    [[ -d "${nb}" ]] || continue
    codesign --force --sign "${identity}" "${nb}" >>"${LOG_FILE}" 2>&1 || sign_ok=0
  done
  # The helper is nested code: signed (same identity, hardened runtime) before the app seals
  # it. It serves only an app of the same team, so an ad-hoc identity never reaches here.
  if [[ -e "${APP_BUNDLE}/Contents/MacOS/AIAgentHelper" ]]; then
    codesign --force --identifier com.aiagent.helper --options runtime --sign "${identity}" \
      "${APP_BUNDLE}/Contents/MacOS/AIAgentHelper" >>"${LOG_FILE}" 2>&1 || sign_ok=0
  fi
  if [[ -e "${APP_BUNDLE}/Contents/Helpers/agentd-mac" ]]; then
    codesign --force --identifier com.aiagent.agentd-mac --options runtime --sign "${identity}" \
      "${APP_BUNDLE}/Contents/Helpers/agentd-mac" >>"${LOG_FILE}" 2>&1 || sign_ok=0
  fi
  if codesign --force --identifier "${SIGN_BUNDLE_ID}" --sign "${identity}" \
      --entitlements "${entitlements}" "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1 && [[ "${sign_ok}" -eq 1 ]]; then
    echo "[frontend] Signed app bundle with '${identity}' (id=${SIGN_BUNDLE_ID})"
  else
    echo "[frontend] FATAL: stable app signing failed (see ${LOG_FILE}); refusing to launch with a changed identity." >&2
    exit 1
  fi
  # Refuse a revoked certificate instead of changing identity and invalidating grants.
  assessment="$(spctl -a -t exec -vv "${APP_BUNDLE}" 2>&1 || true)"
  if [[ "${assessment}" == *CERT_REVOKED* ]]; then
    echo "[frontend] FATAL: signing certificate '${identity}' is revoked; choose a valid stable identity." >&2
    exit 1
  fi
  res_bundle="${APP_BUNDLE}/Contents/Resources/AIAgentUI_AIAgentApp.bundle"
  if [[ ! -d "${res_bundle}" ]]; then
    echo "[frontend] FATAL: ${res_bundle} is missing — the app would trap the first time it loads a resource." >&2
    exit 1
  fi
  if [[ -z "$(find "${res_bundle}" -name secrets.json -type f 2>/dev/null | head -1)" ]]; then
    echo "[frontend] FATAL: secrets.json is missing from ${res_bundle} — the shell's redactor can't load its patterns." >&2
    exit 1
  fi
  # Chat math (SwiftMath) loads its fonts from its own resource bundle on the first formula;
  # its MIT notice ships beside them.
  math_bundle="${APP_BUNDLE}/Contents/Resources/SwiftMath_SwiftMath.bundle"
  if [[ -z "$(find "${math_bundle}" -name latinmodern-math.otf -type f 2>/dev/null | head -1)" ]]; then
    echo "[frontend] FATAL: ${math_bundle} has no latinmodern-math.otf — chat math would trap on its first formula." >&2
    exit 1
  fi
  if [[ -z "$(find "${math_bundle}" -name SwiftMath-LICENSE.txt -type f 2>/dev/null | head -1)" ]]; then
    echo "[frontend] FATAL: ${math_bundle} has no SwiftMath-LICENSE.txt — SwiftMath's MIT notice must ship with it." >&2
    exit 1
  fi
  if ! codesign --verify --deep --strict "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1; then
    echo "[frontend] FATAL: signature verification failed for ${APP_BUNDLE} (see ${LOG_FILE})." >&2
    exit 1
  fi
  echo "[frontend] App bundle verified (resources, Info.plist, privacy strings, signature)"
}

# The env the app needs (`open` does not inherit the shell's environment).
_frontend_open_env() {
  local k v
  open_env=( --env "AI_AGENT_DISABLE_BOOTSTRAP_REEXEC=1" --env "AI_AGENT_BOOTSTRAPPED=1" )
  if [[ "${APP_MANAGED}" -eq 1 ]]; then
    # No backend URL/token: the app starts its own backend (and restarts it on a new key).
    open_env+=( --env "AI_AGENT_PROJECT_ROOT=${PROJECT_ROOT}" )
    unset AI_AGENT_BACKEND_URL AI_AGENT_IPC_AUTH_TOKEN
  else
    open_env+=( --env "AI_AGENT_BACKEND_URL=${AI_AGENT_BACKEND_URL}"
                --env "AI_AGENT_IPC_AUTH_TOKEN=${AI_AGENT_IPC_AUTH_TOKEN:-}" )
  fi
  while IFS='=' read -r k v; do
    case "${k}" in
      AI_AGENT_BACKEND_URL|AI_AGENT_IPC_AUTH_TOKEN|AI_AGENT_DISABLE_BOOTSTRAP_REEXEC|AI_AGENT_BOOTSTRAPPED|AI_AGENT_PROJECT_ROOT) ;;
      AI_AGENT_*) open_env+=( --env "${k}=${v}" ) ;;
    esac
  done < <(env | grep '^AI_AGENT_' || true)
}

_find_frontend_pid() {
  local pid cmd
  while read -r pid cmd; do
    [[ "${pid}" =~ ^[1-9][0-9]*$ ]] || continue
    if [[ "${cmd}" == "${APP_BUNDLE}/Contents/MacOS/AIAgentApp" \
      || "${cmd}" == "${APP_BUNDLE}/Contents/MacOS/AIAgentApp "* ]]; then
      printf '%s' "${pid}"
      return 0
    fi
  done < <(ps -axo pid=,command= 2>/dev/null || true)
  return 1
}

# Launch via LaunchServices (`open`): a bare binary gets no TCC attribution.
_launch_frontend() {
  local background="$1" pid_file="$2" pid=""
  _frontend_open_env
  _log frontend "Launching ${APP_BUNDLE}…"
  if [[ "${background}" -eq 1 ]]; then
    open -n "${open_env[@]}" "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1
    for _ in $(seq 1 40); do
      pid="$(_find_frontend_pid || true)"
      [[ -n "${pid}" ]] && break
      sleep 0.25
    done
    if [[ -n "${pid}" ]]; then
      echo "${pid}" > "${pid_file}"
      echo "frontend_pid=${pid}"
    else
      _err frontend "WARN: could not resolve the launched app's PID"
    fi
    return 0
  fi
  open -n -W "${open_env[@]}" "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1
}

# ──────────────────────────────────────────────────────────────
# Backend
# ──────────────────────────────────────────────────────────────
_start_backend_background() {
  local pid_file="$1" log="${AI_AGENT_RUN_DIR}/backend.log" pid deadline
  [[ -n "${AI_AGENT_IPC_AUTH_TOKEN:-}" ]] || { AI_AGENT_IPC_AUTH_TOKEN="$(uuidgen)"; export AI_AGENT_IPC_AUTH_TOKEN; }
  ( cd "${PROJECT_ROOT}" && exec "${RUNTIME_PYTHON}" -m agent_host.main --server \
      --host "${AI_AGENT_BACKEND_HOST}" --port "${AI_AGENT_BACKEND_PORT}" --verbose ) >>"${log}" 2>&1 &
  pid=$!
  echo "${pid}" > "${pid_file}"
  echo "backend_pid=${pid}"
  deadline=$((SECONDS + 60))
  while [[ ${SECONDS} -lt ${deadline} ]]; do
    kill -0 "${pid}" 2>/dev/null || break
    _tcp_open "${AI_AGENT_BACKEND_HOST}" "${AI_AGENT_BACKEND_PORT}" && return 0
    sleep 0.1
  done
  if kill -0 "${pid}" 2>/dev/null; then
    _err backend "Backend failed to listen within 60s: ${AI_AGENT_BACKEND_URL}"
  else
    _err backend "Backend exited before listening on ${AI_AGENT_BACKEND_URL}"
  fi
  tail -20 "${log}" 2>/dev/null || true
  exit 1
}

# Full WebSocket + JSON-RPC liveness: auth.hello → ping; version is informational.
_hc_rpc() {
  [[ -n "${RUNTIME_PYTHON:-}" ]] || return 2
  AI_AGENT_BACKEND_URL="${AI_AGENT_BACKEND_URL}" AI_AGENT_IPC_AUTH_TOKEN="${AI_AGENT_IPC_AUTH_TOKEN:-}" \
  "${RUNTIME_PYTHON}" - <<'PY'
import asyncio, json, os, sys
from websockets.asyncio.client import connect
URL, TOKEN = os.environ["AI_AGENT_BACKEND_URL"], (os.environ.get("AI_AGENT_IPC_AUTH_TOKEN") or "").strip()

async def rpc(ws, method, params=None):
    rid = f"healthcheck-{method}"
    await ws.send(json.dumps({"jsonrpc": "2.0", "id": rid, "method": method, **({"params": params} if params else {})}))
    resp = json.loads(await asyncio.wait_for(ws.recv(), timeout=5.0))
    if resp.get("id") != rid or resp.get("type") != "result":
        raise RuntimeError(f"{method} -> {resp}")
    return resp

async def main():
    async with connect(URL, max_size=16 * 1_048_576) as ws:
        if TOKEN:
            await rpc(ws, "auth.hello", {"client_name": "healthcheck", "client_pid": os.getpid(),
                                          "protocol_version": "2.0.0", "auth_token": TOKEN})
        await rpc(ws, "ping")
        print("ping-ok")

try:
    asyncio.run(asyncio.wait_for(main(), timeout=12.0))
except Exception as exc:
    print(f"rpc healthcheck failed: {exc}", file=sys.stderr); sys.exit(1)
PY
}

# ──────────────────────────────────────────────────────────────
# Agent VM guest image (runtime/AgentVM): built once, in the background when missing
# ──────────────────────────────────────────────────────────────
_vm_image_present() {
  [[ -s "${VM_ASSET_DIR}/Image" && -s "${VM_ASSET_DIR}/agent-rootfs.cpio.gz" ]]
}

_ensure_vm_image_background() {
  [[ "${AI_AGENT_SKIP_VM_IMAGE:-0}" == 1 ]] && return 0
  _vm_image_present && { _log vm "Guest image ready."; return 0; }
  _log vm "Guest image missing; building it in the background (log: ${AI_AGENT_RUN_DIR}/vm_image.log)."
  _log vm "Until it's ready, the shell runs everything on the host sandbox."
  nohup bash "${PROJECT_ROOT}/runtime/AgentVM/scripts/build-guest-image.sh" "${VM_ASSET_DIR}" \
    > "${AI_AGENT_RUN_DIR}/vm_image.log" 2>&1 &
}

# ──────────────────────────────────────────────────────────────
# Commands
# ──────────────────────────────────────────────────────────────
_elapsed() { printf '%ss' "$(( SECONDS - $1 ))"; }

cmd_start() {
  RUN_ID=""; SKIP_BACKEND=0; APP_MANAGED=1; KEEP_ARTIFACTS=0; CLEAN_BUILD=0; RUN_HEALTHCHECK=1
  HEALTHCHECK_TIMEOUT_MS="${AI_AGENT_HEALTHCHECK_TIMEOUT_MS:-30000}"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) RUN_ID="${2:-}"; shift 2 ;;
      --skip-backend) SKIP_BACKEND=1; shift ;;
      --keep-artifacts) KEEP_ARTIFACTS=1; shift ;;
      --clean) CLEAN_BUILD=1; shift ;;
      --external-backend) APP_MANAGED=0; shift ;;
      --no-healthcheck) RUN_HEALTHCHECK=0; shift ;;
      --healthcheck-timeout) HEALTHCHECK_TIMEOUT_MS="${2:-30000}"; shift 2 ;;
      *) _die start "Unknown argument: $1 (see the header of scripts/start_latest_app.sh)" ;;
    esac
  done
  local t0=${SECONDS} phase
  _setup_env --run-id "${RUN_ID}"
  export AI_AGENT_BOOTSTRAPPED=1
  echo "================================================================"
  echo "  AI Agent — fresh build startup"
  echo "================================================================"

  # Fail fast, before cleanup and the long build.
  command -v swift >/dev/null 2>&1 || _die prereq "swift is required but was not found in PATH."
  _require_stable_identity

  _fresh_start_cleanup
  _take_startup_lock
  BACKEND_PID_FILE="${AI_AGENT_RUN_DIR}/startup_backend.pid"
  FRONTEND_PID_FILE="${AI_AGENT_RUN_DIR}/startup_frontend.pid"
  BUILD_LOG="${AI_AGENT_RUN_DIR}/startup_build.log"
  LOG_FILE="${AI_AGENT_RUN_DIR}/frontend.log"
  trap cleanup EXIT INT TERM

  _log config "run_dir = ${AI_AGENT_RUN_DIR}"
  if git -C "${PROJECT_ROOT}" rev-parse --git-dir >/dev/null 2>&1; then
    local dirty
    dirty="$(git -C "${PROJECT_ROOT}" status --porcelain 2>/dev/null | wc -l | tr -d '[:space:]')"
    _log config "code = $(git -C "${PROJECT_ROOT}" rev-parse --abbrev-ref HEAD)@$(git -C "${PROJECT_ROOT}" rev-parse --short HEAD) ($([[ "${dirty}" == 0 ]] && echo clean || echo "+${dirty} uncommitted"))"
  fi

  # Phase 1 (parallel): Python env sync and the VM image in the background, Swift build in front.
  phase=${SECONDS}
  _prepare_python_env background
  _ensure_vm_image_background
  _log build "Compiling the Swift frontend (log: ${BUILD_LOG})…"
  _swift_build "${CLEAN_BUILD}" || _die build "Swift build failed — see ${BUILD_LOG}"
  _wait_python_env
  _log time "build $(_elapsed "${phase}")"

  # Phase 2: assemble, sign, verify.
  phase=${SECONDS}
  _assemble_bundle
  _sign_and_verify_bundle
  _log time "package $(_elapsed "${phase}")"

  # Phase 3: backend (external mode only) and frontend.
  export AI_AGENT_PING_TIMEOUT_MS="${AI_AGENT_PING_TIMEOUT_MS:-5000}"
  if [[ "${APP_MANAGED}" -eq 1 ]]; then
    SKIP_BACKEND=1
    _log launch "App-managed backend: the app starts it (and restarts it on a new API key)."
  elif [[ "${SKIP_BACKEND}" -eq 0 ]]; then
    _start_backend_background "${BACKEND_PID_FILE}"
    _log launch "Backend is listening on ${AI_AGENT_BACKEND_URL}."
  fi
  _launch_frontend 1 "${FRONTEND_PID_FILE}"
  local frontend_pid
  frontend_pid="$(cat "${FRONTEND_PID_FILE}" 2>/dev/null || true)"

  # Phase 4: health.
  if [[ "${RUN_HEALTHCHECK}" -eq 1 ]]; then
    local failed=0 deadline
    if [[ -n "${frontend_pid}" ]] && kill -0 "${frontend_pid}" 2>/dev/null; then
      echo "  [ ✓ ] Frontend process — pid ${frontend_pid}"
    else
      echo "  [ ✗ ] Frontend process — exited during startup (see ${LOG_FILE})"; failed=1
    fi
    if [[ "${SKIP_BACKEND}" -eq 0 ]]; then
      deadline=$(( SECONDS + (HEALTHCHECK_TIMEOUT_MS + 999) / 1000 ))
      until _tcp_open "${AI_AGENT_BACKEND_HOST}" "${AI_AGENT_BACKEND_PORT}" || [[ ${SECONDS} -ge ${deadline} ]]; do sleep 0.25; done
      if _hc_rpc >/dev/null 2>&1 || { sleep 1; _hc_rpc >/dev/null 2>&1; }; then
        echo "  [ ✓ ] Backend RPC — auth.hello + ping"
      else
        echo "  [ ✗ ] Backend RPC — no valid response"; failed=1
      fi
    fi
    if [[ "${failed}" -eq 1 ]]; then
      _err health "FATAL: a critical service did not come up. Logs: ${AI_AGENT_RUN_DIR}"
      tail -20 "${AI_AGENT_RUN_DIR}/backend.log" 2>/dev/null || true
      exit 1
    fi
  fi
  _log time "startup total $(_elapsed "${t0}")"
  _log run "App is live. Press Ctrl-C to stop it."
  if [[ -n "${frontend_pid}" ]]; then
    while kill -0 "${frontend_pid}" 2>/dev/null; do sleep 1; done
    _log run "Frontend exited."
  fi
}

cmd_frontend() {
  local run_id="" background=0 pid_file="" skip_build=0 assemble_only=0
  APP_MANAGED=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="${2:-}"; shift 2 ;;
      --background) background=1; shift ;;
      --pid-file) pid_file="${2:-}"; shift 2 ;;
      --skip-build) skip_build=1; shift ;;
      --app-managed) APP_MANAGED=1; shift ;;
      --assemble-only) assemble_only=1; shift ;;
      *) _die frontend "Unknown argument: $1" ;;
    esac
  done
  _setup_env --run-id "${run_id}"
  LOG_FILE="${AI_AGENT_RUN_DIR}/frontend.log"
  BUILD_LOG="${LOG_FILE}"
  _require_stable_identity
  if [[ "${skip_build}" -eq 0 ]]; then
    _log frontend "Building the Swift frontend…"
    _swift_build 0 || _die frontend "Swift build failed. See ${LOG_FILE}"
  fi
  _assemble_bundle
  _sign_and_verify_bundle
  if [[ "${assemble_only}" -eq 1 ]]; then
    echo "app_bundle=${APP_BUNDLE}"
    return 0
  fi
  _launch_frontend "${background}" "${pid_file:-${AI_AGENT_RUN_DIR}/frontend.pid}"
}

cmd_backend() {
  local run_id="" background=0 pid_file=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --run-id) run_id="${2:-}"; shift 2 ;;
      --background) background=1; shift ;;
      --pid-file) pid_file="${2:-}"; shift 2 ;;
      *) _die backend "Unknown argument: $1" ;;
    esac
  done
  _setup_env --run-id "${run_id}"
  _prepare_python_env foreground
  [[ -n "${RUNTIME_PYTHON:-}" ]] || _die backend "no usable project Python runtime found."
  echo "backend_url=${AI_AGENT_BACKEND_URL}"
  echo "backend_log=${AI_AGENT_RUN_DIR}/backend.log"
  if [[ "${background}" -eq 1 ]]; then
    _start_backend_background "${pid_file:-${AI_AGENT_RUN_DIR}/backend.pid}"
    return 0
  fi
  [[ -n "${AI_AGENT_IPC_AUTH_TOKEN:-}" ]] || { AI_AGENT_IPC_AUTH_TOKEN="$(uuidgen)"; export AI_AGENT_IPC_AUTH_TOKEN; }
  cd "${PROJECT_ROOT}"
  exec "${RUNTIME_PYTHON}" -m agent_host.main --server --host "${AI_AGENT_BACKEND_HOST}" \
    --port "${AI_AGENT_BACKEND_PORT}" --verbose >>"${AI_AGENT_RUN_DIR}/backend.log" 2>&1
}

# launchd backend for iOS over Tailscale: TLS required, stable pairing token.
cmd_daemon() {
  local python="${PROJECT_ROOT}/.venv/bin/python3" host="0.0.0.0" port="8765"
  local log_dir="${HOME}/Library/Logs/AIAgent" env_file="${PROJECT_ROOT}/scripts/.env"
  local runtime_dir="${HOME}/Library/Application Support/AIAgent" token_file key value token
  token_file="${runtime_dir}/pairing-auth-token"
  mkdir -p "${log_dir}" "${runtime_dir}"
  chmod 700 "${runtime_dir}" 2>/dev/null || true
  if [[ -f "${env_file}" ]]; then set -a; source "${env_file}"; set +a; fi
  # An API key is required, exported above or in the project .env (checked without printing).
  if [[ -z "${GOOGLE_API_KEY:-}" ]] \
    && ! grep -Eq '^[[:space:]]*(export[[:space:]]+)?GOOGLE_API_KEY=.+' "${PROJECT_ROOT}/.env" 2>/dev/null; then
    echo "$(date): ERROR - GOOGLE_API_KEY not set. Create ${env_file} (chmod 600) with GOOGLE_API_KEY=…" >&2
    exit 1
  fi
  if [[ ! -s "${token_file}" ]]; then
    ( umask 077; uuidgen > "${token_file}" )
  fi
  token="$(tr -d '\r\n' < "${token_file}")"
  [[ -n "${token}" ]] || { echo "$(date): ERROR - pairing token file is empty: ${token_file}" >&2; exit 1; }
  export AI_AGENT_IPC_AUTH_TOKEN="${token}" AI_AGENT_IPC_HOST="${host}" AI_AGENT_ENV="production" PYTHONUNBUFFERED=1
  # TLS for iOS ATS (wss://); never silently downgrade this remote path to ws://.
  while IFS='=' read -r key value; do
    case "${key}" in
      TLS_CERT_PATH) export AI_AGENT_TLS_CERT="${value}" ;;
      TLS_KEY_PATH) export AI_AGENT_TLS_KEY="${value}" ;;
    esac
  done < <("${PROJECT_ROOT}/scripts/ensure-backend-tls.sh")
  if [[ -z "${AI_AGENT_TLS_CERT:-}" || -z "${AI_AGENT_TLS_KEY:-}" ]]; then
    echo "$(date): ERROR - failed to provision backend TLS assets." >&2
    exit 1
  fi
  export AI_AGENT_REQUIRE_TLS="1"
  echo "$(date): Starting AI Agent backend on ${host}:${port} (PID $$)"
  cd "${PROJECT_ROOT}"
  exec "${python}" -m agent_host.main --server --host "${host}" --port "${port}"
}

cmd_stop() {
  _setup_env "$@"
  _collect_related_pids
  _terminate_collected_pids
  _log stop "Done."
}

cmd_vm_image() {
  _setup_env "$@"
  if _vm_image_present; then _log vm "Guest image ready: ${VM_ASSET_DIR}"; return 0; fi
  bash "${PROJECT_ROOT}/runtime/AgentVM/scripts/build-guest-image.sh" "${VM_ASSET_DIR}"
}

# Library mode: `source scripts/start_latest_app.sh [--run-id X]` sets up the environment only.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  _setup_env "$@"
  return 0
fi

case "${1:-start}" in
  start) [[ $# -gt 0 ]] && shift; cmd_start "$@" ;;
  frontend) shift; cmd_frontend "$@" ;;
  backend) shift; cmd_backend "$@" ;;
  daemon) shift; cmd_daemon "$@" ;;
  stop) shift; cmd_stop "$@" ;;
  vm-image) shift; cmd_vm_image "$@" ;;
  help|-h|--help) sed -n '2,21p' "$0" ;;
  --*) cmd_start "$@" ;;
  *) _die start "Unknown command: $1 (try: help)" ;;
esac
