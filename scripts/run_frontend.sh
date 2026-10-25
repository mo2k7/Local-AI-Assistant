#!/usr/bin/env bash
# run_frontend.sh — Build and run the Swift frontend application.
#
# Improvements:
# - Build exit-code verification before launch
# - Process-group launch for clean tree teardown
# - Validates the built binary exists before exec
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

RUN_ID=""
BACKGROUND=0
PID_FILE=""
SKIP_BUILD=0
# App-managed: the app starts, restarts and stops its own backend (picks a
# free port, generates the IPC token, passes the Settings API key). Used by
# start_latest_app.sh by default.
APP_MANAGED=0
# Build and assemble + sign + verify the .app, then exit without launching it
# (used to check packaging without opening the app).
ASSEMBLE_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --run-id)
      RUN_ID="${2:-}"
      shift 2
      ;;
    --background)
      BACKGROUND=1
      shift
      ;;
    --pid-file)
      PID_FILE="${2:-}"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --app-managed)
      APP_MANAGED=1
      shift
      ;;
    --assemble-only)
      ASSEMBLE_ONLY=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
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

if [[ -z "${PID_FILE}" ]]; then
  PID_FILE="${AI_AGENT_RUN_DIR}/frontend.pid"
fi

LOG_FILE="${AI_AGENT_RUN_DIR}/frontend.log"
mkdir -p "${AI_AGENT_RUN_DIR}"

if [[ "${APP_MANAGED}" -eq 1 ]]; then
  echo "frontend_backend=app-managed"
else
  echo "frontend_backend_url=${AI_AGENT_BACKEND_URL}"
fi
echo "frontend_log=${LOG_FILE}"

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
  echo "[frontend] Building Swift frontend…"
  if ! (
    cd "${PROJECT_ROOT}"
    swift build --package-path ui -c debug --scratch-path "${AI_AGENT_SWIFT_BUILD_DIR}"
  ) >>"${LOG_FILE}" 2>&1; then
    echo "[frontend] FATAL: Swift build failed. See ${LOG_FILE}" >&2
    exit 1
  fi
  echo "[frontend] Build succeeded"
fi

# Build products directory, asked from SwiftPM itself: toolchains lay it out
# differently (.build/debug vs .build/out/Products/Debug), so never hard-code it.
PRODUCTS_DIR="$(cd "${PROJECT_ROOT}" && swift build --package-path ui -c debug \
  --scratch-path "${AI_AGENT_SWIFT_BUILD_DIR}" --show-bin-path 2>/dev/null || true)"
if [[ -z "${PRODUCTS_DIR}" ]] || [[ ! -d "${PRODUCTS_DIR}" ]]; then
  PRODUCTS_DIR="${AI_AGENT_SWIFT_BUILD_DIR}/debug"
fi

# Verify the binary actually exists before trying to run
BINARY_PATH="${PRODUCTS_DIR}/AIAgentApp"
if [[ ! -x "${BINARY_PATH}" ]]; then
  echo "[frontend] FATAL: built binary not found at ${BINARY_PATH}" >&2
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────
# Launch as a real .app bundle via LaunchServices (open) — NOT `swift run`.
#
# A bare `swift run` executable is not registered with LaunchServices
# (RespPID=NULL), so macOS cannot attribute Screen Recording / Accessibility
# TCC grants to it: capture is denied with -3801 even when the grant exists and
# the signature matches. Wrapping the signed binary in a .app launched via
# `open` makes it a first-class app that is responsible for itself, so the grant
# applies. (Verified empirically: bare binary = DENIED, .app + open = AUTHORIZED
# with the identical binary, signature, and stored grant.)
#
# `open` does NOT inherit the shell environment, so the app's required env is
# forwarded explicitly with `--env`.
# ──────────────────────────────────────────────────────────────────────────
SIGN_BUNDLE_ID="${AI_AGENT_SIGN_BUNDLE_ID:-com.aiagent.AIAgentApp}"
# The bundle is assembled in a local cache dir (never in a synced folder, whose
# extended attributes make codesign fail). The bundle id — what TCC grants key on —
# stays identical across rebuilds.
# AI_AGENT_APP_BUNDLE overrides the location (e.g. to assemble a test copy without
# touching the app that is running).
# Each checkout owns its bundle; rebuilding one must not replace a running
# app's executable or resources from another checkout.
APP_BUNDLE="${AI_AGENT_APP_BUNDLE:-${AI_AGENT_CHECKOUT_CACHE_ROOT}/AIAgent.app}"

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

# Assemble the bundle fresh from the just-built binary.
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/AIAgentApp"
# SwiftPM resource bundles (e.g. AIAgentUI_AIAgentApp.bundle with the shell's
# secrets.json and the asset catalog) belong in Contents/Resources: that is the
# first place the generated `Bundle.module` accessor looks for an app. Current
# toolchains generate an accessor with NO fallback to the build directory, so a
# bundle anywhere else makes the app trap on first use (the shell's redactor).
for _res in "${PRODUCTS_DIR}"/*.bundle; do
  [[ -e "${_res}" ]] && cp -R "${_res}" "${APP_BUNDLE}/Contents/Resources/"
done

# Info.plist comes from the app's real Info.plist (ui/AIAgentUI/App/Info.plist),
# the same file the Xcode build uses, so the two can't drift. Only the Xcode
# build variables are filled in here.
SRC_PLIST="${PROJECT_ROOT}/ui/AIAgentUI/App/Info.plist"
APP_PLIST="${APP_BUNDLE}/Contents/Info.plist"
MIN_MACOS="$(sed -n 's/.*\.macOS(\.v\([0-9][0-9]*\)).*/\1/p' "${PROJECT_ROOT}/ui/Package.swift" | head -1)"
MIN_MACOS="${MIN_MACOS:-14}.0"
cp "${SRC_PLIST}" "${APP_PLIST}"
plutil -convert xml1 "${APP_PLIST}"
plutil -replace CFBundleExecutable -string "AIAgentApp" "${APP_PLIST}"
plutil -replace CFBundleIdentifier -string "${SIGN_BUNDLE_ID}" "${APP_PLIST}"
plutil -replace CFBundleName -string "AI Agent" "${APP_PLIST}"
plutil -replace CFBundlePackageType -string "APPL" "${APP_PLIST}"
plutil -replace CFBundleDevelopmentRegion -string "en" "${APP_PLIST}"
plutil -replace LSMinimumSystemVersion -string "${MIN_MACOS}" "${APP_PLIST}"
# Keys left empty in the source (no storyboard, icon via asset name) are dropped.
for _key in NSMainStoryboardFile CFBundleIconFile; do
  if [[ "$(plutil -extract "${_key}" raw -o - "${APP_PLIST}" 2>/dev/null)" == "" ]]; then
    plutil -remove "${_key}" "${APP_PLIST}" 2>/dev/null || true
  fi
done
if plutil -convert json -o - "${APP_PLIST}" | grep -q '\$('; then
  echo "[frontend] ✗ Info.plist still has an unfilled \$(…) build variable:" >&2
  plutil -convert json -o - "${APP_PLIST}" >&2
  exit 1
fi
# A missing privacy usage string is fatal at runtime: macOS SIGABRTs the app
# (__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__) the first time it touches that
# resource — e.g. the microphone when push-to-talk starts. They come straight from
# the source plist now; this guards against it ever losing one.
for _key in NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription NSAppleEventsUsageDescription; do
  if ! plutil -extract "${_key}" raw -o - "${APP_PLIST}" >/dev/null 2>&1; then
    echo "[frontend] ✗ ${_key} missing from the app bundle — the app would crash when it uses that resource." >&2
    exit 1
  fi
done

# Older SwiftPM ships resource bundles FLAT with no Info.plist, which codesign
# rejects ("bundle format unrecognized"). Give each one a minimal Info.plist so
# it becomes a signable bundle. Newer SwiftPM already emits Contents/Info.plist;
# a root Info.plist there is "unsealed contents in the bundle root" and breaks
# the signature, so leave those alone.
for _nb in "${APP_BUNDLE}"/Contents/Resources/*.bundle; do
  [[ -d "${_nb}" ]] || continue
  if [[ ! -f "${_nb}/Info.plist" ]] && [[ ! -f "${_nb}/Contents/Info.plist" ]]; then
    _bn="$(basename "${_nb}" .bundle)"
    cat > "${_nb}/Info.plist" <<NBPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${SIGN_BUNDLE_ID}.${_bn}</string>
<key>CFBundlePackageType</key><string>BNDL</string>
</dict></plist>
NBPLIST
  fi
done

# Strip extended attributes / resource forks — codesign refuses to sign anything
# that has them.
xattr -cr "${APP_BUNDLE}" 2>/dev/null || true

# Sign with a stable identity so the TCC grant attaches and persists. Nested
# resource bundles MUST be signed before the outer app (codesign won't recurse
# into them without --deep, and --deep can't handle these flat bundles).
if SIGN_IDENTITY="$(_resolve_sign_identity)"; then
  _sign_ok=1
  for _nb in "${APP_BUNDLE}"/Contents/Resources/*.bundle; do
    [[ -d "${_nb}" ]] || continue
    codesign --force --sign "${SIGN_IDENTITY}" "${_nb}" >>"${LOG_FILE}" 2>&1 || _sign_ok=0
  done
  if codesign --force --identifier "${SIGN_BUNDLE_ID}" --sign "${SIGN_IDENTITY}" \
      "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1 && [[ "${_sign_ok}" -eq 1 ]]; then
    echo "[frontend] Signed app bundle with '${SIGN_IDENTITY}' (id=${SIGN_BUNDLE_ID})"
  else
    echo "[frontend] WARN: app-bundle signing had issues (see ${LOG_FILE}); TCC grants may not apply" >&2
  fi
  # A REVOKED certificate still shows as "valid" in `security find-identity`
  # (that check is offline), but macOS treats anything signed with it as
  # malware and moves the app to the Trash on launch. Detect that and fall
  # back to an ad-hoc signature so the app at least opens.
  if spctl -a -t exec -vv "${APP_BUNDLE}" 2>&1 | grep -q "CERT_REVOKED"; then
    echo "[frontend] ✗ Signing certificate '${SIGN_IDENTITY}' is REVOKED — macOS would block the app as malware." >&2
    echo "[frontend]   Re-signing ad-hoc so it launches (Screen Recording / Accessibility grants will NOT persist)." >&2
    echo "[frontend]   Fix: create a new Apple Development cert (Xcode → Settings → Accounts → Manage" >&2
    echo "[frontend]   Certificates → +), delete the revoked one from Keychain Access, or set AI_AGENT_SIGN_IDENTITY." >&2
    for _nb in "${APP_BUNDLE}"/Contents/Resources/*.bundle; do
      [[ -d "${_nb}" ]] || continue
      codesign --force --sign - "${_nb}" >>"${LOG_FILE}" 2>&1 || true
    done
    codesign --force --identifier "${SIGN_BUNDLE_ID}" --sign - "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1 || true
  fi
else
  echo "[frontend] WARN: no code-signing identity found; TCC grants will not persist across rebuilds" >&2
fi

# Verify the assembled app before launching it, so a packaging mistake fails here
# with a clear message instead of crashing the app on first use.
RES_BUNDLE="${APP_BUNDLE}/Contents/Resources/AIAgentUI_AIAgentApp.bundle"
if [[ ! -d "${RES_BUNDLE}" ]]; then
  echo "[frontend] ✗ ${RES_BUNDLE} is missing — the app would trap the first time it loads a resource." >&2
  echo "[frontend]   Products dir was: ${PRODUCTS_DIR}" >&2
  exit 1
fi
if [[ -z "$(find "${RES_BUNDLE}" -name secrets.json -type f 2>/dev/null | head -1)" ]]; then
  echo "[frontend] ✗ secrets.json is missing from ${RES_BUNDLE} — the shell's redactor can't load its patterns." >&2
  exit 1
fi
if ! codesign --verify --strict "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1; then
  echo "[frontend] WARN: codesign --verify failed for ${APP_BUNDLE} (see ${LOG_FILE}); TCC grants may not apply" >&2
fi
echo "[frontend] App bundle verified (resources in Contents/Resources, Info.plist from the app's source plist)"
if [[ "${ASSEMBLE_ONLY}" -eq 1 ]]; then
  echo "app_bundle=${APP_BUNDLE}"
  exit 0
fi

# Forward the env the app needs (open does not inherit the shell environment).
open_env=(
  --env "AI_AGENT_DISABLE_BOOTSTRAP_REEXEC=1"
  --env "AI_AGENT_BOOTSTRAPPED=1"
)
if [[ "${APP_MANAGED}" -eq 1 ]]; then
  # No backend URL/token: AppState then launches the backend itself, so saving
  # a new API key in Settings restarts it with that key (retryStartup).
  open_env+=( --env "AI_AGENT_PROJECT_ROOT=${PROJECT_ROOT}" )
  # `open` also hands the caller's own environment to the app, and dev_env.sh
  # exports AI_AGENT_BACKEND_URL — which makes AppState try to *connect* to an
  # external backend (with no token) instead of starting its own.
  unset AI_AGENT_BACKEND_URL AI_AGENT_IPC_AUTH_TOKEN
else
  open_env+=(
    --env "AI_AGENT_BACKEND_URL=${AI_AGENT_BACKEND_URL}"
    --env "AI_AGENT_IPC_AUTH_TOKEN=${AI_AGENT_IPC_AUTH_TOKEN:-}"
  )
fi
while IFS='=' read -r _k _v; do
  case "${_k}" in
    AI_AGENT_BACKEND_URL|AI_AGENT_IPC_AUTH_TOKEN|AI_AGENT_DISABLE_BOOTSTRAP_REEXEC|AI_AGENT_BOOTSTRAPPED|AI_AGENT_PROJECT_ROOT) ;;
    AI_AGENT_*) open_env+=( --env "${_k}=${_v}" ) ;;
  esac
done < <(env | grep '^AI_AGENT_' || true)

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

echo "[frontend] Launching ${APP_BUNDLE} via LaunchServices (open)…"
if [[ "${BACKGROUND}" -eq 1 ]]; then
  open -n "${open_env[@]}" "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1
  # `open` returns immediately; resolve the launched PID for the caller.
  FRONTEND_PID=""
  for _ in $(seq 1 40); do
    FRONTEND_PID="$(_find_frontend_pid || true)"
    [[ -n "${FRONTEND_PID}" ]] && break
    sleep 0.25
  done
  if [[ -n "${FRONTEND_PID}" ]]; then
    echo "${FRONTEND_PID}" > "${PID_FILE}"
    echo "frontend_pid=${FRONTEND_PID}"
  else
    echo "[frontend] WARN: could not resolve launched app PID" >&2
  fi
  exit 0
fi

# Foreground: block until the app quits.
open -n -W "${open_env[@]}" "${APP_BUNDLE}" >>"${LOG_FILE}" 2>&1
