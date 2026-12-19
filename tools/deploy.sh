#!/bin/sh
# Copy the PalNav package where Palworld's mod loader finds it.
#
#   tools/deploy.sh          stage into the Workshop content folder; the game
#                            installs it at the next launch (Mod Management)
#   tools/deploy.sh --live   also overwrite the already-installed copy, for a
#                            UE4SS hot reload while the game is running
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
steam=${STEAM_DIR:-$HOME/.local/share/Steam}
ws="$steam/steamapps/workshop/content/1623730"
game="$steam/steamapps/common/Palworld"

[ -d "$game" ] || { echo "Palworld not found at $game (set STEAM_DIR)"; exit 1; }
mkdir -p "$ws/PalNav"
rm -rf "$ws/PalNav/Scripts" "$ws/PalNav/icons"
cp -r "$here/PalNav/." "$ws/PalNav/"
echo "staged: $ws/PalNav"

if [ "$1" = "--live" ]; then
    live="$game/Mods/NativeMods/UE4SS/Mods/PalNav"
    if [ -d "$live" ]; then
        cp -r "$here/PalNav/Scripts" "$here/PalNav/icons" "$live/"
        echo "live copy updated: $live"
    else
        echo "no installed copy yet; launch the game once with PalNav enabled"
    fi
fi
