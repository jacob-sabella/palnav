-- edit.lua: move and resize the map with the mouse.
--
-- F7 shows the cursor and puts the input mode in "game and UI", so mouse
-- look stops while the cursor is free. The map's area becomes a transparent
-- UMG Button: it swallows the click, so dragging the map never swings your
-- weapon, and Button:IsPressed() is polled each tick to drive the drag.
-- A second, smaller button is the resize grip. On release the map snaps to
-- whichever screen corner is nearest, so it stays put at any resolution.

local guard  = require("guard")
local render = require("render")

local M = { active = false }

local drag = nil  -- the drag in progress: { mode, mx, my, x, y, size, ... }
local nudgeIn = 0  -- frames until the post-release cursor nudge
function M.dragging() return drag ~= nil end

local wll, wbl
local function lib()
    if not guard.alive(wll) then wll = guard.get(StaticFindObject, "/Script/UMG.Default__WidgetLayoutLibrary") end
    if not guard.alive(wbl) then wbl = guard.get(StaticFindObject, "/Script/UMG.Default__WidgetBlueprintLibrary") end
    return wll, wbl
end

local function rMouse(l, w) local v = l:GetMousePositionOnViewport(w); return v.X, v.Y end
local function rViewSize(l, w) local v = l:GetViewportSize(w); return v.X, v.Y end
local function rViewScale(l, w) return l:GetViewportScale(w) end
local function rWorld(pc) return pc:GetWorld() end

local function mouse(pc)
    local l = lib()
    local w = guard.get(rWorld, pc)
    if not (l and w) then return nil end
    local ok, x, y = pcall(rMouse, l, w)
    if ok and type(x) == "number" then return x, y end
    return nil
end

-- viewport size in UI units (the same units as slot positions)
local function viewport(pc)
    local l = lib()
    local w = guard.get(rWorld, pc)
    if not (l and w) then return nil end
    local ok, x, y = pcall(rViewSize, l, w)
    local sc = guard.get(rViewScale, l, w)
    if ok and type(x) == "number" and type(sc) == "number" and sc > 0 then
        return x / sc, y / sc
    end
    return nil
end

-- Explicit control: while a PalNav screen is open the input mode is UI
-- only, with keyboard focus on PalNav's widget. The game receives no mouse
-- or keyboard input at all, so the first click lands on PalNav rather than
-- on the game, and nothing reaches your character. UE4SS key binds (F6-F11)
-- are read below the game's input and keep working.
local focusWidget = nil

M.holding = false   -- PalNav has taken the game's input

local function cursor(pc, on, flush)
    M.holding = on
    pcall(function() pc.bShowMouseCursor = on end)
    local _, b = lib()
    if not b then return end
    if on then
        local w = focusWidget
        if w and not guard.alive(w) then w = nil end
        if w then pcall(function() w.bIsFocusable = true end) end
        local ok, err = pcall(function() b:SetInputMode_UIOnlyEx(pc, w, 0, flush ~= false) end)
        if not ok then
            guard.log("SetInputMode_UIOnlyEx failed: " .. tostring(err))
            pcall(function() b:SetInputMode_GameAndUIEx(pc, w, 0, false, true) end)
        end
        if w then pcall(function() w:SetUserFocus(pc) end) end
    else
        -- give everything back. UE5's SetInputMode_GameOnly takes a second
        -- argument (flush input); called with one it fails, which once left
        -- the game with no input at all. Each step is checked and logged.
        local ok, err = pcall(function() b:SetInputMode_GameOnly(pc, true) end)
        if not ok then
            guard.log("SetInputMode_GameOnly failed: " .. tostring(err))
            ok = pcall(function() b:SetInputMode_GameAndUIEx(pc, nil, 0, false, true) end)
                or pcall(function() b:SetInputMode_GameAndUIEx(pc, nil, 0, false) end)
            if not ok then guard.log("could not hand input back to the game") end
        end
        pcall(function() b:SetFocusToGameViewport() end)
        pcall(function() pc:ResetIgnoreInputFlags() end)
        pcall(function() pc:SetShowMouseCursor(false) end)
        -- The engine only redraws the cursor on the next mouse event, so
        -- the arrow could stay on screen after closing. A one-pixel nudge
        -- a couple of frames later (once the input mode has applied) makes
        -- the game look again and hide it.
        nudgeIn = 2
    end
end

-- called every tick from main; does nothing unless a hand-back just happened
function M.afterRelease(pc)
    if nudgeIn <= 0 or pc == nil then return end
    nudgeIn = nudgeIn - 1
    if nudgeIn > 0 then return end
    pcall(function() pc.bShowMouseCursor = false end)
    -- centre of the screen in pixels: where a captured mouse sits anyway
    local okv, vs = pcall(function()
        local l = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
        return l:GetViewportSize(pc)
    end)
    if okv and vs and vs.X and vs.X > 0 then
        local cx, cy = math.floor(vs.X / 2), math.floor(vs.Y / 2)
        pcall(function() pc:SetMouseLocation(cx + 1, cy) end)
        pcall(function() pc:SetMouseLocation(cx, cy) end)
    end
end

-- which widget takes keyboard focus while a PalNav screen is open
function M.setFocus(w) focusWidget = w end

-- the game sometimes resets the input mode (menus, prompts); put ours back
local reassertAt = 0
-- Only when the game has actually taken input back (its cursor went away),
-- and never mid-drag: re-applying focus makes Slate drop the mouse capture,
-- which is what used to end drags after half a second.
function M.reassert(pc, now)
    if pc == nil or now < reassertAt or drag ~= nil then return end
    reassertAt = now + 0.5
    local ok, shown = pcall(function() return pc.bShowMouseCursor end)
    if ok and shown == true then return end
    cursor(pc, true, false)
end

-- top-left of the map in viewport UI units
local function topLeft(cfg, vw, vh)
    local a = render.ANCHOR[cfg.corner]
    local x = a[1] == 0 and cfg.offsetX or (vw - cfg.offsetX - cfg.size)
    local y = a[2] == 0 and cfg.offsetY or (vh - cfg.offsetY - cfg.size)
    return x, y
end

-- store a top-left position as corner + offsets, choosing the nearest corner
local function setTopLeft(cfg, x, y, vw, vh)
    local cx, cy = x + cfg.size / 2, y + cfg.size / 2
    local right, bottom = cx > vw / 2, cy > vh / 2
    cfg.corner = (bottom and "B" or "T") .. (right and "R" or "L")
    cfg.offsetX = math.floor(math.max(0, right and (vw - x - cfg.size) or x) + 0.5)
    cfg.offsetY = math.floor(math.max(0, bottom and (vh - y - cfg.size) or y) + 0.5)
end


local function shareEditing(on)
    if ModRef then pcall(function() ModRef:SetSharedVariable("PalNav.Editing", on) end) end
end

-- the cursor for other mouse-driven screens (the settings panel); shares
-- the same flag so a hot reload gives the mouse back
function M.cursor(pc, on)
    shareEditing(on)
    if pc then cursor(pc, on, true) end
end

-- after a hot reload in edit mode, give the mouse back to the game
function M.recover(pc)
    if not ModRef or pc == nil then return end
    local ok, on = pcall(function() return ModRef:GetSharedVariable("PalNav.Editing") end)
    if ok and on == true then cursor(pc, false) end
    shareEditing(false)
end

function M.enter(pc, cfg)
    shareEditing(true)
    M.active = true
    drag = nil
    render.setEditing(true, cfg)
    focusWidget = render.state.widget
    cursor(pc, true, true)
end

function M.exit(pc, cfg)
    shareEditing(false)
    M.active = false
    drag = nil
    if pc then cursor(pc, false) end
    focusWidget = nil
    render.setEditing(false, cfg)
end

-- returns true when the layout changed this tick
-- A drag ends only after the button has read "not pressed" for a few
-- frames in a row: one missed poll must not drop the map mid-drag.
local RELEASE_FRAMES = 3
local centerWas = false

-- returns true when the layout or view changed this tick
function M.tick(pc, cfg, config)
    if not M.active or pc == nil then return false end
    local panning, sizing, moving, centering = render.buttons()
    local mx, my = mouse(pc)
    local vw, vh = viewport(pc)
    if not (mx and vw) then return false end

    -- CENTER: a click (press, then release) puts you back in the middle
    if centerWas and not centering and drag == nil then
        centerWas = false
        cfg.panX, cfg.panY = 0, 0
        render.showCenter(false)
        return true
    end
    centerWas = centering

    local down = panning or sizing or moving
    if drag == nil then
        if down then
            local x, y = topLeft(cfg, vw, vh)
            drag = { mode = sizing and "size" or (moving and "move" or "pan"),
                     mx = mx, my = my, x = x, y = y, size = cfg.size, corner = cfg.corner,
                     panX = cfg.panX, panY = cfg.panY, up = 0 }
        end
        return false
    end

    if not down then
        drag.up = drag.up + 1
        if drag.up < RELEASE_FRAMES then return false end
        local mode = drag.mode
        drag = nil
        if mode == "move" then
            -- released: snap to the nearest corner and keep it
            local x, y = topLeft(cfg, vw, vh)
            setTopLeft(cfg, x, y, vw, vh)
        end
        return true
    end
    drag.up = 0

    local dx, dy = mx - drag.mx, my - drag.my
    if drag.mode == "move" then
        local x = math.max(0, math.min(vw - cfg.size, drag.x + dx))
        local y = math.max(0, math.min(vh - cfg.size, drag.y + dy))
        -- keep the drag-start corner while dragging so nothing jumps
        cfg.corner = drag.corner
        local a = render.ANCHOR[cfg.corner]
        cfg.offsetX = a[1] == 0 and x or (vw - x - cfg.size)
        cfg.offsetY = a[2] == 0 and y or (vh - y - cfg.size)
    elseif drag.mode == "pan" then
        -- the map follows the cursor; you end up off-centre, which stays
        local r = render.radius(cfg)
        cfg.panX = drag.panX + dx / r
        cfg.panY = drag.panY + dy / r
        config.clamp()
        render.showCenter(cfg.panX ~= 0 or cfg.panY ~= 0)
    else
        -- grow away from the anchored corner
        local a = render.ANCHOR[drag.corner]
        local sx = a[1] == 0 and 1 or -1
        local sy = a[2] == 0 and 1 or -1
        cfg.size = drag.size + (dx * sx + dy * sy) / 2
        config.clamp()
        cfg.size = math.floor(cfg.size + 0.5)
    end
    return true
end

-- cursor for the hover tooltip: map-local and viewport positions, or nil
-- while dragging (a tooltip under a moving map is just noise)
function M.hoverPoint(pc, cfg)
    if not M.active or drag ~= nil or pc == nil then return nil end
    local mx, my = mouse(pc)
    local vw, vh = viewport(pc)
    if not (mx and vw) then return nil end
    local x, y = topLeft(cfg, vw, vh)
    local lx, ly = mx - x, my - y
    if lx < -20 or ly < -20 or lx > cfg.size + 20 or ly > cfg.size + 20 then return nil end
    return lx, ly, mx, my, vw, vh
end

-- scroll wheel, read from the controller's input state each tick
local KEY_UP, KEY_DOWN
local function rJust(pc, k) return pc:WasInputKeyJustPressed(k) end

function M.wheel(pc)
    if pc == nil then return 0 end
    if KEY_UP == nil then
        KEY_UP = { KeyName = FName("MouseScrollUp") }
        KEY_DOWN = { KeyName = FName("MouseScrollDown") }
    end
    if guard.get(rJust, pc, KEY_UP) == true then return 1 end
    if guard.get(rJust, pc, KEY_DOWN) == true then return -1 end
    return 0
end

return M
