#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
FONT=""
for f in /System/Library/Fonts/SFNS.ttf /System/Library/Fonts/Helvetica.ttc \
         /System/Library/Fonts/Supplemental/Arial.ttf; do
  [[ -f "$f" ]] && { FONT="$f"; break; }
done
WORK="${RAW_DIR}/_clips"; rm -rf "${WORK}"; mkdir -p "${WORK}"; : > "${RAW_DIR}/_concat.txt"

NORM="scale=1920:1080:force_original_aspect_ratio=decrease,pad=1920:1080:(ow-iw)/2:(oh-ih)/2,setsar=1"

# beat key -> source file : trim-in : trim-out (seconds). Tune after viewing raw clips.
BEATS=(
  "open:beat_open.mov:1.0:9.0"
  "plan:beat_plan.mov:1.0:22.0"
  "memory:beat_memory.mov:1.0:16.0"
  "security:beat_security.mov:1.0:14.0"
  "browse:beat_browse.mov:1.0:9.0"
  "teacher:beat_teacher.mov:1.0:4.5"
)

caption_filters() {   # comma-joined drawtext filters for a beat, times relative to trim-in
  local beat="$1"
  awk -F'\t' -v b="$beat" -v font="$FONT" 'NR>1 && $1==b {
    txt=$4; gsub(/:/,"\\:",txt); gsub(/'\''/,"",txt);
    printf "%sdrawtext=fontfile=%s:text='\''%s'\'':fontcolor=white:fontsize=40:box=1:boxcolor=0x000000AA:boxborderw=18:x=(w-tw)/2:y=h-150:enable='\''between(t,%s,%s)'\''", (seen?",":""), font, txt, $2, $3; seen=1
  }' "${DEMO_ROOT}/captions.tsv"
}

add_clip() { echo "file '$1'" >> "${RAW_DIR}/_concat.txt"; }

# Title (no captions)
"${FFMPEG}" -y -loglevel error -i "${RAW_DIR}/title.mp4" -vf "${NORM}" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${WORK}/00_title.mp4"
add_clip "${WORK}/00_title.mp4"

i=1
for entry in "${BEATS[@]}"; do
  IFS=':' read -r key file tin tout <<< "${entry}"
  caps="$(caption_filters "${key}")"
  vf="${NORM}${caps:+,${caps}}"
  out="$(printf '%s/%02d_%s.mp4' "${WORK}" "${i}" "${key}")"
  "${FFMPEG}" -y -loglevel error -ss "${tin}" -to "${tout}" -i "${RAW_DIR}/${file}" \
    -vf "${vf}" -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" -an "${out}"
  add_clip "${out}"
  i=$((i+1))
done

# Outro (no captions)
"${FFMPEG}" -y -loglevel error -i "${RAW_DIR}/outro.mp4" -vf "${NORM}" \
  -c:v libx264 -crf 20 -pix_fmt yuv420p -r "${FPS}" "${WORK}/99_outro.mp4"
add_clip "${WORK}/99_outro.mp4"

# Concatenate + final encode
"${FFMPEG}" -y -loglevel error -f concat -safe 0 -i "${RAW_DIR}/_concat.txt" \
  -c:v libx264 -crf 21 -preset medium -pix_fmt yuv420p -movflags +faststart "${OUT_DIR}/demo.mp4"
echo "wrote ${OUT_DIR}/demo.mp4"
