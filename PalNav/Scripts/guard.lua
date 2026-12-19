-- guard.lua: error containment and logging.
--
-- pcall only catches Lua errors. It cannot catch a native access violation
-- from reading a UObject the engine already freed. PalNav avoids that by
-- design: it never keeps a reference to a world actor past the tick that
-- found it. Only plain numbers and strings are stored between ticks.

local M = {}

local PREFIX = "[PalNav] "

function M.log(msg)
    pcall(print, PREFIX .. tostring(msg) .. "\n")
end

local function traceback(err)
    if debug and debug.traceback then
        local ok, tb = pcall(debug.traceback, tostring(err), 2)
        if ok then return tb end
    end
    return tostring(err)
end

-- Repeat suppression, so a broken periodic task cannot flood UE4SS.log.
local seen = {}
local REPEAT_SECONDS = 60

local function report(label, err)
    local now = os.clock()
    local s = seen[label]
    if not s then
        seen[label] = { n = 0, at = now }
        M.log("error in " .. label .. " (handled): " .. tostring(err))
        return
    end
    s.n = s.n + 1
    if now - s.at >= REPEAT_SECONDS then
        M.log(string.format("error in %s (handled) x%d: %s", label, s.n, tostring(err)))
        s.n, s.at = 0, now
    end
end

-- try(label, fn, ...) -> ok, a, b, c
function M.try(label, fn, ...)
    local ok, a, b, c = xpcall(fn, traceback, ...)
    if not ok then
        report(label, a)
        return false
    end
    return true, a, b, c
end

-- Quiet read: value or nil. For reflection calls that are expected to
-- fail now and then. Pass arguments instead of closing over them so hot
-- paths do not allocate a closure per call.
function M.get(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function isValid(o) return o:IsValid() end

function M.alive(o)
    if o == nil then return false end
    local ok, v = pcall(isValid, o)
    return ok and v == true
end

return M
