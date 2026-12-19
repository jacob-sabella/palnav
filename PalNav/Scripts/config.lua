-- config.lua: settings with defaults, stored as a plain Lua table file.
--
-- The settings file lives OUTSIDE the deployed mod folder, at
-- <Palworld>/Mods/PalNav.settings.lua, because the official mod loader
-- wipes and recopies the mod folder whenever the package version changes.
-- Edit it by hand while the game runs and press the reload key (F10).

local guard = require("guard")
local markers = require("markers")

local M = {}

M.defaults = {
    enabled          = true,

    -- placement: which screen corner the map hangs from, and the gap from
    -- that corner in UI units (1080p-relative; the game's DPI scale applies)
    corner           = "TL",    -- TL, TR, BL, BR (top-left is empty in the stock HUD)
    offsetX          = 28,
    offsetY          = 52,
    size             = 240,     -- side of the map, UI units

    -- zoom: metres from the player to the map edge
    range            = 220,
    rangeMin         = 60,      -- also limited by the map texture's sharpness
    rangeMax         = 8000,    -- most of the island from the middle
    zoomStep         = 1.25,    -- multiplier per zoom key press

    shape            = "round", -- round or square
    rotate           = false,   -- true: map turns so your view is always up
    panX             = 0,       -- where you sit on the map, as a fraction of its
    panY             = 0,       --   radius from the centre (edit mode: drag the map)
    opacity          = 1.0,     -- whole widget
    mapOpacity       = 0.95,    -- terrain only
    backdropOpacity  = 0.85,
    borderSize       = 2,       -- square shape only
    northMarker      = true,
    scaleLabel       = true,
    viewCone         = true,
    -- live terrain camera (close zooms): a top-down render of the real
    -- world instead of the world map picture
    liveCamera       = false,
    cameraMaxRange   = 500,     -- used at this zoom (metres to edge) and closer
    cameraRes        = 1024,    -- 512, 1024 or 2048 pixels square
    cameraHz         = 8,       -- most captures per second
    cameraLook       = "flat",  -- flat: surface colours, no lighting; lit: as in game

    playerNames      = true,    -- names next to other players on the map
    compassPlayers   = true,    -- other players on the game's compass bar
    compassScale     = 2.68,    -- compass UI units per degree (measured, 1080p)
    compassY         = 80,      -- icon row, UI units from the top of the screen
    compassSpan      = 105,     -- degrees each side the compass line covers

    hideInMenus      = true,    -- hide behind full-screen menus (map, settings...)
    toasts           = true,    -- short confirmations when you change something

    iconScale        = 1.0,     -- every marker
    textScale        = 1.0,     -- every label: N, scale, distances, hints
    playerIconSize   = 30,
    poiIconSize      = 22,
    palDotSize       = 9,

    -- most pals drawn at once (nearest first; alphas always make the cut)
    maxPalIcons      = 30,

    -- Per-marker-type settings live in the "markers" section of the
    -- settings file (see markers.lua for the list and the defaults).

    -- colours (R, G, B, 0..1). Synthwave by default. Marker colours are in
    -- the "markers" section.
    colorPlayer      = { 0.10, 0.90, 1.00 },  -- cyan
    colorBezel       = { 1.00, 1.00, 1.00 },  -- multiplies ring.png's gradient
    colorNorth       = { 1.00, 0.30, 0.70 },
    colorBackdrop    = { 0.05, 0.02, 0.12 },
    terrainTint      = { 0.92, 0.86, 1.00 },  -- a slight violet grade on the map

    -- update rates, seconds
    moveInterval     = 0.033,
    palInterval      = 0.25,
    staticInterval   = 8.0,

    welcomed         = false,   -- the first-run hint has been shown
    debug            = false,
}

-- Values that were defaults in earlier versions. A settings file from
-- before only-changed-values saving holds every key, so a value equal to
-- its old default is treated as "never changed" and the new default wins.
local OLD_DEFAULTS = {
    corner = "TR", offsetX = 24, offsetY = 24, size = 280, range = 120, rangeMin = 30,
    playerIconSize = 26, poiIconSize = 22, palDotSize = 9, edgeClamp = true,
    palRange = 150, maxPalIcons = 60, mapOpacity = 0.95, backdropOpacity = 0.85,
}
M.SETTINGS_VERSION = 3

-- version 2 settings -> markers section (only values someone changed)
local MIGRATE_SHOW = {
    showPlayers = { "players" }, showOwnPals = { "ownPals" },
    showWildPals = { "wildPals", "rarePals" }, showAlphaPals = { "alpha" },
    showBases = { "base" }, showFastTravel = { "travel" }, showDungeons = { "dungeon" },
    showTowers = { "tower" }, showEnemyCamps = { "enemyCamp" },
}
local MIGRATE_DEFAULT_SHOW = { showEnemyCamps = false }

M.values = {}

-- -------------------------------------------------------------------
-- where the settings file goes
-- -------------------------------------------------------------------
local function canOpen(p)
    local f = io.open(p, "r")
    if f then f:close(); return true end
    return false
end

local function scriptDir()
    -- UE4SS puts this mod's Scripts folder on package.path.
    for entry in string.gmatch(package.path or "", "[^;]+") do
        local dir = entry:match("^(.*[/\\])%?%.lua$")
        if dir and dir:find("PalNav", 1, true) and canOpen(dir .. "config.lua") then
            return dir
        end
    end
    local src = debug.getinfo(1, "S").source or ""
    local dir = src:match("^@(.*[/\\])")
    if dir and canOpen(dir .. "config.lua") then return dir end
    return nil
end

M.scriptDir = scriptDir()

local function settingsPath()
    -- Scripts -> PalNav -> Mods(UE4SS) -> UE4SS -> NativeMods -> Mods(game)
    if M.scriptDir then
        return M.scriptDir .. "../../../../../PalNav.settings.lua"
    end
    -- fallback: game working directory is Pal/Binaries/Win64
    return "../../../Mods/PalNav.settings.lua"
end

M.path = settingsPath()

-- -------------------------------------------------------------------
-- load / save
-- -------------------------------------------------------------------
local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end

local function sameType(a, b)
    return type(a) == type(b)
end

function M.load()
    local v = {}
    for k, d in pairs(M.defaults) do v[k] = copy(d) end

    local f = io.open(M.path, "r")
    if f then
        local text = f:read("*a")
        f:close()
        -- empty environment: the file can only describe data
        local chunk, err = load(text, "PalNav.settings", "t", {})
        if chunk then
            local ok, t = pcall(chunk)
            if ok and type(t) == "table" then
                M.loaded = t
                local old = (tonumber(t.settingsVersion) or 1) < 2
                M.upgraded = (tonumber(t.settingsVersion) or 1) < M.SETTINGS_VERSION
                for k, x in pairs(t) do
                    if M.defaults[k] ~= nil and sameType(x, M.defaults[k])
                       and not (old and OLD_DEFAULTS[k] == x) then
                        v[k] = x
                    end
                end
            else
                guard.log("settings file did not return a table; using defaults")
            end
        else
            guard.log("settings file has a syntax error, using defaults: " .. tostring(err))
        end
    end

    v.markers = markers.defaults()
    if M.loaded then M.mergeMarkers(v.markers, M.loaded) end
    M.loaded = nil

    M.values = v
    M.clamp()
    return v
end

-- copy the file's markers section (and old v2 switches) over the defaults
function M.mergeMarkers(dst, t)
    for key, ids in pairs(MIGRATE_SHOW) do
        local def = MIGRATE_DEFAULT_SHOW[key]
        if def == nil then def = true end
        if type(t[key]) == "boolean" and t[key] ~= def then
            for _, id in ipairs(ids) do dst[id].show = t[key] end
        end
    end
    if type(t.palRange) == "number" and t.palRange ~= 150 and t.palRange ~= 90 then
        dst.wildPals.range, dst.ownPals.range = t.palRange, t.palRange
    end
    if type(t.markers) ~= "table" then return end
    for id, m in pairs(t.markers) do
        local d = dst[id]
        if d and type(m) == "table" then
            for _, f in ipairs(markers.FIELDS) do
                if m[f] ~= nil and type(m[f]) == type(d[f]) then d[f] = m[f] end
            end
        end
    end
end

function M.clamp()
    local v = M.values
    local function lim(k, lo, hi)
        if type(v[k]) ~= "number" or v[k] ~= v[k] then v[k] = M.defaults[k] end
        if v[k] < lo then v[k] = lo elseif v[k] > hi then v[k] = hi end
    end
    lim("size", 80, 2000)
    lim("rangeMin", 5, 100000)
    lim("rangeMax", v.rangeMin, 200000)
    lim("range", v.liveCamera and math.min(v.rangeMin, 10) or v.rangeMin, v.rangeMax)
    lim("zoomStep", 1.01, 4)
    lim("opacity", 0.05, 1)
    lim("mapOpacity", 0, 1)
    lim("backdropOpacity", 0, 1)
    lim("borderSize", 0, 20)
    lim("iconScale", 0.25, 5)
    lim("textScale", 0.5, 3)
    lim("compassScale", 0.5, 10)
    lim("compassY", 0, 400)
    lim("compassSpan", 20, 180)
    lim("panX", -0.85, 0.85)
    lim("panY", -0.85, 0.85)
    lim("playerIconSize", 4, 200)
    lim("poiIconSize", 4, 200)
    lim("palDotSize", 2, 100)
    lim("maxPalIcons", 0, 300)
    lim("moveInterval", 0.016, 1)
    lim("palInterval", 0.1, 10)
    lim("staticInterval", 2, 120)
    if v.corner ~= "TL" and v.corner ~= "TR" and v.corner ~= "BL" and v.corner ~= "BR" then
        v.corner = M.defaults.corner
    end
    if v.shape ~= "round" and v.shape ~= "square" then v.shape = M.defaults.shape end
    if v.cameraRes ~= 512 and v.cameraRes ~= 1024 and v.cameraRes ~= 2048 then v.cameraRes = 1024 end
    if v.cameraLook ~= "flat" and v.cameraLook ~= "lit" then v.cameraLook = "flat" end
    lim("cameraHz", 1, 30)
    lim("cameraMaxRange", 50, 3000)
    -- markers: every type present and every field sane
    if type(v.markers) ~= "table" then v.markers = markers.defaults() end
    for _, c in ipairs(markers.LIST) do
        local d = markers.default(c.id)
        local m = v.markers[c.id]
        if type(m) ~= "table" then m = d; v.markers[c.id] = m end
        for _, f in ipairs(markers.FIELDS) do
            if type(m[f]) ~= type(d[f]) then m[f] = d[f] end
        end
        if m.range ~= m.range or m.range < 0 then m.range = 0 end
        if m.range > 0 and m.range < 5 then m.range = 5 end
        m.size = math.max(0.2, math.min(5, m.size))
        local ok = #m.color >= 3
        for i = 1, 3 do
            if type(m.color[i]) ~= "number" then ok = false; break end
            m.color[i] = math.max(0, math.min(1, m.color[i]))
        end
        if not ok then m.color = d.color end
    end
    -- colours: three numbers each, 0..1
    for k, d in pairs(M.defaults) do
        if k:sub(1, 5) == "color" or k == "terrainTint" then
            local c = v[k]
            local ok = type(c) == "table" and #c >= 3
            if ok then
                for i = 1, 3 do
                    if type(c[i]) ~= "number" then ok = false; break end
                    c[i] = math.max(0, math.min(1, c[i]))
                end
            end
            if not ok then v[k] = copy(d) end
        end
    end
end

local ORDER = {}
for k in pairs(M.defaults) do ORDER[#ORDER + 1] = k end
table.sort(ORDER)

local function serialize(x)
    if type(x) == "table" then
        local parts = {}
        for i = 1, #x do parts[i] = serialize(x[i]) end
        return "{ " .. table.concat(parts, ", ") .. " }"
    elseif type(x) == "string" then
        return string.format("%q", x)
    elseif type(x) == "number" then
        if x == math.floor(x) and math.abs(x) < 1e15 then return string.format("%d", x) end
        return string.format("%.4g", x)
    end
    return tostring(x)
end

local function same(a, b)
    if type(a) == "table" and type(b) == "table" then
        if #a ~= #b then return false end
        for i = 1, #a do if math.abs(a[i] - b[i]) > 1e-4 then return false end end
        return true
    end
    if type(a) == "number" and type(b) == "number" then return math.abs(a - b) < 1e-4 end
    return a == b
end

-- Only values that differ from the defaults are written, so improved
-- defaults in a new version still reach you. Every other setting is
-- listed below them as a comment, ready to uncomment.
function M.save()
    local lines = {
        "-- PalNav settings. Edit while the game runs, then press F10 to reload.",
        "-- Only your changes are active; uncomment a default to change it.",
        "return {",
        string.format("    settingsVersion = %d,", M.SETTINGS_VERSION),
    }
    local rest = {}
    for _, k in ipairs(ORDER) do
        if same(M.values[k], M.defaults[k]) then
            rest[#rest + 1] = string.format("    -- %s = %s,", k, serialize(M.defaults[k]))
        else
            lines[#lines + 1] = string.format("    %s = %s,", k, serialize(M.values[k]))
        end
    end
    -- marker types: one line each. Changed types are active; the rest are
    -- listed as comments with their defaults.
    lines[#lines + 1] = ""
    lines[#lines + 1] = "    -- What the map shows, per marker type:"
    lines[#lines + 1] = "    --   show   draw it at all"
    lines[#lines + 1] = "    --   range  metres from you it is shown within (0 = any distance)"
    lines[#lines + 1] = "    --   pin    beyond the map's edge but in range: keep it on the rim"
    lines[#lines + 1] = "    --   label  show the distance next to pinned markers"
    lines[#lines + 1] = "    --   size   icon size multiplier;  color  { R, G, B } 0..1"
    lines[#lines + 1] = "    markers = {"
    local width = 0
    for _, c in ipairs(markers.LIST) do width = math.max(width, #c.id) end
    for _, c in ipairs(markers.LIST) do
        local m = M.values.markers[c.id]
        local d = markers.default(c.id)
        local changed = false
        for _, f in ipairs(markers.FIELDS) do
            if not same(m[f], d[f]) then changed = true end
        end
        local body = string.format("{ show = %-5s, range = %-4s, pin = %-5s, label = %-5s, size = %s, color = %s },",
            tostring(m.show), serialize(m.range), tostring(m.pin), tostring(m.label),
            serialize(m.size), serialize(m.color))
        local name = c.id .. string.rep(" ", width - #c.id)
        lines[#lines + 1] = string.format("    %s    %s = %s  -- %s",
            changed and "" or "-- ", name, body, c.name)
    end
    lines[#lines + 1] = "    },"
    lines[#lines + 1] = ""
    lines[#lines + 1] = "    -- defaults:"
    for _, l in ipairs(rest) do lines[#lines + 1] = l end
    lines[#lines + 1] = "}"
    local f, err = io.open(M.path, "w")
    if not f then
        guard.log("could not write settings to " .. M.path .. ": " .. tostring(err))
        return false
    end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    return true
end

return M
