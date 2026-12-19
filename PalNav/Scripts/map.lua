-- map.lua: world coordinates -> world map texture coordinates.
--
-- Bounds are the main island rectangle the game stretches T_WorldMap over,
-- from DT_WorldMapUIData (PalWorldMapUIDataTableRow), as decoded by the MIT
-- licensed PalMiniMap project. The span is an exact square, which is the
-- self-check. calibrate() re-reads them from the game's own map widget
-- (WBP_Map_Body_C) when it exists, in case an update moves the world.
--
-- Orientation: image right = +world Y, image up = +world X. So a UE yaw of
-- 0 points up the map and 90 points right: yaw is a clockwise screen angle.

local guard = require("guard")

local M = {}

M.texture = "/Game/Pal/Texture/UI/Map/T_WorldMap.T_WorldMap"

M.main = {
    minX = -1099400.0, minY = -724400.0,
    maxX =   349400.0, maxY =  724400.0,
}

function M.span()
    return M.main.maxX - M.main.minX
end

function M.inside(x, y)
    local r = M.main
    return x >= r.minX and x <= r.maxX and y >= r.minY and y <= r.maxY
end

-- normalised 0..1 position on the texture, origin top-left
function M.toUV(x, y)
    local r = M.main
    local u = (y - r.minY) / (r.maxY - r.minY)
    local v = 1.0 - (x - r.minX) / (r.maxX - r.minX)
    return u, v
end

-- offset of world point (x, y) from the player (px, py) in screen units,
-- before any rotation; scale is screen units per world unit
function M.delta(x, y, px, py, scale)
    return (y - py) * scale, (px - x) * scale
end

-- clockwise rotation in screen space (y grows downward)
function M.rotate(dx, dy, deg)
    if deg == 0 then return dx, dy end
    local a = math.rad(deg)
    local c, s = math.cos(a), math.sin(a)
    return dx * c - dy * s, dx * s + dy * c
end

-- -------------------------------------------------------------------
-- calibration from the game's map widget, best effort
-- -------------------------------------------------------------------
local tries, nextTry, done = 0, 0, false

local function readVec(w, name)
    local v = w[name]
    return v.X, v.Y
end

function M.calibrate(now)
    if done or tries >= 10 or now < nextTry then return end
    tries = tries + 1
    nextTry = now + 30
    local list = guard.get(FindAllOf, "WBP_Map_Body_C")
    if type(list) ~= "table" then return end
    for _, w in ipairs(list) do
        if guard.alive(w) then
            local ok1, ax, ay = pcall(readVec, w, "landScapeRealPositionMin")
            local ok2, bx, by = pcall(readVec, w, "landScapeRealPositionMax")
            if ok1 and ok2 and type(ax) == "number" and type(bx) == "number"
               and bx > ax and by > ay then
                local r = M.main
                if math.abs(r.minX - ax) > 1 or math.abs(r.maxX - bx) > 1
                   or math.abs(r.minY - ay) > 1 or math.abs(r.maxY - by) > 1 then
                    guard.log(string.format("map bounds recalibrated: (%.0f, %.0f) .. (%.0f, %.0f)",
                        ax, ay, bx, by))
                    r.minX, r.minY, r.maxX, r.maxY = ax, ay, bx, by
                end
                done = true
                return
            end
        end
    end
end

function M.resetCalibration()
    tries, nextTry, done = 0, 0, false
end

return M
