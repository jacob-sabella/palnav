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
-- loading screens: Palworld's loading screens derive from
-- PalLoadingScreenWidgetBase. A widget counts as up while IsVisible() says
-- so; that is false once the screen is taken down, even before the object
-- itself is garbage-collected. The list is refreshed every 0.5 s and each
-- widget checked every 0.15 s.
-- -------------------------------------------------------------------
local loadList, loadListAt = {}, -100
local loadNext = 0
local loadLogged = {}
local function rVisible(w) return w:IsVisible() end

function M.loading(now)
    if now < loadNext then return M.isLoading end
    loadNext = now + 0.15
    if now - loadListAt > 0.5 then
        loadListAt = now
        local l = guard.get(FindAllOf, "PalLoadingScreenWidgetBase")
        loadList = type(l) == "table" and l or {}
    end
    local on, which = false, nil
    for _, w in ipairs(loadList) do
        if guard.alive(w) then
            local ok, v = pcall(rVisible, w)
            if ok and v == true then
                on = true
                local okn, name = pcall(rClassName, w)
                which = okn and name or "?"
                break
            end
        end
    end
    if on ~= (M.isLoading or false) then
        if on then
            if not loadLogged[which] then
                loadLogged[which] = true
                guard.log("loading screen: " .. tostring(which))
            end
            guard.log("loading screen: minimap hidden")
        else
            guard.log("loading screen gone")
        end
    end
    M.isLoading = on
    return on
end

function M.reset()
    stacks, stacksAt, nextCheck = {}, -100, 0
    M.menu, M.top = false, nil
    loadList, loadListAt, loadNext, M.isLoading = {}, -100, 0, false
end

return M
