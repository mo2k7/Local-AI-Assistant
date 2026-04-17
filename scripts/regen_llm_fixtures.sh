#!/usr/bin/env bash
# Regenerate LLM-response fixtures in tests/fixtures/siri/ by driving the
# Debug Siri Simulator's FixtureRecorder against a live Gemini session.
#
# Manual + rate-limited + review-before-merge process (spec §11.10).  The
# fixtures are reference shapes; regeneration diffs should be reviewed to
# confirm that intent is preserved across Gemini model changes.
#
# STATUS: stub.  The simulator + engine must be Xcode-wired (Wave 5,
# docs/superpowers/wave5-xcode-wiring/README.md) before this script can
# actually drive the app.  Until then, fixtures under tests/fixtures/siri/
# are hand-authored per the spec's §9.5 canonical list.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES_DIR="$REPO_ROOT/tests/fixtures/siri"

echo "LLM-fixture regeneration"
echo "========================"
echo ""
echo "This will re-run each canonical scenario against a live Gemini"
echo "session and overwrite the corresponding JSON in:"
echo "  $FIXTURES_DIR"
echo ""
echo "Requires:"
echo "  * AIAGENT_GEMINI_API_KEY exported"
echo "  * Xcode build of AIAgentUI with the Debug Siri Simulator target"
echo "    wired in (see docs/superpowers/wave5-xcode-wiring/README.md)"
echo ""
echo "Scenarios that would be regenerated:"
for fx in "$FIXTURES_DIR"/*.json; do
    [[ -f "$fx" ]] || continue
    name=$(basename "$fx" .json)
    echo "  - $name"
done
echo ""
read -r -p "This is currently a stub.  Continue anyway? [y/N]: " confirm
if [[ ! "$confirm" =~ ^[yY] ]]; then
    echo "Aborted."
    exit 0
fi

cat <<'STUB'

[STUB]  The real implementation would:

  1. Launch the AIAgentUI app with UI_TEST=1 + DEBUG_SIMULATOR=1.
  2. For each scenario name from §9.5, drive the simulator to
     select the scenario, fire, and wait for the engine to complete.
  3. Pull the recorded SiriFixture JSON from the simulator's
     FixtureRecorder output location.
  4. Write it to tests/fixtures/siri/<name>.json, respecting the
     existing shape and ordering.
  5. Prompt the human to `git diff` and approve before commit.

Wire this up as part of Wave 5 Xcode integration.  Until then, fixtures
are authored by hand and round-trip-tested by FixtureFormatTests +
FixturePlayerTests.
STUB

exit 0
