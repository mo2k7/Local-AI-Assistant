#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
D="${DEMO_ROOT}/scripts"
"${D}/00_preflight.sh"
"${D}/10_seed_sandbox.sh"
"${D}/05_launch_app.sh"
"${D}/20_cards.sh"
for b in beat_1_open beat_2_plan beat_3_memory beat_4_security beat_5_browse beat_6_teacher; do
  echo "[demo] recording ${b}…"
  "${D}/${b}.sh"
done
"${D}/30_assemble.sh"
echo "[demo] DONE → ${OUT_DIR}/demo.mp4"
