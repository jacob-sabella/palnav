#!/bin/sh
# Copy the PalNav package where Palworld's mod loader finds it.
#
#   tools/deploy.sh          stage into the Workshop content folder; the game
#                            installs it at the next launch (Mod Management)
#   tools/deploy.sh --live   also overwrite the already-installed copy, for a
#                            UE4SS hot reload while the game is running
#
# The game identifies Workshop content by numeric folder name, so a local,
# unpublished mod has to live in a 10-digit numeric folder, as Pocketpair's
# own uploader does for local mods (Shift + Create New Mod). The ID is fixed
# in tools/local_id so redeploys replace the same folder.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
steam=${STEAM_DIR:-$HOME/.local/share/Steam}
ws="$steam/steamapps/workshop/content/1623730"
game="$steam/steamapps/common/Palworld"
id=$(cat "$here/tools/local_id")

[ -d "$game" ] || { echo "Palworld not found at $game (set STEAM_DIR)"; exit 1; }
case "$id" in [1-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) echo "bad local_id"; exit 1;; esac

rm -rf "$ws/PalNav"   # the old, non-numeric staging folder
rm -rf "$ws/$id"
mkdir -p "$ws/$id"
cp -r "$here/PalNav/." "$ws/$id/"
echo "staged: $ws/$id"

if [ "$1" = "--live" ]; then
    live="$game/Mods/NativeMods/UE4SS/Mods/PalNav"
    if [ -d "$live" ]; then
        # replace, so art and scripts removed here do not linger there
        rm -rf "$live/icons"
        cp -r "$here/PalNav/Scripts" "$here/PalNav/icons" "$live/"
        echo "live copy updated: $live"
    else
        echo "no installed copy yet; launch the game once with PalNav enabled"
    fi
fi
