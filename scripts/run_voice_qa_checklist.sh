#!/usr/bin/env bash
# Manual voice QA checklist for the iOS Siri integration — spec §11.6.
# Run on a physical iOS 26 device before each release.
#
# Writes a timestamped markdown report to artifacts/voice-qa/ documenting
# pass/fail per test + freeform notes.  The report is the audit record for
# exit criteria E1, E2, E4, E6, E9, E10 (spec §B).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPORT_DIR="${REPORT_DIR:-$REPO_ROOT/artifacts/voice-qa}"
mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/$(date -u +'%Y%m%dT%H%M%SZ').md"

cat > "$REPORT" <<HEADER
# Siri Voice QA Checklist

**Date:** $(date -u +'%Y-%m-%d %H:%M UTC')
**Operator:** ${USER:-unknown}
**Device:** (fill in manually)
**Build:** (fill in manually)

HEADER

declare -a TESTS=(
"V1|Hey Siri, find my resume|Routes via .files.search without explicit 'AI Agent' prefix (Apple Intelligence semantic routing)"
"V2|Hey Siri, search with AI Agent for my tax receipts|Donated phrase routes to AskAgentIntent"
"V3|Hey Siri, have AI Agent write a note about my weekend plans|Routes to CreateNoteIntent via .notes.create schema"
"V4|Hey Siri, ask AI Agent to find my resume and summarize it|Apple Intelligence overrides the reserved verb 'ask' and routes correctly"
"V5|Hey Siri, browse with AI Agent for iOS 26 release notes|Routes to WebSearchIntent via .browser.search schema"
"V6|Fire a query that takes 15s (use Debug Simulator)|Dynamic Island shows progress during escalation; notification fires on completion"
"V7|Fire a delete query through voice (e.g. 'delete duplicate photos')|Attestation card renders with action-verb button ('Delete N files') + LLM-authored reason"
"V8|Say 'stop' during a long-running query|.userCancelled propagates to engine within 500ms; snippet transitions to 'Stopped.'"
"V9|Revoke a folder grant while a query is running|Query errors cleanly; no crash; snippet shows graceful error banner"
"V10|Fresh install; complete onboarding with Documents pre-granted; first Siri query|No permission prompt appears (80%+ of representative queries should hit pre-granted folders)"
"V11|Say 'continue' after a previous session was suspended|Conversational resume works; LLM picks up context from prior history"
"V12|Cold-start timing after device reboot (first Siri invocation)|Extension reaches .routed event <1s (measure via Xcode Instruments → Time Profiler)"
)

pass_count=0
fail_count=0
skip_count=0

for entry in "${TESTS[@]}"; do
    IFS='|' read -r id phrase criterion <<< "$entry"
    echo ""
    echo "============================================================"
    echo "Test $id"
    echo "  Phrase: $phrase"
    echo "  Pass criterion: $criterion"
    echo "============================================================"
    echo -n "Press Enter when you've finished testing (or type 'skip' then Enter)..."
    read -r sentinel

    if [[ "$sentinel" == "skip" ]]; then
        skip_count=$((skip_count + 1))
        status="⏭  SKIP"
        answer="skip"
    else
        echo -n "Pass (y/n)? [y]: "
        read -r answer
        answer=${answer:-y}
        if [[ "$answer" =~ ^[yY] ]]; then
            pass_count=$((pass_count + 1))
            status="✅ PASS"
        else
            fail_count=$((fail_count + 1))
            status="❌ FAIL"
        fi
    fi

    echo -n "Notes (optional): "
    read -r notes

    {
        echo ""
        echo "## $id — $status"
        echo ""
        echo "**Phrase:** \`$phrase\`"
        echo ""
        echo "**Criterion:** $criterion"
        echo ""
        if [[ -n "$notes" ]]; then
            echo "**Notes:** $notes"
            echo ""
        fi
    } >> "$REPORT"
done

echo ""
echo "============================================================"
echo "Summary:  $pass_count passed, $fail_count failed, $skip_count skipped"
echo "Report:   $REPORT"
echo "============================================================"

{
    echo ""
    echo "## Summary"
    echo ""
    echo "- ✅ Passed: $pass_count"
    echo "- ❌ Failed: $fail_count"
    echo "- ⏭  Skipped: $skip_count"
} >> "$REPORT"

if [[ $fail_count -gt 0 ]]; then
    exit 1
fi
