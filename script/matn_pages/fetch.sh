#!/bin/sh
# Downloads one text's matn PDF and the first 4 minutes of each of its lessons
# (16 kHz mono WAV), from the TSV printed by sources.rb. Never fetches transcripts.
#
# usage: fetch.sh <sources.tsv> <text_key> <workdir>
#   -> <workdir>/matn.pdf, <workdir>/audio/<n>.wav, <workdir>/lessons.tsv (n, lesson_id, title)
set -eu
tsv=$1 key=$2 dir=$3
mkdir -p "$dir/audio"
tab=$(printf '\t')
awk -F"$tab" -v k="$key" '$1=="L" && $2==k {print $3 FS $4 FS $6}' "$tsv" > "$dir/lessons.tsv"
pdf=$(awk -F"$tab" -v k="$key" '$1=="M" && $2==k {print $4}' "$tsv")
[ -s "$dir/matn.pdf" ] || curl -fsSL -o "$dir/matn.pdf" "$pdf"
awk -F"$tab" -v k="$key" '$1=="L" && $2==k {print $3 FS $5}' "$tsv" |
  while IFS="$tab" read -r n url; do
    [ -n "$url" ] || { echo "lesson $n has no audio" >&2; continue; }
    [ -s "$dir/audio/$n.wav" ] || ffmpeg -nostdin -loglevel error -y -t 240 -i "$url" -ac 1 -ar 16000 "$dir/audio/$n.wav"
  done
