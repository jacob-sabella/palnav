#!/usr/bin/env bash
# Render the package / Workshop thumbnail from docs/thumbnail.svg (needs rsvg-convert).
set -euo pipefail
cd "$(dirname "$0")/.."
rsvg-convert -w 512 -h 512 docs/thumbnail.svg -o PalNav/thumbnail.png
echo "wrote PalNav/thumbnail.png ($(stat -c %s PalNav/thumbnail.png) bytes)"
