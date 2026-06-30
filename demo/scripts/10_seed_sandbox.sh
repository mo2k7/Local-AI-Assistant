#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"

rm -rf "${DEMO_SANDBOX}"
mkdir -p "${DEMO_SANDBOX}/Downloads" "${DEMO_SANDBOX}/Reports" \
         "${DEMO_SANDBOX}/.audit" "${DEMO_SANDBOX}/.memory"

# Messy Downloads (extensions drive the "organize by type" plan)
cd "${DEMO_SANDBOX}/Downloads"
for f in invoice_jan.pdf receipt_feb.pdf contract.pdf \
         vacation_01.jpg vacation_02.jpg headshot.png diagram.png \
         budget.csv metrics.csv \
         meeting.txt todo.txt; do
  printf "demo sample content for %s\n" "$f" > "$f"
done

# A real PDF with extractable text for read_document (reuse the repo's report)
cp "${PROJECT_ROOT}/scripts/architecture_report.pdf" "${DEMO_SANDBOX}/Reports/Q2_Report.pdf"

# A markdown notes file (text-mode read_document fallback)
cat > "${DEMO_SANDBOX}/notes.md" <<'EOF'
# Q2 Notes
- Revenue up 18% QoQ
- Hiring 3 engineers
- Ship the macOS agent GA
EOF

echo "Seeded ${DEMO_SANDBOX}:"; find "${DEMO_SANDBOX}" -type f | sed "s#${DEMO_SANDBOX}/##"
