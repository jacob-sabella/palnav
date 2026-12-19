-- uistate.lua: is the game showing gameplay, or a full-screen menu?
--
-- Palworld pushes its screens (Esc menu, world map, inventory, settings,
-- dialogs...) onto CommonUI widget stacks (PalActivatableWidgetContainer,
-- a CommonActivatableWidgetContainerBase). Each stack's DisplayedWidget is
-- the screen on top of it, or nothing.
--
-- The minimap shows only when every displayed screen is either
--   * part of normal gameplay: learned by watching which screens are up
--     while the mouse cursor is hidden (no menu shows the cursor off), or
--   * the Esc menu itself (its class name has "Esc" or "Pause" in it).
-- Anything else hides it. Each screen class seen is logged once, so the
-- rules can be checked against the UE4SS log.
--
-- Cost: one FindAllOf every 3 s; between those, one property read per
-- stack (a handful) every 0.15 s.

local guard = require("guard")

local M = { menu = false, top = nil }

local stacks, stacksAt = {}, -100
local nextCheck = 0
local learned = {}     -- class name -> true: seen during plain gameplay
local pending = {}     -- class name -> since when it is up with no cursor
local logged = {}

local function rDisplayed(c) return c.DisplayedWidget end
local function rClassName(o) return o:GetClass():GetFName():ToString() end
local function rCursor(pc) return pc.bShowMouseCursor end

local ESC = { "Esc", "Pause" }

local function isEscMenu(name)
    for _, k in ipairs(ESC) do
        if name:find(k, 1, true) then return true end
    end
    return false
end

local function refreshStacks(now)
    stacksAt = now
    stacks = {}
    local list = guard.get(FindAllOf, "CommonActivatableWidgetContainerBase")
    if type(list) ~= "table" then return end
    for _, c in ipairs(list) do
        if guard.alive(c) then
            local ok, n = pcall(function() return c:GetFName():ToString() end)
            if not (ok and n and n:sub(1, 9) == "Default__") then stacks[#stacks + 1] = c end
        end
    end
end

-- pc: the local player controller (read only); ownWidgetsOpen: PalNav's
-- own panel or edit mode is up (they show the cursor too)
function M.update(now, pc, ownWidgetsOpen)
    if now < nextCheck then return M.menu end
    nextCheck = now + 0.15
    if now - stacksAt > 3.0 then refreshStacks(now) end

    local cursor = false
    if pc then
        local ok, v = pcall(rCursor, pc)
        cursor = ok and v == true and not ownWidgetsOpen
    end

    local menu, top = false, nil
    local seenNow = {}
    for _, c in ipairs(stacks) do
        if guard.alive(c) then
            local ok, w = pcall(rDisplayed, c)
            if ok and w ~= nil and guard.alive(w) then
                local okn, name = pcall(rClassName, w)
                if okn and name then
                    if not logged[name] then
                        logged[name] = true
                        guard.log(string.format("screen seen: %s (cursor %s)", name, tostring(cursor)))
                    end
                    -- up for a full second with no cursor: part of gameplay
                    -- (a menu can be on screen a frame before its cursor)
                    if not cursor and not ownWidgetsOpen then
                        pending[name] = pending[name] or now
                        if now - pending[name] >= 1.0 and not learned[name] then
                            learned[name] = true
                            guard.log("gameplay screen: " .. name)
                        end
                    else
                        pending[name] = nil
                    end
                    seenNow[name] = true
                    -- an unknown screen hides the map only with the cursor
                    -- up (every menu shows it), so the gameplay HUD never
                    -- blinks the map while it is being learned
                    if cursor and not learned[name] and not isEscMenu(name) then
                        menu, top = true, name
                    end
                end
            end
        end
    end
    for name in pairs(pending) do
        if not seenNow[name] then pending[name] = nil end
    end
    if menu ~= M.menu then
        guard.log(menu and ("minimap hidden for " .. tostring(top)) or "minimap back")
    end
    M.menu, M.top = menu, top
    return menu
end

-- -------------------------------------------------------------------
-- loading screens: the game uses CommonLoadingScreen, whose manager (a
-- game-instance subsystem, alive for the whole session) says whether a
-- loading screen is up. One call every 0.15 s.
-- -------------------------------------------------------------------
local mgr, mgrAt = nil, -100
local loadNext = 0
local loadWarned = false
local function rLoading(m) return m:GetLoadingScreenDisplayStatus() end

function M.loading(now)
    if now < loadNext then return M.isLoading end
    loadNext = now + 0.15
    if not (mgr and guard.alive(mgr)) then
        mgr = nil
        if now - mgrAt < 5.0 then M.isLoading = false; return false end
        mgrAt = now
        mgr = guard.get(FindFirstOf, "LoadingScreenManager")
        if not (mgr and guard.alive(mgr)) then mgr = nil; M.isLoading = false; return false end
    end
    local ok, v = pcall(rLoading, mgr)
    if not ok then
        if not loadWarned then
            loadWarned = true
            guard.log("loading screen status not readable: " .. tostring(v))
        end
        M.isLoading = false
        return false
    end
    local on = v == true
    if on ~= (M.isLoading or false) then
        guard.log(on and "loading screen: minimap hidden" or "loading screen gone")
    end
    M.isLoading = on
    return on
end

function M.reset()
    stacks, stacksAt, nextCheck = {}, -100, 0
    M.menu, M.top = false, nil
    mgr, mgrAt, loadNext, M.isLoading = nil, -100, 0, false
end

return M
