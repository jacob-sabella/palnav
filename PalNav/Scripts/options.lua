-- options.lua: an in-game settings tab, under Options > Mod Options.
--
-- Uses Native Mod Options (Undepresso, MIT) when it is installed; without
-- it every call here is a harmless no-op and the settings file and hotkeys
-- still work. Option keys are the same names as in PalNav.settings.lua.

local guard = require("guard")
local markers = require("markers")

local M = {}

local ok, Client = pcall(require, "mod_options_client")
if not ok then Client = nil end

local function onOff(key, label, desc)
    return { key = key, type = "boolean", label = label, description = desc }
end
local function slider(key, label, min, max, step, desc)
    return { key = key, type = "number", label = label, min = min, max = max, step = step, description = desc }
end

local SCHEMA_OPTIONS = {
    { key = "secLook", type = "section", label = "Look" },
    onOff("enabled", "Show minimap"),
    { key = "shape", type = "enum", label = "Shape",
      choices = { { value = "round", label = "Round" }, { value = "square", label = "Square" } } },
    onOff("rotate", "Rotate with camera", "Your view always points up"),
    slider("size", "Size", 120, 900, 10),
    slider("range", "Zoom (metres to edge)", 10, 8000, 10, "Page Up / Page Down also zoom"),
    slider("opacity", "Opacity", 0.1, 1.0, 0.05),
    slider("mapOpacity", "Terrain opacity", 0.0, 1.0, 0.05),
    slider("iconScale", "Icon size", 0.5, 3.0, 0.1),
    onOff("viewCone", "View cone"),
    onOff("northMarker", "North marker"),
    onOff("scaleLabel", "Scale label"),

    { key = "secPlace", type = "section", label = "Placement" },
    { key = "corner", type = "enum", label = "Screen corner",
      choices = { { value = "TL", label = "Top left" }, { value = "TR", label = "Top right" },
                  { value = "BL", label = "Bottom left" }, { value = "BR", label = "Bottom right" } } },
    slider("offsetX", "Distance from side", 0, 1500, 2, "Or press F7 and drag the map"),
    slider("offsetY", "Distance from top/bottom", 0, 900, 2),

}

-- one block per marker type: shown, range, pinned to the rim, distance label
-- option keys are "<type>.show", "<type>.range", ... (cfg.markers[type])
for _, c in ipairs(markers.LIST) do
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = { key = "sec." .. c.id, type = "section", label = c.name }
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = onOff(c.id .. ".show", "Show")
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = slider(c.id .. ".range", "Range (metres, 0 = any distance)",
        0, 5000, 10)
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = onOff(c.id .. ".pin", "Keep on the rim when off the map")
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = onOff(c.id .. ".label", "Distance label on the rim")
    SCHEMA_OPTIONS[#SCHEMA_OPTIONS + 1] = slider(c.id .. ".size", "Icon size", 0.4, 3.0, 0.1)
end

-- read / write a setting by option key ("size" or "custom.range")
local function getv(cfg, key)
    local id, f = key:match("^([%w]+)%.(%w+)$")
    if id and cfg.markers[id] then return cfg.markers[id][f] end
    return cfg[key]
end
local function setv(cfg, key, v)
    local id, f = key:match("^([%w]+)%.(%w+)$")
    if id and cfg.markers[id] then
        if type(v) ~= type(cfg.markers[id][f]) then return false end
        cfg.markers[id][f] = v
        return true
    end
    if cfg[key] == nil or type(v) ~= type(cfg[key]) then return false end
    cfg[key] = v
    return true
end

M.client = nil

-- cfg: live settings table; onChange(key) is called after a change lands
-- Is the Native Mod Options framework actually installed? Without it the
-- client's hooks on the game's options widgets would run for nothing, and
-- every hook is UE4SS code inside the game's own calls.
local function frameworkPresent()
    if ModRef then
        local ok, dir = pcall(function() return ModRef:GetSharedVariable("NativeModOptions.V1.ConfigDirectory") end)
        if ok and type(dir) == "string" and dir ~= "" then return true end
    end
    -- Scripts -> PalNav -> Mods: the framework is a sibling mod folder
    local here = require("config").scriptDir
    if here then
        local f = io.open(here .. "../../NativeModOptions/Scripts/main.lua", "r")
        if f then f:close(); return true end
    end
    return false
end

function M.init(cfg, onChange)
    if not Client then return end
    if not frameworkPresent() then return end
    -- defaults mirror the current settings file, so the panel opens on
    -- what is actually in effect
    for _, o in ipairs(SCHEMA_OPTIONS) do
        if o.type ~= "section" then o.default = getv(cfg, o.key) end
    end
    local client = guard.get(Client.new, {
        id = "PalNav", title = "PalNav Minimap", options = SCHEMA_OPTIONS,
    })
    if not client then return end
    M.client = client

    -- values the player last applied in the menu win at boot
    for _, o in ipairs(SCHEMA_OPTIONS) do
        local v = client.values[o.key]
        if v ~= nil and o.type ~= "section" then setv(cfg, o.key, v) end
    end

    guard.try("options register", function() client:register() end)
    guard.try("options subscribe", function()
        client:subscribe(function(key, value, source)
            if source == "api" then return end
            if setv(cfg, key, value) then onChange(key) end
        end)
    end)
end

-- keep the panel in step when a hotkey or drag changes a value
function M.sync(cfg, key)
    local c = M.client
    if not c or c.values[key] == nil then return end
    local v = getv(cfg, key)
    if c.values[key] ~= v then
        guard.try("options sync", function() c:set(key, v) end)
    end
end

return M
