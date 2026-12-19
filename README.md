# PalNav

A client-side minimap for Palworld 1.x. It's a UE4SS Lua mod packaged for the
game's official mod loader.

It shows you, your view cone, your custom map markers, guild markers, tracked
quests, death chests, supply drops, treasure maps, other players, your pals,
wild pals, alphas, rare pals, bases, fast travel points, field bosses,
dungeons, boss towers and enemy camps. Map-wide markers come from the game's
own world-map data, so they show at any distance, not only nearby. The
map is round or square, rotates with the camera or stays north-up, and you can
zoom from 30 m to 2 km.

## Install

1. In Steam, subscribe to **UE4SS Experimental (Palworld)**
   (Workshop item 3625223587). PalNav depends on it.
2. Optional: subscribe to **Native Mod Options** to get a PalNav tab under
   Options > Mod Options.
3. Run `tools/deploy.sh`. It stages the package in the Workshop content folder,
   in a 10-digit numeric folder (from `tools/local_id`), because the game only
   accepts numeric, Workshop-style folder names.
4. Launch Palworld, open **Options > Mod Management**, enable UE4SS and PalNav,
   then save and restart.

## Controls

| Key | Does |
|---|---|
| F6 | show or hide |
| F7 | edit mode: drag the map, drag the grip to resize, Page Up/Down to zoom; F7 again saves |
| F8 | rotate with camera / north up |
| F9 | round / square |
| Page Up / Page Down | zoom |
| F10 | reload the settings file |
| F11 | settings panel |

When you let go of the map, it snaps to the nearest screen corner, so it stays
in place at any resolution.

## Settings

Press **F11** for the settings panel. It has map size, zoom, icon size,
opacity, shape and rotation, plus one row per marker type with show, range,
keep-on-rim and distance-label controls. Changes apply immediately and are
saved when you close it.

Every setting is in `<Palworld>/Mods/PalNav.settings.lua`, which is created on
first run. That includes sizes, colours and update rates.

The `markers` section has one line per marker type:

- `show`: draw it at all.
- `range`: how far from you, in metres, it is shown (0 means any distance).
- `pin`: when it's in range but past the edge of the map, keep it on the rim
  pointing the way.
- `label`: put the distance next to it when it's pinned.
- `size` and `color`.

Custom markers, guild markers, tracked quests and other players are shown at
any distance by default, pinned to the rim with their distance.

Edit the file while the game runs and press F10. The file lives
outside the mod folder, so updating the mod keeps it. If Native Mod Options is
installed, the common settings also appear in the game's own options screen.

## Development

```
python3 tools/make_icons.py PalNav/icons   # regenerate the art
tools/test.sh                              # run under a fake UE4SS (lua5.4)
tools/deploy.sh --live                     # update the installed copy, then Ctrl+R in game
```

`Info.json` ships with `DebugMode: true`, so the game reinstalls the package on
every launch. Set it to `false` and bump `Version` for a release.

UE4SS writes PalNav's log lines, prefixed `[PalNav]`, to `UE4SS.log` in
`<Palworld>/Mods/NativeMods/UE4SS/`.

## Credits

- World map bounds, the strip technique for the round mask, and the threading
  rules come from [PalMiniMap](https://github.com/jeankassio/PalMiniMap) (MIT).
- The idea of hooking possession comes from
  [SupraTools](https://github.com/joric/SupraTools) (MIT).
- `mod_options_client.lua` and `json.lua` are bundled unmodified from
  [Native Mod Options](https://github.com/tlechien/Palworld-Undepresso-NativeModOptions)
  (MIT); see `THIRD_PARTY_NativeModOptions_LICENSE`.
