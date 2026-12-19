#!/bin/sh
# Copy the package into a fake game tree and run the harness under Lua 5.4.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
root=$(mktemp -d "${TMPDIR:-/tmp}/palnav-test.XXXXXX")
dest="$root/Mods/NativeMods/UE4SS/Mods/PalNav"
mkdir -p "$dest"
cp -r "$here/PalNav/Scripts" "$here/PalNav/icons" "$dest/"
cd "$root/Pal/Binaries/Win64" 2>/dev/null || { mkdir -p "$root/Pal/Binaries/Win64"; cd "$root/Pal/Binaries/Win64"; }
lua5.4 "$here/tools/harness.lua" "$dest/Scripts"
echo "settings file written:"; head -5 "$root/Mods/PalNav.settings.lua"
rm -rf "$root"
