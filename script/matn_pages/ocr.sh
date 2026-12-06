#!/bin/sh
# OCRs every page of a PDF with tesseract (Arabic, 300 dpi greyscale).
#
# usage: ocr.sh <file.pdf> <outdir>   -> <outdir>/p<N>.txt per page (existing pages are kept)
set -eu
mkdir -p "$2"
pages=$(pdfinfo "$1" | awk '/^Pages/{print $2}')
seq 1 "$pages" | xargs -P "${JOBS:-4}" -I{} sh -c '[ -s "$2/p$1.txt" ] || { pdftoppm -f $1 -l $1 -r 300 -gray -png -singlefile "$0" "$2/p$1" && OMP_THREAD_LIMIT=1 tesseract "$2/p$1.png" "$2/p$1" -l ara --psm 6 >/dev/null 2>&1; rm -f "$2/p$1.png"; }' "$1" {} "$2"
