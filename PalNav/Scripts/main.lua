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

local VERSION = "0.2.0"

config.load()
local cfg = config.values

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
    local floor = render.minRange(cfg)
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

local function openPanel()
    local pc = currentPC()
    if pc == nil then return end
    if edit.active then edit.exit(pc, cfg) end
    local ok = panel.show(pc, function() return cfg end, {
        close = closePanel,
        edit = function() closePanel(); push("edit") end,
    })
    if ok then
        edit.setFocus(panel.state.widget)
        edit.cursor(pc, true)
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
    local w = edit.wheel(pc)
    if w > 0 then zoom(1 / cfg.zoomStep) elseif w < 0 then zoom(cfg.zoomStep) end
end

-- settings panel: poll its buttons, apply what changed
local function panelStep()
    edit.reassert(currentPC(), os.clock())
    local ch = panel.tick()
    if not ch then return end
    config.clamp()
    if ch.zoom then
        local floor = render.minRange(cfg)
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
        edit.recover(currentPC())
    end

    sources.updatePlayer(now)
    local p = sources.player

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

    local floor = render.minRange(cfg)
    if floor and cfg.range < floor - 0.5 then cfg.range = floor end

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
