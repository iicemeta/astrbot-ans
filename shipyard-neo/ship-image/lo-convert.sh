#!/bin/sh
# Convert an office document to PDF using an isolated LibreOffice profile.
#
# Why this wrapper exists:
#   libreoffice refuses to start a second instance against the same user
#   profile ("soffice is already running"). Two concurrent conversions then
#   produce zero output and exit 0, which is a silent failure. Every call here
#   gets its own throwaway profile under $TMPDIR, so concurrent calls are safe.
#
# Usage:
#   lo-convert report.docx                 # -> ./report.pdf
#   lo-convert report.docx /out            # -> /out/report.pdf
#   lo-convert deck.pptx /out && pdftoppm -r 144 -png /out/deck.pdf /out/deck
#
# Exit code is non-zero when no PDF shows up, even if soffice exits 0.
set -eu

if [ $# -lt 1 ]; then
    echo "usage: lo-convert <input> [output-dir]" >&2
    exit 64
fi

in=$1
out=${2:-$(dirname "$in")}
mkdir -p "$out"

profile=$(mktemp -d "${TMPDIR:-/tmp}/lo-profile.XXXXXX")
trap 'rm -rf "$profile"' EXIT INT TERM

soffice --headless --norestore --invisible \
    -env:UserInstallation="file://$profile" \
    --convert-to pdf --outdir "$out" "$in"

base=$(basename "$in")
pdf="$out/${base%.*}.pdf"
if [ ! -s "$pdf" ]; then
    echo "lo-convert: no PDF produced for '$in' (wanted $pdf)" >&2
    exit 1
fi
