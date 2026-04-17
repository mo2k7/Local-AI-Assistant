#!/bin/bash
#
# verify_debug_symbols.sh — Wave 3b Agent L
#
# Xcode post-build script that asserts the Release binary does NOT
# contain any `SiriSimulator*`, `FixtureRecorder`, or `FixturePlayer`
# symbols.  Any leak means the DEBUG guards in
# `ui/AIAgentUI/Debug/*.swift` failed to protect the simulator code
# from the Release build.
#
# Usage
# -----
#   - Add as a "Run Script" build phase on the Release scheme, AFTER
#     the "Compile Sources" phase.
#   - Script fails the build (exit 1) if violations are detected.
#
# Skips for non-Release configurations and when the binary hasn't
# been built yet.
#
# See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §9.9.

set -euo pipefail

CONFIGURATION="${CONFIGURATION:-Release}"

if [ "$CONFIGURATION" != "Release" ]; then
    echo "verify_debug_symbols: skipping (CONFIGURATION=$CONFIGURATION)"
    exit 0
fi

# Resolve binary path.  TARGET_BUILD_DIR + EXECUTABLE_PATH are set by
# Xcode; default to a local path so the script is usable ad-hoc.
BINARY="${TARGET_BUILD_DIR:-.}/${EXECUTABLE_PATH:-AIAgentUI.app/AIAgentUI}"

if [ ! -f "$BINARY" ]; then
    echo "verify_debug_symbols: binary not found at '$BINARY' (skipping)"
    exit 0
fi

# Use nm to dump defined symbols; filter for the DEBUG-only names the
# simulator contributes.  We grep case-insensitively because Swift
# symbol mangling prefixes types with capital letters but keeps the
# type name intact.
BAD_SYMBOLS="$(nm -U "$BINARY" 2>/dev/null \
    | grep -iE "SiriSimulator|FixtureRecorder|FixturePlayer|SimulatedClock" || true)"

if [ -n "$BAD_SYMBOLS" ]; then
    echo "ERROR: Release binary contains DEBUG-only symbols:"
    echo "$BAD_SYMBOLS"
    exit 1
fi

echo "verify_debug_symbols: OK — no SiriSimulator symbols in Release binary."
