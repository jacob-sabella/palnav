-- PalNav: a client-side minimap for Palworld 1.x (UE4SS Lua).
--
-- Threading, which is where most minimap mods go wrong:
--   * Everything that touches a UObject runs on the game thread, in tick().
--   * Key binds run on UE4SS's input thread. They only write an action
--     name into a fixed ring buffer; tick() drains it. No reflection, no
--     ExecuteInGameThread and no allocation happen on the input thread.
--   * Only one game-thread dispatch is ever outstanding.
--   * No world actor is referenced past the tick that read it.

local guard   = require("guard")
local config  = require("config")
local map     = require("map")
local sources = require("sources")
local render  = require("render")
local edit    = require("edit")
local options = require("options")
local panel   = require("panel")
local uistate = require("uistate")
local camera  = require("camera")

local VERSION = "0.3.0"

config.load()
local cfg = config.values

-- closest zoom: the map texture's sharpness limit, unless the live camera
-- is supplying the detail
local function zoomFloor()
    if cfg.liveCamera and not camera.failed() then return nil end
    return render.minRange(cfg)
end

-- the camera takes over wherever the world map picture would be blurry,
-- and at cameraMaxRange and closer
local function cameraRange()
    return math.max(cfg.cameraMaxRange, render.minRange(cfg) or 0)
end

local saveAt = nil
local function dirty() saveAt = os.clock() + 1.5 end

options.init(cfg, function(key)
    config.clamp()
    dirty()
end)

do
    local f = io.open(config.path, "r")
    if f then f:close() else config.save() end
    -- an older file gets the new sections written in (values kept)
    if config.upgraded then config.save(); config.upgraded = nil end
end
guard.log("v" .. VERSION .. " loaded; settings at " .. tostring(config.path))
if not config.scriptDir then
    guard.log("could not find the script folder; icon files will be unavailable")
end

-- -------------------------------------------------------------------
-- actions: written by key binds, read by tick()
-- -------------------------------------------------------------------
local RING = 64
local ring = {}
for i = 1, RING do ring[i] = false end
local head, tail = 1, 1

local function push(name)
    local nxt = tail % RING + 1
    if nxt == head then return end
    ring[tail] = name
    tail = nxt
end

local now = 0
local function toast(msg)
    if cfg.toasts then render.toast(msg, now) end
end

local function changed(key)
    config.clamp()
    options.sync(cfg, key)
    dirty()
end

local function rangeText()
    return cfg.range >= 1000 and string.format("%.1f km", cfg.range / 1000)
        or string.format("%d m", math.floor(cfg.range + 0.5))
end

local function zoom(f)
    cfg.range = cfg.range * f
    config.clamp()
    local floor = zoomFloor()
    local limit = false
    if floor and cfg.range < floor then cfg.range = floor; limit = true end
    changed("range")
    toast(limit and ("Closest zoom: " .. rangeText()) or ("Zoom " .. rangeText()))
end

local function currentPC()
    local _, pc = sources.pawn(now)
    return pc
end


local function closePanel()
    if not panel.open then return end
    panel.hide()
    edit.setFocus(nil)
    edit.cursor(currentPC(), false)
    config.save(); saveAt = nil
end

local panelFirstTick = false
local function openPanel()
    local pc = currentPC()
    if pc == nil then return end
    if edit.active then edit.exit(pc, cfg) end
    -- step-by-step trail (one line each, flushed as written): if the game
    -- ever stops while the panel opens, the log's last line says where
    guard.log("panel: opening")
    local ok = panel.show(pc, function() return cfg end, {
        close = closePanel,
        edit = function() closePanel(); push("edit") end,
    })
    guard.log("panel: built, " .. tostring(ok))
    if ok then
        edit.setFocus(panel.state.widget)
        edit.cursor(pc, true)
        guard.log("panel: input taken")
        panelFirstTick = true
    end
end

local ACTIONS = {
    panel   = function()
        if panel.open then closePanel() else openPanel() end
    end,
    toggle  = function()
        cfg.enabled = not cfg.enabled
        changed("enabled")
    end,
    rotate  = function()
        cfg.rotate = not cfg.rotate
        changed("rotate")
        toast(cfg.rotate and "Rotate with camera" or "North up")
    end,
    shape   = function()
        cfg.shape = cfg.shape == "round" and "square" or "round"
        changed("shape")
        toast(cfg.shape == "round" and "Round" or "Square")
    end,
    zoomIn  = function() zoom(1 / cfg.zoomStep) end,
    zoomOut = function() zoom(cfg.zoomStep) end,
    edit    = function()
        closePanel()
        if edit.active then
            edit.exit(currentPC(), cfg)
            config.save(); saveAt = nil
            toast("Layout saved")
        elseif render.state.built and cfg.enabled then
            local pc = currentPC()
            if pc then edit.enter(pc, cfg) end
        end
    end,
    reload  = function()
        if edit.active then edit.exit(currentPC(), cfg) end
        closePanel()
        config.load()
        cfg = config.values
        if config.upgraded then config.save(); config.upgraded = nil end
        sources.sweepNext = 0
        camera.reset()
        render.destroy()
        guard.log("settings reloaded")
        toast("Settings reloaded")
    end,
}

local function drain()
    while head ~= tail do
        local name = ring[head]
        ring[head] = false
        head = head % RING + 1
        local fn = name and ACTIONS[name]
        if fn then guard.try("action " .. name, fn) end
    end
end

local BINDS = {
    { "F6", "toggle" }, { "F7", "edit" }, { "F8", "rotate" }, { "F9", "shape" },
    { "F10", "reload" }, { "F11", "panel" },
    { "PAGE_UP", "zoomIn" }, { "PAGE_DOWN", "zoomOut" },
}

-- UE4SS key names -> the engine's FKey names, for the collision check
local UE_KEY = { PAGE_UP = "PageUp", PAGE_DOWN = "PageDown", HOME = "Home", END = "End",
                 INS = "Insert", DEL = "Delete" }

-- Read the keys the game itself has mapped right now (Enhanced Input's
-- live mappings plus legacy action and axis mappings) and report any
-- PalNav key that is also one of them.
local keysChecked = false
local function checkKeys(pc)
    keysChecked = true
    local used = {}
    local function add(mapping, actionField)
        local d = mapping
        pcall(function() d = mapping:get() end)
        local ok, key = pcall(function() return d.Key.KeyName:ToString() end)
        if ok and key and key ~= "None" then
            local act = "?"
            pcall(function()
                local a = d[actionField]
                if type(a) == "userdata" and a.GetFName then act = a:GetFName():ToString()
                elseif a and a.ToString then act = a:ToString() end
            end)
            used[key] = used[key] or {}
            used[key][#used[key] + 1] = act
        end
    end
    local n = 0
    pcall(function()
        local pi = pc.PlayerInput
        pcall(function() pi.EnhancedActionMappings:ForEach(function(_, m) n = n + 1; add(m, "Action") end) end)
        pcall(function() pi.ActionMappings:ForEach(function(_, m) n = n + 1; add(m, "ActionName") end) end)
        pcall(function() pi.AxisMappings:ForEach(function(_, m) n = n + 1; add(m, "AxisName") end) end)
    end)
    local keys = {}
    for k in pairs(used) do keys[#keys + 1] = k end
    table.sort(keys)
    guard.log(string.format("game key mappings: %d (%s)", n, table.concat(keys, " ")))
    local clashes = {}
    for _, b in ipairs(BINDS) do
        local ue = UE_KEY[b[1]] or b[1]
        if used[ue] then
            clashes[#clashes + 1] = string.format("%s (game: %s)", b[1], table.concat(used[ue], ", "))
        end
    end
    if #clashes > 0 then
        guard.log("KEY CLASH: " .. table.concat(clashes, "; "))
        render.toast("PalNav key also used by the game: " .. clashes[1], now, 10)
    elseif n > 0 then
        guard.log("no key clashes with the game's current bindings")
    end
end

for _, b in ipairs(BINDS) do
    local code = Key and Key[b[1]]
    local action = b[2]
    if code then
        if not pcall(RegisterKeyBind, code, function() push(action) end) then
            guard.log("could not bind " .. b[1])
        end
    end
end

-- -------------------------------------------------------------------
-- the tick
-- -------------------------------------------------------------------
local nextPal, nextStatic = 0, 0
local shown = nil
local lastBuildTry = -100
local layoutKeys = { "corner", "offsetX", "offsetY", "size" }

local function setShown(on)
    if shown ~= on then render.setShown(on); shown = on end
end

local recovered = false
local camTable = {}

-- Edit mode: mouse drag, grip resize and scroll zoom. Runs every frame when
-- UE4SS offers LoopInGameThreadAfterFrames (smooth dragging, no missed wheel
-- clicks, which only register for a single frame), otherwise from tick().
local perFrameEdit = false

local function editStep()
    if not render.state.built then return end
    local pc = currentPC()
    edit.reassert(pc, os.clock())
    if edit.tick(pc, cfg, config) then
        for _, k in ipairs(layoutKeys) do options.sync(cfg, k) end
        render.applyLayout(cfg)
        dirty()
    end
    render.hover(cfg, edit.hoverPoint(pc, cfg))
    local w = edit.wheel(pc)
    if w > 0 then zoom(1 / cfg.zoomStep) elseif w < 0 then zoom(cfg.zoomStep) end
end

-- settings panel: poll its buttons, apply what changed
local function panelStep()
    edit.reassert(currentPC(), os.clock())
    local ch = panel.tick()
    if panelFirstTick then panelFirstTick = false; guard.log("panel: first frame done") end
    if not ch then return end
    config.clamp()
    if ch.zoom then
        local floor = zoomFloor()
        if floor and cfg.range < floor then cfg.range = floor end
        options.sync(cfg, "range")
    end
    if ch.markers then sources.sweepNext = 0 end
    for _, k in ipairs({ "size", "iconScale", "opacity", "shape", "rotate", "maxPalIcons" }) do
        options.sync(cfg, k)
    end
    dirty()
end

local function tick()
    now = os.clock()
    drain()

    -- first tick after a (re)load: clear anything a previous copy left behind
    if not recovered then
        recovered = true
        render.removeLeftover()
        panel.removeLeftover()
        camera.removeLeftover()
        edit.recover(currentPC())
    end

    sources.updatePlayer(now)
    local p = sources.player

    -- safety net: input is never kept once no PalNav screen is open
    if edit.holding and not edit.active and not panel.open then
        guard.log("input was still held with no PalNav screen open; giving it back")
        edit.cursor(currentPC(), false)
    end

    if panel.open then
        if not p.valid then closePanel()
        elseif not perFrameEdit then panelStep() end
    end

    if not cfg.enabled or not p.valid then
        if edit.active then edit.exit(currentPC(), cfg) end
        setShown(false)
        if not p.valid and render.state.built and p.lostAt and now - p.lostAt > 5 then
            render.destroy()   -- probably a world change: rebuild fresh later
            shown = nil
        end
        if saveAt and now >= saveAt then config.save(); saveAt = nil end
        return
    end

    if render.needsRebuild(cfg) then
        if now - lastBuildTry < 2 then return end
        lastBuildTry = now
        local pc = currentPC()
        local wasEditing = edit.active
        if pc == nil or not render.build(pc, cfg, config.scriptDir) then return end
        shown = nil
        if wasEditing then render.setEditing(true, cfg) end
    end

    if edit.active and not perFrameEdit then editStep() end

    if now >= nextPal then
        nextPal = now + cfg.palInterval
        guard.try("scan characters", sources.scanCharacters, now, cfg)
    end
    if now >= nextStatic then
        nextStatic = now + 0.25
        guard.try("scan static", sources.scanStatic, now, cfg)
    end
    map.calibrate(now)

    local floor = zoomFloor()
    if floor and cfg.range < floor - 0.5 then cfg.range = floor end

    if not keysChecked and now > 5 then
        local pcK = currentPC()
        if pcK then guard.try("key check", checkKeys, pcK) end
    end

    -- full-screen game menus (map, settings, inventory...) hide the map;
    -- gameplay and the Esc menu show it
    if cfg.hideInMenus and uistate.update(now, currentPC(), panel.open or edit.active) then
        setShown(false)
        if saveAt and now >= saveAt and not edit.active then config.save(); saveAt = nil end
        return
    end

    -- live terrain camera: only when on, zoomed in past its limit, and
    -- the map is actually on screen (this point is only reached then)
    sources.camera = nil
    if cfg.liveCamera then
        if cfg.range <= cameraRange() then
            local pcC = currentPC()
            if pcC and camera.ensure(pcC, cfg) then
                local cx, cy, cw, rt = camera.update(now, cfg, p)
                if cx then
                    camTable.x, camTable.y, camTable.width, camTable.rt = cx, cy, cw, rt
                    sources.camera = camTable
                end
            end
        end
    elseif camera.ready or camera.failed() then
        camera.reset()   -- switching it off and on again retries a failure
    end

    render.update(cfg, sources, now)
    setShown(true)

    if not cfg.welcomed and cfg.toasts then
        cfg.welcomed = true
        dirty()
        render.toast("PalNav  -  F11 settings  /  F7 move & resize  /  PgUp PgDn zoom", now, 7)
    end

    if saveAt and now >= saveAt and not edit.active then
        config.save(); saveAt = nil
    end
end

local function safeTick() guard.try("tick", tick) end

-- -------------------------------------------------------------------
-- world changes: drop every reference before the old world goes away
-- -------------------------------------------------------------------
local function onWorldChange()
    camera.reset()
    guard.try("world change", function()
        edit.active = false
        render.destroy()
        sources.reset()
        map.resetCalibration()
        shown = nil
    end)
end

if RegisterLoadMapPreHook then
    pcall(RegisterLoadMapPreHook, function() onWorldChange() end)
end

-- respawn / re-possession: start the scans over (idea from SupraTools, MIT).
-- The hook only queues an action; the work happens in tick().
ACTIONS.possessed = function() sources.onTeleport(now) end
if RegisterHook then
    local ok = pcall(RegisterHook, "/Script/Engine.PlayerController:ClientRestart",
        function() push("possessed") end)
    if not ok then guard.log("ClientRestart hook unavailable; respawns are caught by the pawn check") end
end

-- -------------------------------------------------------------------
-- the loops
-- -------------------------------------------------------------------
if LoopInGameThreadAfterFrames then
    local ok = pcall(LoopInGameThreadAfterFrames, 1, function()
        if edit.active then guard.try("edit frame", editStep) end
        if panel.open then guard.try("panel frame", panelStep) end
    end)
    perFrameEdit = ok
    if ok then guard.log("edit mode: per-frame input") end
end

local ms = math.floor(cfg.moveInterval * 1000 + 0.5)

if LoopInGameThreadWithDelay then
    guard.log("tick: LoopInGameThreadWithDelay, " .. ms .. " ms")
    LoopInGameThreadWithDelay(ms, safeTick)
else
    guard.log("tick: LoopAsync + ExecuteInGameThread, " .. ms .. " ms")
    local pending = false
    local function run()
        safeTick()
        pending = false
    end
    LoopAsync(ms, function()
        if not pending then
            pending = true
            if not pcall(ExecuteInGameThread, run) then pending = false end
        end
        return false
    end)
end
