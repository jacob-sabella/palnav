# PalNav

A minimap for Palworld 1.x. It's a client-side UE4SS Lua mod, packaged for the game's built-in mod loader.

![PalNav in game](docs/screenshot.png)

Besides you and the way you're facing, it can show the following.

- Your custom map markers and your guild's markers, at any distance
- Tracked quests, death chests, supply drops and treasure maps
- Other players, with their names. When players are bunched up the names shrink to two letters
- Your pals, wild pals, alphas and rare pals
- Bases, fast travel points, field bosses, dungeons, boss towers and enemy camps

Map-wide markers come from the game's own world map data, so they show up however far away they are. Each marker type has its own switch, range and size. Anything that's in range but off the map can sit on the rim with its distance next to it.

The map is round or square, and either turns with the camera or stays north-up. It zooms out to 8 km. Zooming in stops where the world map picture starts to blur, which is a few hundred metres depending on map size. With the live terrain camera on it goes down to 10 m.

This is early. It works in my game, but there will be rough edges. If something breaks, open an issue and attach `UE4SS.log`.

## Install

PalNav runs inside UE4SS Experimental (Palworld), so subscribe to that on the Steam Workshop first (item 3625223587).

1. Download `PalNav-<version>.zip` from the [releases page](https://github.com/jacob-sabella/palnav/releases).
2. In `<Steam>/steamapps/workshop/content/1623730/`, make a folder named with any 10-digit number, like `2057450047`. Palworld only picks up mod folders with numeric names.
3. Copy what's inside the zip's `PalNav` folder into it, so `Info.json` sits directly in the numbered folder.
4. Start Palworld, go to Options > Mod Management, enable UE4SS and PalNav, save and restart.

If you also have Native Mod Options from the Workshop, the common settings show up under Options > Mod Options too. It's optional.

## Controls

| Key | What it does |
|---|---|
| F6 | Show or hide the map |
| F7 | Edit mode (below). F7 again saves and exits |
| F8 | Turn with the camera, or stay north-up |
| F9 | Round or square |
| Page Up / Page Down | Zoom in / out |
| F10 | Reload the settings file |
| F11 | Settings panel |

On start-up PalNav checks your game key bindings and warns you if one of these keys is already taken.

The map hides while full-screen menus are open (world map, settings, storage and so on). It stays up in the Esc menu.

Other players also show up on the game's compass bar at the top of the screen, with their name and distance. You can turn names and the compass marks off in F11.

## Edit mode (F7)

- Drag the map to slide it around you. For example, put yourself lower down to see more of what's ahead. It stays that way after you leave edit mode.
- The MOVE button moves the whole minimap. When you let go it snaps to the nearest screen corner, so it stays put if you change resolution.
- The grip in the corner resizes it.
- CENTER puts you back in the middle.
- Hover over icons to see what they are. Icons that are close together get grouped, with a count and the distance.

## Settings

Press F11. The top half covers map size, zoom, icon and text size, opacity, how many pals to draw at most, shape, rotation, hiding in menus and the live camera. Below that is a row per marker type.

- Show turns it on or off.
- Range is how far from you, in metres, it's shown. "Any" means any distance.
- On rim keeps it on the edge of the map, pointing the right way, when it's in range but off the map.
- Distance puts the distance next to it when it's on the rim.
- Size makes it bigger or smaller than the other icons.

Changes apply straight away and are saved when you close the panel.

Everything is also in `<Palworld>/Mods/PalNav.settings.lua`, which gets created the first time you run it. Colours and update rates are only in there. You can edit it while the game is running and press F10 to load it. It lives outside the mod's folder, so updating PalNav keeps your settings.

## Live terrain camera

This is off by default and you turn it on in F11.

At close zoom (500 m to the edge and closer), a camera above you renders the actual world looking straight down. The ground stays sharp down to 10 m, where the world map picture is a blur.

It only renders when you move or zoom, at most 8 times a second, and not at all while you stand still. Zoomed further out it goes back to the world map picture and stops rendering.

Flat shows plain ground colours with no lighting, which is the cheapest and looks the same day and night. Lit shows the world the way you see it in game. Detail sets the render size to 512, 1024 or 2048 pixels.

I'd call this part experimental. From above you might see roofs or tree tops instead of what's under them, and caves look odd. If it can't start on your setup it turns itself off and writes the reason to the log.

## Performance

When nothing is changing, PalNav makes a handful of game calls a frame. Pals are checked on a schedule and capped by the "most pals shown" setting. World markers are read about once a second, and anything that needs a slow game call is cached. The terrain camera costs nothing until you turn it on.

## Troubleshooting

PalNav's lines in `<Palworld>/Mods/NativeMods/UE4SS/UE4SS.log` start with `[PalNav]`. Please attach that file to bug reports.

## Development

You need Python 3 for the art and packaging, and Lua 5.4 for the tests.

```
tools/test.sh                              # run under a fake UE4SS (lua5.4)
python3 tools/make_icons.py PalNav/icons   # regenerate the art
tools/package.sh                           # build dist/PalNav-<version>.zip
tools/deploy.sh                            # copy into the Workshop folder (Linux, Steam)
tools/deploy.sh --live                     # also update the installed copy; Ctrl+R in game reloads it
```

The tests run the whole mod against fake game objects. That covers building the map, per-frame updates, every key, edit mode dragging, the settings panel, menu hiding, teleports, world changes and hot reload. They also count game calls per frame, so a change that slows things down fails.

While developing, set `DebugMode` to `true` in `PalNav/Info.json` so the game reinstalls the package on every launch.

## Credits

- The world map bounds, the strip trick for the round mask and the threading rules come from [PalMiniMap](https://github.com/jeankassio/PalMiniMap) (MIT).
- Hooking possession comes from [SupraTools](https://github.com/joric/SupraTools) (MIT).
- `mod_options_client.lua` and `json.lua` are bundled unmodified from [Native Mod Options](https://github.com/tlechien/Palworld-Undepresso-NativeModOptions) (MIT). Its licence is in `THIRD_PARTY_NativeModOptions_LICENSE`.

## License

MIT, see `LICENSE`.
