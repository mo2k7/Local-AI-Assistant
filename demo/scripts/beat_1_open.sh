#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
source "${DEMO_ROOT}/scripts/lib_record.sh"
source "${DEMO_ROOT}/scripts/lib_drive.sh"

record_start "${RAW_DIR}/beat_open.mov" 14
summon_panel
type_text "Find the PDFs in my Reports folder and summarize Q2_Report.pdf"
press_return
beat_pause 11          # let search_files + read_document(pdf) stream
record_stop
echo "wrote ${RAW_DIR}/beat_open.mov"
