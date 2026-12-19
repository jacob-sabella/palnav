-- config.lua: settings with defaults, stored as a plain Lua table file.
--
-- The settings file lives OUTSIDE the deployed mod folder, at
-- <Palworld>/Mods/PalNav.settings.lua, because the official mod loader
-- wipes and recopies the mod folder whenever the package version changes.
-- Edit it by hand while the game runs and press the reload key (F10).

local guard = require("guard")

local M = {}

M.defaults = {
    enabled          = true,

    -- placement: which screen corner the map hangs from, and the gap from
    -- that corner in UI units (1080p-relative; the game's DPI scale applies)
    corner           = "TR",    -- TL, TR, BL, BR
    offsetX          = 24,
    offsetY          = 24,
    size             = 280,     -- side of the square map, UI units

    -- zoom: metres from the player to the map edge
    range            = 120,
    rangeMin         = 30,
    rangeMax         = 2000,
    zoomStep         = 1.25,    -- multiplier per zoom key press

    shape            = "round", -- round or square
    rotate           = false,   -- true: map turns so your view is always up
    opacity          = 1.0,     -- whole widget
    mapOpacity       = 0.95,    -- terrain only
    backdropOpacity  = 0.85,
    borderSize       = 2,       -- square shape only
    northMarker      = true,
    scaleLabel       = true,
    viewCone         = true,
    toasts           = true,    -- short confirmations when you change something

    iconScale        = 1.0,     -- every marker
    playerIconSize   = 26,
    poiIconSize      = 22,
    palDotSize       = 9,
    edgeClamp        = true,    -- pin off-map points of interest to the rim

    -- marker categories
    showPlayers      = true,
    showOwnPals      = true,
    showWildPals     = true,
    showAlphaPals    = true,
    showBases        = true,
    showFastTravel   = true,
    showDungeons     = true,
    showTowers       = true,
    showEnemyCamps   = false,

    palRange         = 150,     -- metres; pals further than this are skipped
    maxPalIcons      = 60,

    -- colours (R, G, B, 0..1). Synthwave by default.
    colorWildPal     = { 1.00, 0.50, 0.22 },  -- sunset orange
    colorOwnPal      = { 0.20, 1.00, 0.80 },  -- aqua
    colorAlphaPal    = { 1.00, 0.18, 0.62 },  -- hot pink
    colorRarePal     = { 1.00, 0.86, 0.25 },  -- gold
    colorPlayer      = { 0.10, 0.90, 1.00 },  -- cyan
    colorOtherPlayer = { 0.72, 0.45, 1.00 },  -- lavender
    colorTravel      = { 0.10, 0.90, 1.00 },
    colorDungeon     = { 0.62, 0.32, 1.00 },
    colorTower       = { 1.00, 0.18, 0.62 },
    colorBase        = { 0.20, 1.00, 0.80 },
    colorCamp        = { 1.00, 0.35, 0.30 },
    colorBezel       = { 1.00, 1.00, 1.00 },  -- multiplies ring.png's gradient
    colorNorth       = { 1.00, 0.30, 0.70 },
    colorBackdrop    = { 0.05, 0.02, 0.12 },
    terrainTint      = { 0.92, 0.86, 1.00 },  -- a slight violet grade on the map

    -- update rates, seconds
    moveInterval     = 0.033,
    palInterval      = 0.25,
    staticInterval   = 8.0,

    debug            = false,
}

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
                for k, x in pairs(t) do
                    if M.defaults[k] ~= nil and sameType(x, M.defaults[k]) then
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

    M.values = v
    M.clamp()
    return v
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
    lim("range", v.rangeMin, v.rangeMax)
    lim("zoomStep", 1.01, 4)
    lim("opacity", 0.05, 1)
    lim("mapOpacity", 0, 1)
    lim("backdropOpacity", 0, 1)
    lim("borderSize", 0, 20)
    lim("iconScale", 0.25, 5)
    lim("playerIconSize", 4, 200)
    lim("poiIconSize", 4, 200)
    lim("palDotSize", 2, 100)
    lim("palRange", 10, 5000)
    lim("maxPalIcons", 0, 300)
    lim("moveInterval", 0.016, 1)
    lim("palInterval", 0.1, 10)
    lim("staticInterval", 2, 120)
    if v.corner ~= "TL" and v.corner ~= "TR" and v.corner ~= "BL" and v.corner ~= "BR" then
        v.corner = M.defaults.corner
    end
    if v.shape ~= "round" and v.shape ~= "square" then v.shape = M.defaults.shape end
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

function M.save()
    local lines = {
        "-- PalNav settings. Edit while the game runs, then press F10 to reload.",
        "-- Delete a line to go back to its default.",
        "return {",
    }
    for _, k in ipairs(ORDER) do
        lines[#lines + 1] = string.format("    %s = %s,", k, serialize(M.values[k]))
    end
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
