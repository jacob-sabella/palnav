#!/usr/bin/env bash
# Publish PalNav to the Steam Workshop with steamcmd (Linux native).
# The page text comes from tools/workshop-description.txt (Steam BBCode).
#
#   STEAM_USER=<account> ./tools/workshop.sh "change note"
#
# Log in once first so steamcmd caches your credentials (Steam Guard):
#   ~/.local/share/steamcmd/steamcmd.sh +login <account> +quit
#
# The first run creates the Workshop item (hidden) and saves its id in
# tools/workshop-id; later runs update that item. Bump Version in
# PalNav/Info.json before an update, or players won't get it.
set -euo pipefail
cd "$(dirname "$0")/.."

STEAMCMD=${STEAMCMD:-$HOME/.local/share/steamcmd/steamcmd.sh}
: "${STEAM_USER:?set STEAM_USER to your Steam account name}"
NOTE=${1:-}
APPID=1623730
IDFILE=tools/workshop-id
ID=$(cat "$IDFILE" 2>/dev/null || echo 0)
VERSION=$(python3 -c 'import json;print(json.load(open("PalNav/Info.json"))["Version"])')

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/palnav-ws.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/content"
cp -r PalNav/Info.json PalNav/Scripts PalNav/icons PalNav/thumbnail.png "$STAGE/content/"
find "$STAGE/content" \( -name '*.bak' -o -name 'luac.out' -o -name '*.settings.lua' \) -delete

# a new item starts private (0 public, 1 friends, 2 private, 3 unlisted).
# Visibility is only sent on creation, so what you set later on the
# Workshop page sticks.
VIS_LINE=""
[ "$ID" = 0 ] && VIS_LINE='"visibility" "2"'

esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cat > "$STAGE/item.vdf" <<EOF
"workshopitem"
{
  "appid" "$APPID"
  "publishedfileid" "$ID"
  "contentfolder" "$STAGE/content"
  "previewfile" "$STAGE/content/thumbnail.png"
  $VIS_LINE
  "description" "$(esc "$(cat tools/workshop-description.txt)")"
  "changenote" "$(esc "${NOTE:-PalNav $VERSION}")"
}
EOF
[ "$ID" = 0 ] && sed -i '/"publishedfileid"/a\  "title" "PalNav Minimap"' "$STAGE/item.vdf"

echo "uploading PalNav $VERSION (item ${ID/#0/new})"
OUT="$STAGE/out.log"
"$STEAMCMD" +login "$STEAM_USER" +workshop_build_item "$STAGE/item.vdf" +quit | tee "$OUT"

NEW=$(grep -oE 'PublishFileID [0-9]+' "$OUT" | tail -1 | awk '{print $2}' || true)
if [ "$ID" = 0 ] && [ -n "$NEW" ] && [ "$NEW" != 0 ]; then
    echo "$NEW" > "$IDFILE"
    echo "created item $NEW (saved in $IDFILE; commit it)"
fi
grep -q 'Success' "$OUT" || { echo "upload did not report success" >&2; exit 1; }
echo "https://steamcommunity.com/sharedfiles/filedetails/?id=$(cat "$IDFILE")"
