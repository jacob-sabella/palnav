-- harness.lua: run PalNav under plain Lua 5.4 against a fake UE4SS/game.
--
-- Usage: lua5.4 tools/harness.lua <deployed Scripts dir>
-- The Scripts dir must sit in a game-like tree:
--   <root>/Mods/NativeMods/UE4SS/Mods/PalNav/Scripts
-- It exercises build, per-frame update, scans, key binds, edit-mode drag,
-- teleport and world change, and reports UObject calls per tick.

local scriptDir = assert(arg[1], "pass the Scripts dir")
package.path = scriptDir .. "/?.lua;" .. package.path

local calls, callLog = 0, {}
local errors = {}

-- ---------------------------------------------------------------
-- fake UObjects
-- ---------------------------------------------------------------
local Obj = {}
local objCount = 0

local function newObj(name, props)
    objCount = objCount + 1
    local o = props or {}
    o.__name = name or ("Obj_" .. objCount)
    o.__valid = true
    return setmetatable(o, Obj)
end

Obj.__index = function(self, k)
    local raw = rawget(Obj, k)
    if raw then return raw end
    -- unknown method: record and succeed
    return function(_, ...)
        calls = calls + 1
        callLog[k] = (callLog[k] or 0) + 1
        return nil
    end
end
function Obj.IsValid(self) return self.__valid end
function Obj.GetFName(self)
    local n = self.__name
    return { ToString = function() return n end }
end
function Obj.IsA(self, c) return self.__classes and self.__classes[c.__name] or false end

-- widgets ----------------------------------------------------------
local Slot = {}
Slot.__index = function(_, k)
    return function() calls = calls + 1; callLog["slot." .. k] = (callLog["slot." .. k] or 0) + 1 end
end
local function newWidget(kind)
    local w = newObj(kind)
    w.__kind = kind
    w.AddChildToCanvas = function(self, child)
        calls = calls + 1
        return setmetatable({}, Slot)
    end
    w.IsPressed = function(self) calls = calls + 1; return self.__pressed == true end
    w.SetVisibility = function(self, v) calls = calls + 1; self.__vis = v end
    w.AddToViewport = function(self, z) self.__z = z end
    w.IsHovered = function(self) calls = calls + 1; return self.__hovered == true end
    w.Font = { Size = 10 }
    return w
end

local classes = {}
local function class(path)
    classes[path] = classes[path] or newObj(path:match("([^.]+)$"), { __path = path })
    return classes[path]
end

-- the game ----------------------------------------------------------
local world = newObj("World")
local pawn = newObj("BP_Player_Female_C_1", { __classes = { PalPlayerCharacter = true } })
local pawnPos = { X = -300000, Y = 100000, Z = 5000 }
pawn.K2_GetActorLocation = function() calls = calls + 1; return pawnPos end
pawn.K2_GetActorRotation = function() calls = calls + 1; return { Yaw = 45 } end

local yaw = 30
local pc = newObj("PalPlayerController_1", { Pawn = pawn, PlayerState = { PlayerUId = { A = 42, B = 0, C = 0, D = 1 } },
    PlayerInput = { EnhancedActionMappings = { ForEach = function(_, fn)
        fn(1, { get = function() return { Key = { KeyName = { ToString = function() return "F11" end } },
                                          Action = { ToString = function() return "IA_Fullscreen" end } } end })
        fn(2, { get = function() return { Key = { KeyName = { ToString = function() return "W" end } } } end })
    end } } })
pc.IsLocalPlayerController = function() return true end
pc.GetControlRotation = function() calls = calls + 1; return { Yaw = yaw } end
pc.GetWorld = function() return world end
pc.WasInputKeyJustPressed = function(_, k) calls = calls + 1; return false end

local PLAYER_NAMES = { BP_Player_Male_C_4 = "Kestrel", BP_Player_Female_C_5 = "Night Owl" }
local function mkChar(name, x, y, cls)
    local c = newObj(name, { __classes = cls or {} })
    if PLAYER_NAMES[name] then
        local n = PLAYER_NAMES[name]
        c.PlayerState = { GetPlayerName = function() calls = calls + 1
            return { ToString = function() return n end } end }
    end
    c.__pos = { X = x, Y = y, Z = 0 }
    c.K2_GetActorLocation = function(self) calls = calls + 1; return self.__pos end
    c.K2_GetActorRotation = function() calls = calls + 1; return { Yaw = 90 } end
    c.IsFriend = function() calls = calls + 1; return false end
    c.GetCharacterParameterComponent = function()
        return { IndividualParameter = { IsRarePal = function() return false end } }
    end
    return c
end

local chars = {
    mkChar("BP_SheepBall_C_1", pawnPos.X + 3000, pawnPos.Y + 2000),
    mkChar("BP_Kitsunebi_C_2", pawnPos.X - 4000, pawnPos.Y + 1000),
    mkChar("BP_Anubis_BOSS_C_3", pawnPos.X + 9000, pawnPos.Y - 9000),
    mkChar("BP_Player_Male_C_4", pawnPos.X + 20000, pawnPos.Y, { PalPlayerCharacter = true }),
    mkChar("BP_Player_Female_C_5", pawnPos.X + 20300, pawnPos.Y + 200, { PalPlayerCharacter = true }),
    mkChar("BP_Merchant_C_5", pawnPos.X + 1000, pawnPos.Y, { PalNPC = true }),
    pawn,
}
for i = 1, 40 do
    chars[#chars + 1] = mkChar("BP_Lamball_C_" .. (100 + i),
        pawnPos.X + math.random(-14000, 14000), pawnPos.Y + math.random(-14000, 14000))
end

local statics = {
    PalLevelObjectUnlockableFastTravelPoint = {
        mkChar("FT_1", pawnPos.X + 5000, pawnPos.Y + 5000),
        mkChar("FT_2", pawnPos.X + 900000, pawnPos.Y),   -- far: pinned or skipped
    },
    BP_DungeonEntrance_Base_C = { mkChar("Dungeon_1", pawnPos.X - 6000, pawnPos.Y + 3000) },
    PalBossTower = { mkChar("Tower_1", pawnPos.X - 50000, pawnPos.Y - 20000) },
    PalBuildObjectBaseCampPoint = { mkChar("Base_1", pawnPos.X + 1500, pawnPos.Y - 1500) },
}

-- location points (the world map's data). Enum values are made up; PalNav
-- must read them from the enum, never assume them.
local LTYPES = { "Undefined", "PointFastTravel", "PointBaseCamp", "CustomMarker",
                 "GuildMarker", "GuildPin", "Oilrig" }
local function mkPoint(name, typeName, x, y)
    local v
    for i, n in ipairs(LTYPES) do if n == typeName then v = (i - 1) * 3 + 7 end end
    local o = newObj(name)
    o.GetType = function() calls = calls + 1; return v end
    o.GetLocation = function() calls = calls + 1; return { X = x, Y = y, Z = 0 } end
    o.GetAddress = function() return 0x10000 + #name * 977 + (x % 9973) end
    o.GetClass = function() return newObj("PalLocationPointStatic") end
    return o
end
local points = {
    mkPoint("LP_FT_1", "PointFastTravel", pawnPos.X + 5000, pawnPos.Y + 5000),
    mkPoint("LP_FT_2", "PointFastTravel", pawnPos.X + 900000, pawnPos.Y),
    mkPoint("LP_Oil", "Oilrig", pawnPos.X, pawnPos.Y + 7000),   -- not shown
}
-- containers as UE4SS hands them to Lua: ForEach with params that :get()
local function param(v) return { get = function() return v end } end
local function tarray(items)
    return { ForEach = function(_, fn) for i, v in ipairs(items) do fn(param(i), param(v)) end end }
end
local function guid(a) return { A = a, B = 0, C = 0, D = 1 } end
local locMgr = newObj("PalLocationManager_0")
locMgr.CustomMarkers = tarray({
    { IconLocation = { X = pawnPos.X + 3000, Y = pawnPos.Y, Z = 0 }, IconType = 0 },
    { IconLocation = { X = pawnPos.X + 900000, Y = pawnPos.Y + 10, Z = 0 }, IconType = 1 },
})
local MY_GUILD_X, MY_BASE_X = pawnPos.X - 4000, pawnPos.X + 1500
local myGuildObj = newObj("PalGroupGuild_0")
myGuildObj.ID = guid(7)
myGuildObj.GuildMarkers = tarray({
    { MarkerID = guid(1), IconLocation = { X = pawnPos.X - 4000, Y = pawnPos.Y + 1000 }, IconType = 0 },
})
local otherGuildObj = newObj("PalGroupGuild_1")
otherGuildObj.GuildMarkers = tarray({
    { MarkerID = guid(2), IconLocation = { X = pawnPos.X + 100, Y = pawnPos.Y + 100 }, IconType = 0 },
})
local guildInfos = {
    newObj("PalGuildInfo_1", { GroupId = guid(8), PlayerUIds = tarray({ guid(99) }), Guild = otherGuildObj }),
    newObj("PalGuildInfo_0", { GroupId = guid(7), PlayerUIds = tarray({ guid(42) }), Guild = myGuildObj }),
}
local baseModels = {
    newObj("BaseCampModel_0", { Transform = { Translation = { X = pawnPos.X + 1500, Y = pawnPos.Y - 1500 } },
                                GroupIdBelongTo = guid(7) }),
    newObj("BaseCampModel_1", { Transform = { Translation = { X = pawnPos.X + 2500, Y = pawnPos.Y } },
                                GroupIdBelongTo = guid(8) }),   -- someone else's
}
local ltypeEnum = newObj("EPalLocationType")
ltypeEnum.ForEachName = function(_, fn)
    for i, n in ipairs(LTYPES) do
        fn({ ToString = function() return "EPalLocationType::" .. n end }, (i - 1) * 3 + 7)
    end
end

-- libraries
local wbl = newObj("Default__WidgetBlueprintLibrary")
-- input modes, strict about argument counts like UE4SS calling UE5
inputMode = "game"
local function need(n, ...)
    if select("#", ...) < n then error("UFunction called with too few parameters") end
end
wbl.SetInputMode_GameOnly = function(self, ...) need(2, ...); inputMode = "game" end
wbl.SetInputMode_UIOnlyEx = function(self, ...) need(4, ...); inputMode = "ui" end
wbl.SetInputMode_GameAndUIEx = function(self, ...) need(5, ...); inputMode = "gameandui" end

-- the game's screen stacks: the gameplay HUD, and a menu layer
local function screen(name)
    return newObj(name .. "_0", { GetClass = function() return newObj(name) end })
end
local hudStack = newObj("HUDLayer", { DisplayedWidget = screen("WBP_IngameHUD_C") })
local menuStack = newObj("MenuLayer", { DisplayedWidget = nil })
wbl.Create = function(_, w, c, owner)
    local uw = newWidget("UserWidget")
    uw.WidgetTree = newObj("WidgetTree")
    return uw
end
local wll = newObj("Default__WidgetLayoutLibrary")
local mouse = { X = 1700, Y = 150 }
wll.GetMousePositionOnViewport = function() calls = calls + 1; return mouse end
wll.GetViewportSize = function() return { X = 3840, Y = 2160 } end
wll.GetViewportScale = function() return 2.0 end
local krl = newObj("Default__KismetRenderingLibrary")
krl.ImportFileAsTexture2D = function(_, w, path)
    local f = io.open(path, "rb")
    if not f then table.insert(errors, "missing icon file " .. path); return nil end
    f:close()
    return newObj("Tex:" .. path)
end

-- engine pieces for the live terrain camera; argument counts are strict,
-- as UE4SS is with real UFunctions (5.1 signatures)
local captureCount, rtMade, camActors = 0, 0, {}
local function strict(n, name, f)
    return function(self, ...)
        calls = calls + 1
        if select("#", ...) ~= n then error(name .. " expects " .. n .. " args, got " .. select("#", ...)) end
        return f(self, ...)
    end
end
krl.CreateRenderTarget2D = strict(6, "CreateRenderTarget2D", function(_, w, x, y)
    rtMade = rtMade + 1
    return newObj("RT_" .. x)
end)
local pixelAlpha = { [7] = 255, [2] = 255 }   -- per capture source
cvars = { ["r.PostProcessing.PropagateAlpha"] = 0 }
local ksl = newObj("Default__KismetSystemLibrary")
ksl.GetConsoleVariableIntValue = function(_, name) calls = calls + 1; return cvars[name] or 0 end
ksl.ExecuteConsoleCommand = strict(3, "ExecuteConsoleCommand", function(_, w, cmd)
    local k, v = cmd:match("^(%S+)%s+(%-?%d+)$")
    if k then cvars[k] = tonumber(v) end
end)
krl.ReadRenderTargetPixel = strict(4, "ReadRenderTargetPixel", function()
    local src = camActors[#camActors] and camActors[#camActors].CaptureComponent2D.CaptureSource
    -- like the real engine: no alpha unless post-processing keeps it
    local a = cvars["r.PostProcessing.PropagateAlpha"] == 1 and (pixelAlpha[src] or 255) or 0
    return { R = 90, G = 120, B = 80, A = a }
end)
local gstat = newObj("Default__GameplayStatics")
gstat.BeginDeferredActorSpawnFromClass = strict(5, "BeginDeferredActorSpawnFromClass", function(_, w, c, tr)
    local comp = newObj("CaptureComponent2D")
    comp.CaptureScene = function() calls = calls + 1; captureCount = captureCount + 1 end
    local a = newObj("SceneCapture2D_" .. (#camActors + 1), { CaptureComponent2D = comp })
    a.K2_DestroyActor = function(self) self.__valid = false end
    a.GetWorld = function() return world end
    camActors[#camActors + 1] = a
    return a
end)
gstat.FinishSpawningActor = strict(2, "FinishSpawningActor", function(_, a) return a end)

-- ---------------------------------------------------------------
-- UE4SS globals
-- ---------------------------------------------------------------
local constructed = 0
function StaticFindObject(path)
    calls = calls + 1
    if path == "/Script/UMG.Default__WidgetBlueprintLibrary" then return wbl end
    if path == "/Script/UMG.Default__WidgetLayoutLibrary" then return wll end
    if path == "/Script/Engine.Default__KismetRenderingLibrary" then return krl end
    if path == "/Script/Engine.Default__GameplayStatics" then return gstat end
    if path == "/Script/Engine.Default__KismetSystemLibrary" then return ksl end
    if path:find("^/Game/") then return newObj("Tex:" .. path) end
    if path == "/Script/Pal.EPalLocationType" then return ltypeEnum end
    return class(path)
end
function StaticConstructObject(c, outer)
    calls = calls + 1
    constructed = constructed + 1
    return newWidget(c.__name)
end
function FindAllOf(name)
    calls = calls + 1
    if name == "PlayerController" then return { pc } end
    if name == "PalCharacter" then return chars end
    if statics[name] then return statics[name] end
    if name == "PalLocationPoint" then return points end
    if name == "CommonActivatableWidgetContainerBase" then return { hudStack, menuStack } end
    if name == "PalLocationManager" then return { locMgr } end
    if name == "PalGuildInfo" then return guildInfos end
    if name == "PalBaseCampModel" then return baseModels end
    return nil
end
function FText(s) return s end
function FName(s) return s end
LoadAsset = function() end

local binds = {}
Key = setmetatable({}, { __index = function(_, k) return k end })
function RegisterKeyBind(k, fn) binds[k] = fn end
local loopFn, loopMs, frameFn
function LoopAsync(ms, fn) loopFn, loopMs = fn, ms end
function LoopInGameThreadAfterFrames(n, fn) frameFn = fn end
function ExecuteInGameThread(fn) fn() end
function RegisterLoadMapPreHook(fn) _G.__loadMapPre = fn end

-- UE4SS shared variables (survive hot reload)
local shared = {}
ModRef = {
    SetSharedVariable = function(_, k, v) shared[k] = v end,
    GetSharedVariable = function(_, k) return shared[k] end,
}

local logLines = {}
local realPrint = print
print = function(s) logLines[#logLines + 1] = s end

-- fake time
local clock = 0
os.clock = function() return clock end

-- class identity for IsA
class("/Script/Pal.PalPlayerCharacter").__name = "PalPlayerCharacter"
class("/Script/Pal.PalNPC").__name = "PalNPC"

-- ---------------------------------------------------------------
-- run
-- ---------------------------------------------------------------
dofile(scriptDir .. "/main.lua")
assert(loopFn, "main.lua did not start a loop")

local function step(n, dt, move)
    for _ = 1, n do
        clock = clock + (dt or 0.033)
        if move then
            pawnPos.X = pawnPos.X + 30
            yaw = (yaw + 2) % 360
            for _, c in ipairs(chars) do
                if c ~= pawn then c.__pos.X = c.__pos.X + math.random(-40, 40) end
            end
        end
        loopFn()
        if frameFn then frameFn() end
    end
end

local render = require("render")
local sources = require("sources")
local config = require("config")

-- warm up: build + scans
step(90, 0.033, true)  -- two slow-path scans (1.5 s apart) settle the pals
assert(render.state.built, "widget was not built")
assert(#sources.pals >= 3, "expected pals on the map, got " .. #sources.pals)
assert(#sources.players == 2, "expected two other players, got " .. #sources.players)
do
    local named = {}
    for _, q in ipairs(sources.players) do if q.name then named[q.name] = true end end
    assert(named.Kestrel and named["Night Owl"], "player names should be read")
end
local kinds = {}
for _, q in ipairs(sources.pals) do kinds[q.kind] = (kinds[q.kind] or 0) + 1 end
assert(kinds.alpha == 1, "alpha pal not classified")
assert(sources.pointsOk == true, "location point types should be readable")
assert(sources.static.travel and #sources.static.travel == 2, "fast travel points missing")
assert(sources.static.base and #sources.static.base == 1, "base missing")
assert(sources.static.custom and #sources.static.custom == 2, "custom markers missing")
assert(sources.static.guild and #sources.static.guild == 1, "guild marker missing")
assert(sources.static.guild[1].x == MY_GUILD_X, "showed another guild's marker")
assert(sources.static.base[1].x == MY_BASE_X, "showed another guild's base")
assert(not sources.static.enemyCamp, "enemy camps are off by default")
-- the far custom marker (9 km) is pinned to the rim with its distance;
-- the far fast travel point (range 600 m) is not drawn at all
do
    local shown = {}
    for _, l in ipairs(render.state.labels) do
        if l.on then shown[#shown + 1] = l.txt end
    end
    local iconSeen = {}
    for _, e in ipairs(render.state.pool) do
        if e.on and e.fg.tex then
            local n = e.fg.tex.__name or ""
            local k = n:match("T_icon_compass_(%d%d)")
            if k then iconSeen[k] = true end
        end
    end
    assert(iconSeen["00"] and iconSeen["01"], "custom markers should use their in-game icons")
    assert(#shown == 1 and shown[1] == "9.0km",
        "expected one rim label '9.0km', got: " .. table.concat(shown, ", "))
    io.stderr:write("rim labels: ", table.concat(shown, ", "), "\n")
end
local built = constructed

-- steady state: measure calls per tick while walking and turning
calls = 0
for k in pairs(callLog) do callLog[k] = nil end
local N = 300
step(N, 0.033, true)
local perTick = calls / N

-- standing still: everything cached should go quiet (pals still drift)
for _, c in ipairs(chars) do c.__moving = false end
calls = 0
for k in pairs(callLog) do callLog[k] = nil end
local S0 = 0
clock = clock + 1
for _ = 1, 100 do clock = clock + 0.033; loopFn() end
local stillPerTick = calls / 100
assert(stillPerTick < 15, string.format("standing still should be quiet, got %.1f calls/tick (rebuild loop?)", stillPerTick))
if os.getenv("PALNAV_DEBUG_CALLS") then
    local top = {}
    for k, v in pairs(callLog) do top[#top + 1] = { k, v } end
    table.sort(top, function(a, b) return a[2] > b[2] end)
    for i = 1, math.min(12, #top) do io.stderr:write(string.format("STILL %-30s %d\n", top[i][1], top[i][2])) end
end

-- keys
binds.PAGE_UP(); binds.PAGE_UP(); binds.F8(); binds.F9()
step(5)
assert(config.values.shape == "square", "F9 did not switch shape")
step(80) -- rebuild happens within 2 s
assert(render.state.built and render.state.shape == "square", "square rebuild failed")
binds.F9(); step(80)
assert(render.state.shape == "round", "round rebuild failed")

-- edit mode: drag the map from the top right to the bottom left
binds.F7(); step(2)
assert(require("edit").active, "edit mode did not start")
assert(render.state.widget.__vis == 4, "edit mode: widget must let children take the mouse, vis=" .. tostring(render.state.widget.__vis))
assert(render.state.widget.__z == 100, "edit mode: widget must sit above the HUD")
assert(render.state.moveBtn.w.__vis == 0, "edit mode: move button must be hit-testable")
-- player names: two players close together get two letters each; the
-- compass shows them with names and distances
do
    local c = config.values
    local r0 = c.range
    c.range = 400; step(3)
    local shown = {}
    for _, l in ipairs(render.state.names) do
        if l.on then shown[#shown + 1] = l.txt end
    end
    table.sort(shown)
    io.stderr:write("names: ", table.concat(shown, ", "), "\n")
    assert(#shown == 2 and shown[1] == "Ke" and shown[2] == "NO",
        "crowded players should get short names, got " .. table.concat(shown, ","))
    local comp = {}
    for _, e in ipairs(render.state.compass) do
        if e.on then comp[#comp + 1] = e.txt.txt end
    end
    io.stderr:write("compass: ", table.concat(comp, " | "):gsub("\n", " "), "\n")
    assert(#comp == 2 and table.concat(comp):find("Ke", 1, true), "compass should list both players")
    c.playerNames, c.compassPlayers = false, false; step(2)
    for _, l in ipairs(render.state.names) do assert(not l.on, "names off: labels should hide") end
    for _, e in ipairs(render.state.compass) do assert(not e.on, "compass off: marks should hide") end
    c.playerNames, c.compassPlayers = true, true
    c.range = r0; step(2)
end

-- hover: point at a drawn icon, the tooltip lists it
do
    step(3)
    local hl, hn = render.hitList()
    assert(hn > 0, "edit mode should record drawn icons for hovering")
    local target
    for i = 1, hn do if hl[i].id == "base" then target = hl[i] end end
    target = target or hl[1]
    local c = config.values
    local vw, vh = 1920, 1080
    local a = render.ANCHOR[c.corner]
    local x0 = a[1] == 0 and c.offsetX or (vw - c.offsetX - c.size)
    local y0 = a[2] == 0 and c.offsetY or (vh - c.offsetY - c.size)
    local sx, sy = mouse.X, mouse.Y
    mouse.X, mouse.Y = x0 + target.x + 2, y0 + target.y - 1   -- UI units, just off centre
    step(2)
    local tip = render.state.tip
    assert(tip and tip.vis ~= 1 and render.state.tipOn, "tooltip should show over an icon")
    local lines = {}
    for _, l in ipairs(render.state.tipLines) do
        if l.vis ~= 1 and l.txt then lines[#lines + 1] = l.txt end
    end
    local all = table.concat(lines, " | ")
    io.stderr:write("tooltip: ", all, "\n")
    local want = require("markers").BY_ID[target.id].name:gsub("s$", "")
    assert(all:find(want, 1, true), "tooltip should name what is under the cursor, got: " .. all)
    mouse.X, mouse.Y = 10, 1000
    step(2)
    assert(not render.state.tipOn, "tooltip should hide away from icons")
    mouse.X, mouse.Y = sx, sy
end
-- move with the MOVE handle; one missed poll mid-drag must not drop it
local bar = render.state.barBtn.w
assert(bar.__vis == 0, "MOVE handle should be clickable in edit mode")
bar.__pressed = true
mouse.X, mouse.Y = 1700, 150; step(1)
mouse.X, mouse.Y = 900, 500; step(2)
bar.__pressed = false; step(1)          -- a single dropped frame
bar.__pressed = true
mouse.X, mouse.Y = 300, 900; step(3)
assert(require("edit").dragging(), "drag should survive one missed frame")
bar.__pressed = false; step(4)
assert(config.values.corner == "BL", "snap expected BL, got " .. config.values.corner)

-- pan: dragging the map body offsets the view and keeps it
local ox, oy = config.values.offsetX, config.values.offsetY
local body = render.state.moveBtn.w
body.__pressed = true
mouse.X, mouse.Y = 400, 800; step(1)
mouse.X, mouse.Y = 460, 800; step(3)
body.__pressed = false; step(4)
assert(config.values.panX > 0.1, "dragging the map should pan it, panX=" .. config.values.panX)
assert(config.values.offsetX == ox and config.values.offsetY == oy, "panning must not move the widget")
assert(render.state.centerBtn.vis == 0, "CENTER should appear once panned")
step(30, 0.033, true)   -- walking: the pan stays
assert(config.values.panX > 0.1, "pan should stay while you move")
-- CENTER click recentres
local cb = render.state.centerBtn.w
cb.__pressed = true; step(1); cb.__pressed = false; step(2)
assert(config.values.panX == 0 and config.values.panY == 0, "CENTER should recentre")
-- pan again and keep it through leaving edit mode
body.__pressed = true
mouse.X, mouse.Y = 400, 800; step(1)
mouse.X, mouse.Y = 400, 860; step(3)
body.__pressed = false; step(4)
local keptY = config.values.panY
-- resize with the grip
local before = config.values.size
render.state.gripBtn.w.__pressed = true
mouse.X, mouse.Y = 500, 900; step(1)
mouse.X, mouse.Y = 560, 840; step(2)
render.state.gripBtn.w.__pressed = false; step(4)
binds.F7(); step(2)
assert(not require("edit").active, "edit mode did not end")
assert(config.values.panY == keptY and keptY > 0.1, "pan should be kept after edit mode")
assert(render.state.widget.__vis == 3, "after editing the widget must ignore the mouse again")
assert(render.state.widget.__z == -10, "after editing the widget must go back under the HUD")

-- teleport: caches cleared, scans paused, then refilled
pawnPos.X = pawnPos.X + 200000
step(2)
assert(#sources.pals == 0, "pals should be cleared on teleport")
step(200, 0.033)

-- world change
_G.__loadMapPre()
assert(not render.state.built, "widget should be gone after world change")
step(100)
assert(render.state.built, "widget should rebuild after world change")

-- pawn lost (loading screen) for a while
pc.Pawn = nil
step(200)
pc.Pawn = pawn
step(100)
assert(render.state.built, "widget should come back after the pawn returns")

-- settings panel (F11): open, click real buttons, close
do
    local panel = require("panel")
    callLog.SetInputMode_UIOnlyEx, callLog.SetUserFocus = 0, 0
    binds.F11(); step(2)
    assert(panel.open, "F11 did not open the settings panel")
    assert(inputMode == "ui", "panel must take UI-only input, is " .. inputMode)
    assert((callLog.SetUserFocus or 0) > 0, "panel must take keyboard focus")
    local P = panel.state
    local function click(i)
        local b = P.buttons[i].w
        b.__pressed = true; step(1)
        b.__pressed = false; b.__hovered = true; step(1)
        b.__hovered = false
    end
    -- buttons: move, close, 6 steppers (x2), shape (x2), rotate, menus = 18,
    -- names 19, compass 20, camera toggle 21, look 22-23, detail 24-26;
    -- then seven per marker type in markers.LIST order
    local LIST = require("markers").LIST
    local function markerBtn(id, which)
        for k, c in ipairs(LIST) do
            if c.id == id then return 26 + (k - 1) * 7 + which end
        end
    end
    local cfgv = function() return require("config").values end
    assert(cfgv().markers.custom.show == true)
    click(markerBtn("custom", 1))
    assert(cfgv().markers.custom.show == false, "show toggle did not turn custom markers off")
    step(40)
    assert(not sources.static.custom, "hidden custom markers still read")
    assert(cfgv().markers.travel.range == 600)
    click(markerBtn("travel", 3))
    assert(cfgv().markers.travel.range == 800, "range + should step 600 -> 800, got " .. cfgv().markers.travel.range)
    -- a press dragged off the button is not a click
    local b = P.buttons[markerBtn("travel", 3)].w
    b.__pressed = true; step(1); b.__pressed = false; step(1)
    assert(cfgv().markers.travel.range == 800, "a release off the button must not click")
    local before = cfgv().size
    click(4)   -- map size +
    assert(cfgv().size == before + 20, "map size + did not apply")
    local sz0 = cfgv().markers.custom.size
    click(markerBtn("custom", 7))
    assert(cfgv().markers.custom.size > sz0, "marker size + did not apply")
    assert(inputMode == "ui", "panel open: input should be UI only, is " .. inputMode)
    click(2)   -- close
    assert(not panel.open, "Close did not close the panel")
    assert(inputMode == "game", "closing the panel must give input back to the game, is " .. inputMode)
    assert(not require("edit").holding, "input still marked as held after closing")
    local f = io.open(require("config").path); local txt = f:read("a"); f:close()
    assert(txt:find("travel%s*= { show = true , range = 800"), "panel change not saved")
    assert(txt:find("custom%s*= { show = false"), "custom hide not saved")
    click = nil
    io.stderr:write("panel: ", #P == 0 and "closed" or "?", "\n")
end

-- full-screen menus hide the map; gameplay and the Esc menu show it
do
    local w = render.state.widget
    step(60)   -- the gameplay HUD is learned (up 1 s with no cursor)
    assert(w.__vis ~= 1, "map should show during gameplay")
    menuStack.DisplayedWidget = screen("WBP_WorldMap_C"); pc.bShowMouseCursor = true
    step(10)
    assert(w.__vis == 1, "map should hide while the world map is open")
    menuStack.DisplayedWidget = screen("WBP_EscMenu_C")
    step(10)
    assert(w.__vis ~= 1, "map should show in the Esc menu")
    menuStack.DisplayedWidget = screen("WBP_OptionSettings_C")
    step(10)
    assert(w.__vis == 1, "map should hide in the settings screen")
    menuStack.DisplayedWidget = nil; pc.bShowMouseCursor = false
    step(10)
    assert(w.__vis ~= 1, "map should come back after menus close")
end
do
    local clash = false
    for _, l in ipairs(logLines) do if l:find("KEY CLASH: F11", 1, true) then clash = true end end
    assert(clash, "a game binding on F11 should be reported")
end

-- live terrain camera: off by default; on, it spawns one capture actor,
-- captures on demand only, lets you zoom closer, and goes away when off
do
    local c = config.values
    assert(#camActors == 0, "the camera must not exist while switched off")
    c.liveCamera = true; c.range = 25; config.clamp()
    assert(c.range == 25, "with the camera on, 25 m zoom should be allowed, got " .. c.range)
    local cap0 = captureCount
    step(30, 0.033, true)   -- walking
    assert(#camActors == 1 and camActors[1].__valid, "camera actor should be spawned once")
    assert(captureCount > cap0, "the camera should capture")
    local walking = captureCount - cap0
    assert(cvars["r.PostProcessing.PropagateAlpha"] == 1, "camera on should keep alpha in renders")
    local cam = camActors[1].CaptureComponent2D
    assert(cam.ProjectionType == 1 and cam.bCaptureEveryFrame == false, "camera must be ortho, on demand")
    assert(cam.CaptureSource == 7, "flat look should capture base colour")
    local strip = render.state.strips[1].c
    assert(strip and strip.vis ~= 1, "the camera image should show on the map")
    local s0 = captureCount
    step(60)                -- standing still for 2 s
    io.stderr:write(string.format("camera: %d captures in 1 s walking, %d in 2 s standing\n",
        walking, captureCount - s0))
    assert(captureCount - s0 <= 1, "standing still should not keep capturing")
    -- zoomed out past its range: idle and hidden
    c.range = 900; s0 = captureCount
    step(20)
    assert(captureCount == s0, "zoomed out, the camera should idle")
    assert(strip.vis == 1, "zoomed out, the camera image should hide")
    -- a look that draws transparent falls back to the other one
    c.range = 25
    c.liveCamera = false; step(2); c.liveCamera = true
    pixelAlpha[7] = 0
    step(40, 0.033, true)
    local last = camActors[#camActors]
    assert(last.__valid and last.CaptureComponent2D.CaptureSource == 2,
        "flat drawing transparent should fall back to lit")
    -- both transparent: the camera turns itself off, the floor comes back
    pixelAlpha[2] = 0
    c.liveCamera = false; step(2); c.liveCamera = true
    step(40, 0.033, true)
    assert(not camActors[#camActors].__valid, "both looks transparent: camera should be gone")
    local r0 = c.range
    binds.PAGE_UP(); step(2)
    -- switching off and on retries
    pixelAlpha[7], pixelAlpha[2] = 255, 255
    c.liveCamera = false; step(2); c.liveCamera = true
    step(40, 0.033, true)
    assert(camActors[#camActors].__valid, "toggling the camera should retry after a failure")
    -- switched off: actor destroyed, zoom floor back
    c.liveCamera = false; c.range = 25
    step(3)
    assert(not camActors[#camActors].__valid, "switching off should destroy the camera")
    assert(cvars["r.PostProcessing.PropagateAlpha"] == 0, "camera off should put the setting back")
    config.clamp()
    assert(c.range >= c.rangeMin, "zoom floor should return with the camera off")
end

-- hot reload: a second copy of the mod must remove the first one's widget
local oldWidget = render.state.widget
assert(shared["PalNav.Widget"] == oldWidget, "widget not shared")
for _, m in ipairs({ "main", "render", "sources", "config", "edit", "options", "map", "guard", "panel", "markers", "uistate", "camera" }) do
    package.loaded[m] = nil
end
local removed = false
oldWidget.RemoveFromParent = function() removed = true end
dofile(scriptDir .. "/main.lua")
step(3)
assert(removed, "old widget was not removed after a reload")

print = realPrint
local errs = {}
for _, l in ipairs(logLines) do
    if l:find("error", 1, true) then errs[#errs + 1] = l end
end
print(string.format("built with %d widgets", built))
print(string.format("UObject calls per tick: %.1f moving, %.1f standing", perTick, stillPerTick))
print(string.format("size %d -> %d after grip drag; corner %s, offsets %s,%s",
    before, config.values.size, config.values.corner, config.values.offsetX, config.values.offsetY))
print(string.format("pals on map: %d, players: %d", #sources.pals, #sources.players))
local top = {}
for k, v in pairs(callLog) do top[#top + 1] = { k, v } end
table.sort(top, function(a, b) return a[2] > b[2] end)
for i = 1, math.min(8, #top) do print(string.format("  %-28s %d", top[i][1], top[i][2])) end
for _, e in ipairs(errors) do print("HARNESS: " .. e) end
if #errs > 0 then
    print("LOGGED ERRORS:")
    for _, e in ipairs(errs) do print("  " .. e) end
    os.exit(1)
end
print("--- log ---")
for _, l in ipairs(logLines) do io.write(l) end
print("OK")
