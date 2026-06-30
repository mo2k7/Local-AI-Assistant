#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
# Pick a usable font (SF / Helvetica / Arial fallbacks).
FONT=""
for f in /System/Library/Fonts/SFNS.ttf \
         /System/Library/Fonts/Helvetica.ttc \
         /System/Library/Fonts/Supplemental/Arial.ttf; do
  [[ -f "$f" ]] && { FONT="$f"; break; }
done
[[ -n "$FONT" ]] || { echo "no usable font found"; exit 1; }
echo "using font: ${FONT}"

# Title card (3s)
"${FFMPEG}" -y -loglevel error -f lavfi -i "color=c=0x0B0B10:s=1920x1080:d=3" \
  -vf "drawtext=fontfile=${FONT}:text='Local AI Assistant':fontcolor=white:fontsize=84:x=(w-tw)/2:y=380,\
drawtext=fontfile=${FONT}:text='A privacy-first, native macOS automation agent':fontcolor=0x9AA0B5:fontsize=38:x=(w-tw)/2:y=500,\
drawtext=fontfile=${FONT}:text='SwiftUI · Python · Gemini':fontcolor=0x6B7187:fontsize=30:x=(w-tw)/2:y=580" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${RAW_DIR}/title.mp4"

# Outro card (5s)
"${FFMPEG}" -y -loglevel error -f lavfi -i "color=c=0x0B0B10:s=1920x1080:d=5" \
  -vf "drawtext=fontfile=${FONT}:text='Hexagonal architecture · 12 sandboxed tools · 53 test suites':fontcolor=white:fontsize=40:x=(w-tw)/2:y=440,\
drawtext=fontfile=${FONT}:text='github.com/mo2k7/Local-AI-Assistant':fontcolor=0x7FB0FF:fontsize=44:x=(w-tw)/2:y=540" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${RAW_DIR}/outro.mp4"

echo "cards written"
