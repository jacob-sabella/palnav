-- sources.lua: everything the map shows, read from the game.
--
-- Rule: no actor reference survives past the call that found it. Every
-- result is copied into plain tables of numbers and strings. That is what
-- keeps fast travel and sublevel streaming from turning a stale pointer
-- into a crash.

local guard = require("guard")
local markers = require("markers")

local M = {}

M.player  = { valid = false, x = 0, y = 0, z = 0, yaw = 0 }
M.pals    = {}   -- { x0, y0, x, y, kind }  kind: wild | own | alpha | rare
M.palAt   = 0    -- when M.pals was filled; renderer glides x0,y0 -> x,y
M.palSpan = 0
M.players = {}   -- { x, y, yaw }
M.static  = {}   -- [kind] = { {x, y}, ... }
M.paused  = 0    -- os.clock() until which scans are held back

-- -------------------------------------------------------------------
-- reflection thunks (hoisted so hot paths do not allocate closures)
-- -------------------------------------------------------------------
local function rIsLocal(pc) return pc:IsLocalPlayerController() end
local function rPawn(pc) return pc.Pawn end
local function rK2Pawn(pc) return pc:K2_GetPawn() end
local function rLoc(a) local v = a:K2_GetActorLocation(); return v.X, v.Y, v.Z end
local function rCtrlYaw(pc) return pc:GetControlRotation().Yaw end
local function rActorYaw(a) return a:K2_GetActorRotation().Yaw end
-- a player's display name: PlayerState:GetPlayerName() (an FString), or
-- the replicated PlayerNamePrivate as a fallback
local function rPlayerName(a)
    local ps = a.PlayerState
    local ok, n = pcall(function() return ps:GetPlayerName() end)
    if not ok or n == nil then n = ps.PlayerNamePrivate end
    if type(n) ~= "string" then n = n:ToString() end
    return n
end
local function rName(o) return o:GetFName():ToString() end
local function rIsA(o, c) return o:IsA(c) end
local function rFriend(a, b) return a:IsFriend(b) end
local function rRare(a) return a:GetCharacterParameterComponent().IndividualParameter:IsRarePal() end
local function rProp(o, k) return o[k] end
local function rNum(arr) return arr:GetArrayNum() end

local function nameOf(o)
    local ok, n = pcall(rName, o)
    if ok and type(n) == "string" then return n end
    return nil
end

local function locOf(a)
    local ok, x, y, z = pcall(rLoc, a)
    if ok and type(x) == "number" and type(y) == "number" and x == x and y == y then
        return x, y, z or 0
    end
    return nil
end

local function bool(v)
    if type(v) == "boolean" then return v end
    if type(v) == "userdata" or type(v) == "table" then
        local ok, x = pcall(function() return v:get() end)
        if ok and type(x) == "boolean" then return x end
    end
    return nil
end

-- -------------------------------------------------------------------
-- classes, looked up once
-- -------------------------------------------------------------------
local classes = {}
local function class(path)
    local c = classes[path]
    if c ~= nil and guard.alive(c) then return c end
    c = guard.get(StaticFindObject, path)
    if c ~= nil and guard.alive(c) then
        classes[path] = c
        return c
    end
    classes[path] = nil
    return nil
end

local function isA(o, path)
    local c = class(path)
    if c == nil then return false end
    local ok, v = pcall(rIsA, o, c)
    return ok and v == true
end

-- -------------------------------------------------------------------
-- player
-- -------------------------------------------------------------------
local pc, pcRetry = nil, 0

local function controller(now)
    if guard.alive(pc) then return pc end
    pc = nil
    if now < pcRetry then return nil end
    pcRetry = now + 1.0
    local list = guard.get(FindAllOf, "PlayerController")
    if type(list) ~= "table" then return nil end
    local fallback
    for _, c in ipairs(list) do
        if guard.alive(c) then
            local n = nameOf(c)
            if n == nil or n:sub(1, 9) ~= "Default__" then
                if guard.get(rIsLocal, c) == true then pc = c; return pc end
                fallback = fallback or c
            end
        end
    end
    pc = fallback
    return pc
end

-- the pawn is read fresh every call and never stored
function M.pawn(now)
    local c = controller(now)
    if c == nil then return nil, nil end
    local p = guard.get(rPawn, c)
    if not guard.alive(p) then p = guard.get(rK2Pawn, c) end
    if not guard.alive(p) then return nil, c end
    return p, c
end

local TELEPORT = 50000 -- 500 m in one movement tick is not walking

function M.updatePlayer(now)
    local p, c = M.pawn(now)
    local st = M.player
    local x, y, z
    if p ~= nil then x, y, z = locOf(p) end
    if x == nil then
        if st.valid then st.lostAt = now end
        st.valid = false
        return
    end
    local yaw = guard.get(rCtrlYaw, c)
    if type(yaw) ~= "number" then yaw = guard.get(rActorYaw, p) end
    if type(yaw) ~= "number" then yaw = st.yaw end

    if st.valid then
        local dx, dy = x - st.x, y - st.y
        if dx * dx + dy * dy > TELEPORT * TELEPORT then
            M.onTeleport(now)
        end
    elseif st.lostAt and now - st.lostAt > 1.0 then
        -- the pawn was gone for a while (loading, respawn): start clean
        M.onTeleport(now)
    end
    st.lostAt = nil
    st.valid, st.x, st.y, st.z, st.yaw = true, x, y, z or 0, yaw
end

-- -------------------------------------------------------------------
-- reset on teleport, fast travel, world change
-- -------------------------------------------------------------------
local palCache = {}   -- actor name -> { kind, at }
local playerNames = {} -- actor name -> display name, or { retry = time }
local playerIds = {}   -- actor name -> player uid key (matches the player state)
local lastPlayerSig = nil

local function rPlayerUid(a)
    local g = a.PlayerState.PlayerUId
    local k = string.format("%x:%x:%x:%x", g.A, g.B, g.C, g.D)
    if k == "0:0:0:0" then return nil end
    return k
end
local function playerId(a, name)
    local k = playerIds[name]
    if k then return k end
    k = guard.get(rPlayerUid, a)
    if type(k) == "string" then playerIds[name] = k end
    return k
end

-- read once per player; a failed read is retried every few seconds
local function playerName(a, name, now)
    local n = playerNames[name]
    if type(n) == "string" then return n end
    if n and now < n.retry then return nil end
    local v = guard.get(rPlayerName, a)
    if type(v) == "string" and v ~= "" then
        playerNames[name] = v
        return v
    end
    playerNames[name] = { retry = now + 3.0 }
    return nil
end
local lastPos = {}    -- actor name -> { x, y } from the previous scan

function M.onTeleport(now)
    M.pals, M.players = {}, {}
    M.static = {}
    palCache = {}
    lastPos = {}
    M.palAt, M.palSpan = 0, 0
    M.paused = now + 4.0
    M.sweepNext = now + 4.0
    M.actorNext, M.extraNext = {}, 0   -- re-read markers once scans resume
    classes = {}
end

-- -------------------------------------------------------------------
-- characters: pals and other players
-- -------------------------------------------------------------------
local PLAYER_CLASS = "/Script/Pal.PalPlayerCharacter"
local NPC_CLASS    = "/Script/Pal.PalNPC"

local collector, collectorState, collectorTries = nil, 0, 0 -- 0 untried, 1 ok, 2 no

local function findCollector()
    local list = guard.get(FindAllOf, "PalObjectCollector")
    if type(list) ~= "table" then return nil end
    for _, o in ipairs(list) do
        local n = nameOf(o)
        if guard.alive(o) and (n == nil or n:sub(1, 9) ~= "Default__") then return o end
    end
    return nil
end

local buf = {}

-- copy a reflected TArray of actors into buf; returns count or nil
local function readArray(arr)
    if arr == nil then return nil end
    local n = guard.get(rNum, arr)
    if type(n) ~= "number" then return nil end
    local i = 0
    local ok = pcall(function()
        arr:ForEach(function(_, elem)
            i = i + 1
            buf[i] = elem:get()
        end)
    end)
    if not ok then return nil end
    for k = i + 1, #buf do buf[k] = nil end
    return i
end

local lastFallback = -100

local function characterList(now)
    if collectorState ~= 2 then
        if not guard.alive(collector) then
            collector = findCollector()
            if collector == nil then
                collectorTries = collectorTries + 1
                if collectorTries >= 5 then
                    collectorState = 2
                    guard.log("PalObjectCollector not found; scanning characters the slow way")
                end
            end
        end
        if collector ~= nil then
            local n = readArray(guard.get(rProp, collector, "PalCharacter_All"))
            if n ~= nil then
                if collectorState == 0 then
                    collectorState = 1
                    guard.log("reading characters from PalObjectCollector")
                end
                return buf, n
            end
            collector = nil
        end
    end
    -- full object walk: keep it rare
    if now - lastFallback < 1.5 then return nil end
    lastFallback = now
    local list = guard.get(FindAllOf, "PalCharacter")
    if type(list) ~= "table" then return buf, 0 end
    return list, #list
end

-- Classification happens in two steps, because calling game functions on a
-- character that is spawning or despawning can crash inside the game (a
-- destroyed sub-object read by game code, which no pcall can catch).
--
--   1. cheap, for every character, no game logic runs: player and NPC by
--      class (UE4SS reads the class chain itself) and alphas by name.
--   2. game calls (IsFriend, IsRarePal), only for pals inside the map's
--      range that have been seen in two scans in a row, and only once per
--      actor. Until then the pal is "pending" and not drawn (a 0.25 s wait).
local function baseKind(a, name)
    if isA(a, PLAYER_CLASS) then return "player" end
    if isA(a, NPC_CLASS) then return "npc" end
    if name:find("_BOSS_", 1, true) then return "alpha" end
    return "pal"
end

local scanId = 0

-- returns the kind, or "pending" while a pal is not settled yet
local function classify(a, name, playerPawn, now, inRange)
    local c = palCache[name]
    if c == nil then
        c = { base = baseKind(a, name), kind = nil, streak = 0, scan = -1, at = now }
        palCache[name] = c
    end
    if c.scan ~= scanId then
        c.streak = (c.scan == scanId - 1) and (c.streak + 1) or 1
        c.scan = scanId
        c.at = now
    end
    if c.base ~= "pal" then return c.base end
    if c.kind then return c.kind end
    if not inRange or c.streak < 2 then return "pending" end
    local kind = "wild"
    if playerPawn ~= nil and bool(guard.get(rFriend, a, playerPawn)) == true then
        kind = "own"
    elseif bool(guard.get(rRare, a)) == true then
        kind = "rare"
    end
    c.kind = kind
    return kind
end

local palScratch = {}

local KIND_ID = { player = "players", wild = "wildPals", own = "ownPals",
                  rare = "rarePals", alpha = "alpha" }

-- squared world-unit range per character kind
local function rangeTable(cfg)
    local t = {}
    for kind, id in pairs(KIND_ID) do
        local m = cfg.markers[id]
        if not m.show then t[kind] = -1
        elseif m.range <= 0 then t[kind] = math.huge
        else t[kind] = (m.range * 100) ^ 2 end
    end
    return t
end

function M.scanCharacters(now, cfg)
    if now < M.paused or not M.player.valid then return end
    local list, n = characterList(now)
    if list == nil then return end

    local playerPawn = M.pawn(now)
    local selfName = playerPawn and nameOf(playerPawn) or nil
    local px, py = M.player.x, M.player.y
    -- squared range per kind; math.huge for "any distance", -1 for hidden
    local R2 = rangeTable(cfg)
    -- the game is asked about a pal (own? rare?) only inside the widest
    -- range a pal kind can be drawn at
    local classify2 = math.max(R2.wild, R2.own, R2.rare)

    local pals, players = {}, {}
    local count = 0
    scanId = scanId + 1
    for i = 1, n do
        local a = list[i]
        if a ~= nil and guard.alive(a) then
            local name = nameOf(a)
            if name and name ~= selfName and name:sub(1, 9) ~= "Default__" then
                local x, y = locOf(a)
                if x then
                    local dx, dy = x - px, y - py
                    local d2 = dx * dx + dy * dy
                    local kind = classify(a, name, playerPawn, now, d2 <= classify2)
                    if kind == "player" then
                        if d2 <= R2.player then
                            players[#players + 1] = { x = x, y = y,
                                yaw = guard.get(rActorYaw, a) or 0,
                                name = playerName(a, name, now), id = playerId(a, name) }
                        end
                    elseif kind ~= "npc" and kind ~= "pending" and d2 <= (R2[kind] or -1) then
                        count = count + 1
                        local last = lastPos[name]
                        palScratch[count] = { x = x, y = y, kind = kind, d2 = d2,
                            x0 = last and last.x or x, y0 = last and last.y or y,
                            name = name }
                    end
                end
            end
        end
    end
    for k = count + 1, #palScratch do palScratch[k] = nil end

    -- nearest first, capped; alphas always make the cut
    if count > cfg.maxPalIcons then
        table.sort(palScratch, function(p, q)
            local pa, qa = p.kind == "alpha", q.kind == "alpha"
            if pa ~= qa then return pa end
            return p.d2 < q.d2
        end)
        count = cfg.maxPalIcons
    end
    local seen = {}
    for k = 1, count do
        local q = palScratch[k]
        pals[k] = q
        -- a pal that jumped (respawned, teleported) should not glide
        local jx, jy = q.x - q.x0, q.y - q.y0
        if jx * jx + jy * jy > 2000 * 2000 then q.x0, q.y0 = q.x, q.y end
        seen[q.name] = { x = q.x, y = q.y }
    end
    lastPos = seen
    M.palSpan = M.palAt > 0 and math.min(1.0, now - M.palAt) or 0
    M.palAt = now

    -- forget classification of actors that are gone
    if math.random() < 0.05 then
        for k, c in pairs(palCache) do
            if now - c.at > 30 then palCache[k] = nil end
        end
    end

    -- players too far away for the server to send their character: add
    -- them from their player states (the live character wins when both)
    local far = M.far
    if far then
        local n = #players
        for i = 1, #far do
            local f = far[i]
            local dup = false
            -- same player: same uid (the reliable key), else the same name.
            -- Not by distance: the cached location can lag well behind.
            for j = 1, n do
                local q = players[j]
                local dx, dy = q.x - f.x, q.y - f.y
                if (q.id and q.id == f.id) or (f.name and q.name == f.name)
                   or (not q.id and not q.name and dx * dx + dy * dy < 15000 * 15000) then
                    dup = true
                    if not q.name then q.name = f.name end
                    break
                end
            end
            if not dup then players[#players + 1] = f end
        end
    end

    -- one line whenever the set of players changes: who, and from where
    local sig = {}
    for i = 1, #players do
        local q = players[i]
        sig[i] = string.format("%s [%s, %s]", q.name or "?", q.id and q.id:sub(1, 8) or "no id",
            q.state and "state" or "live")
    end
    table.sort(sig)
    local key = table.concat(sig, "; ")
    if key ~= lastPlayerSig then
        lastPlayerSig = key
        guard.log("players on map: " .. (key ~= "" and key or "none"))
    end

    M.pals, M.players = pals, players
end

-- -------------------------------------------------------------------
-- markers from location points (the world map's own data)
-- -------------------------------------------------------------------
-- The game keeps a location point object for every icon its world map can
-- show: fast travel, bases, towers, custom markers, guild markers... They
-- exist for the whole world, not only the part that is loaded, which is
-- what lets far-away markers show. One FindAllOf per sweep finds them all;
-- each point's category is worked out once and cached by address, and its
-- position is re-read only as often as its category needs.

local function rType(o) return o:GetType() end
local function rPtLoc(o) local v = o:GetLocation(); return v.X, v.Y end
local function rAddr(o) return o:GetAddress() end
local function rClassName(o) return o:GetClass():GetFName():ToString() end

local typeNames = nil       -- EPalLocationType value -> "CustomMarker", or false
local pointCache = {}       -- address/name -> { cat, x, y, at, seen }
local sweepId = 0
local reported = false

M.pointsOk = nil            -- nil: untried, true: types readable, false: fallbacks
M.pointStats = {}

local function loadTypeNames()
    if typeNames ~= nil then return typeNames end
    typeNames = false
    local e = guard.get(StaticFindObject, "/Script/Pal.EPalLocationType")
    if e and guard.alive(e) then
        local t, n = {}, 0
        pcall(function()
            e:ForEachName(function(name, value)
                local str = type(name) == "string" and name or name:ToString()
                t[tonumber(value) or -1] = str:match("::(.+)$") or str
                n = n + 1
            end)
        end)
        if n > 0 then typeNames = t end
    end
    guard.log(typeNames and "location types readable" or "location types not readable; using classes")
    return typeNames
end

local function keyOf(o)
    local ok, a = pcall(rAddr, o)
    if ok and a then return a end
    return nameOf(o)
end

-- category id for a point, or false if PalNav does not show that kind
local function categorize(o, stats)
    local names = loadTypeNames()
    if names then
        local ok, v = pcall(rType, o)
        v = ok and tonumber(v) or nil
        if v then
            local tn = names[v] or ("#" .. v)
            stats[tn] = (stats[tn] or 0) + 1
            return markers.BY_TYPE[tn] or false
        end
    end
    local okc, cn = pcall(rClassName, o)
    if okc and cn then
        stats["class:" .. cn] = (stats["class:" .. cn] or 0) + 1
        return markers.BY_CLASS[cn] or false, true
    end
    return false, true
end

M.sweepNext = 0

local function rPtFlags(o) return o.bShowInCompass, o.bShowInMap, o.bShouldDisplay end
local function rPtId(o)
    local g = o.ID
    return string.format("%x:%x:%x:%x", g.A, g.B, g.C, g.D)
end

local function sweepPoints(now, cfg)
    sweepId = sweepId + 1
    local list = guard.get(FindAllOf, "PalLocationPoint")
    local out, stats, typed, untyped = {}, {}, 0, 0
    if type(list) == "table" then
        for _, o in ipairs(list) do
            if guard.alive(o) then
                local k = keyOf(o)
                local c = k and pointCache[k]
                if c == nil and k then
                    local cat, byClass = categorize(o, stats)
                    if byClass then untyped = untyped + 1 else typed = typed + 1 end
                    c = { cat = cat, at = -1e9 }
                    pointCache[k] = c
                end
                if c then c.seen = sweepId end
                if c and c.cat then
                    local spec = markers.BY_ID[c.cat]
                    local m = cfg.markers[c.cat]
                    if m.show then
                        if now - c.at >= (spec.every or 8) or not c.x then
                            local ok, x, y = pcall(rPtLoc, o)
                            if ok and type(x) == "number" and x == x and not (x == 0 and y == 0) then
                                c.x, c.y = x, y
                            end
                            c.at = now
                            if spec.compassOnly then
                                local okf, cmp, mapf, disp = pcall(rPtFlags, o)
                                c.on = okf and cmp == true
                                local sig = string.format("compass=%s map=%s display=%s",
                                    tostring(cmp), tostring(mapf), tostring(disp))
                                if c.sig ~= sig then
                                    c.sig = sig
                                    local px, py = M.player.x, M.player.y
                                    local d = c.x and math.sqrt((c.x - px) ^ 2 + (c.y - py) ^ 2) / 100 or -1
                                    guard.log(string.format("%s point %s, %.0f m away", c.cat, sig, d))
                                end
                            end
                        end
                        -- the tracked quest's points, when the tracked quest
                        -- is known; otherwise whatever is on the compass
                        local keep = true
                        if spec.compassOnly then
                            if M.questIds then
                                if c.gid == nil then c.gid = guard.get(rPtId, o) or false end
                                keep = c.gid and M.questIds[c.gid] == true
                            else
                                keep = c.on
                            end
                        end
                        if c.x and keep then
                            local l = out[c.cat]
                            if not l then l = {}; out[c.cat] = l end
                            l[#l + 1] = { x = c.x, y = c.y }
                        end
                    end
                end
            end
        end
    end
    -- forget points that are gone (removed markers, unloaded worlds)
    for k, c in pairs(pointCache) do
        if sweepId - (c.seen or 0) > 3 then pointCache[k] = nil end
    end
    if M.pointsOk == nil and (typed + untyped) > 0 then
        M.pointsOk = typed > 0
    end
    if not reported and type(list) == "table" and #list > 0 then
        reported = true
        local parts = {}
        for kname, n in pairs(stats) do parts[#parts + 1] = kname .. "=" .. n end
        table.sort(parts)
        guard.log(string.format("location points: %d (%s)", #list, table.concat(parts, " ")))
        local got = {}
        for id, l in pairs(out) do got[#got + 1] = id .. "=" .. #l end
        table.sort(got)
        guard.log("markers from location points: " .. (#got > 0 and table.concat(got, " ") or "none"))
    end
    return out
end

-- actor fallback for one category
local function scanActors(className)
    local list = guard.get(FindAllOf, className)
    local out = {}
    if type(list) == "table" then
        for _, a in ipairs(list) do
            if guard.alive(a) then
                local n = nameOf(a)
                if n == nil or n:sub(1, 9) ~= "Default__" then
                    local x, y = locOf(a)
                    if x and not (x == 0 and y == 0) then out[#out + 1] = { x = x, y = y } end
                end
            end
        end
    end
    return out
end


-- -------------------------------------------------------------------
-- custom markers, guild markers, bases: kept outside location points
-- -------------------------------------------------------------------
-- Layout from the game's reflection data (Palworld.usmap):
--   PalLocationManager.CustomMarkers : TMap<Guid, PalCustomMarkerSaveData>
--       PalCustomMarkerSaveData { IconLocation: Vector, IconType: int }
--   PalGuildInfo (replicated actor) { GroupId: Guid, PlayerUIds: [Guid], Guild }
--   PalGroupGuildBase.GuildMarkers : [PalGuildMarkerData]
--       PalGuildMarkerData { MarkerID, IconLocation: Vector, IconType, OwnerPlayerUId }
--   PalBaseCampModel { Transform, GroupIdBelongTo: Guid }
-- Everything is copied to plain numbers on the spot; no reference is kept.

local function val(x)
    if type(x) == "userdata" or type(x) == "table" then
        local ok, v = pcall(function() return x:get() end)
        if ok and v ~= nil then return v end
    end
    return x
end

local function guidKey(g)
    local ok, k = pcall(function() return string.format("%x:%x:%x:%x", g.A, g.B, g.C, g.D) end)
    if ok and k ~= "0:0:0:0" then return k end
    return nil
end

local function vec(v)
    local ok, x, y = pcall(function() return v.X, v.Y end)
    if ok and type(x) == "number" and x == x and not (x == 0 and y == 0) then return x, y end
    return nil
end

local function first(className)
    local list = guard.get(FindAllOf, className)
    if type(list) ~= "table" then return nil end
    for _, o in ipairs(list) do
        if guard.alive(o) then
            local n = nameOf(o)
            if n == nil or n:sub(1, 9) ~= "Default__" then return o end
        end
    end
    return nil
end

local found1 = {}   -- source -> logged once
local function once(key, msg)
    if not found1[key] then found1[key] = true; guard.log(msg) end
end

function M.readCustomMarkers()
    local lm = first("PalLocationManager")
    if not lm then return nil end
    local out = {}
    local ok, err = pcall(function()
        lm.CustomMarkers:ForEach(function(_, v)
            local d = val(v)
            local x, y = vec(d.IconLocation)
            if x then out[#out + 1] = { x = x, y = y, icon = tonumber(d.IconType) } end
        end)
    end)
    if not ok then
        once("customErr", "custom markers not readable: " .. tostring(err))
        return nil
    end
    once("custom" .. #out, string.format("custom markers: %d", #out))
    return out
end

-- local player's UId, as a guid key
local function myUId()
    local pcObj = pc
    if not (pcObj and guard.alive(pcObj)) then return nil end
    local ok, g = pcall(function() return pcObj.PlayerState.PlayerUId end)
    return ok and guidKey(g) or nil
end

-- -------------------------------------------------------------------
-- far players: every other player from the replicated player states.
-- The server only sends characters near you, but player states go to
-- every client, and PalPlayerState.CachedPlayerLocation is what the world
-- map uses. Plain numbers are copied out; no reference is kept.
-- -------------------------------------------------------------------
local stateNames = {}   -- player uid -> name
local function rStateName(ps)
    local n = ps:GetPlayerName()
    if type(n) ~= "string" then n = n:ToString() end
    return n
end
-- yaw in degrees from a rotation quaternion
local function quatYaw(q)
    local ok, x, y, z, w = pcall(function() return q.X, q.Y, q.Z, q.W end)
    if not ok or type(w) ~= "number" then return 0 end
    return math.deg(math.atan(2 * (w * z + x * y), 1 - 2 * (y * y + z * z)))
end
local farLogged = false

-- the connected players: GameState.PlayerArray (only current states; old
-- copies of a player who reconnected can linger as objects for a while,
-- so FindAllOf is only the fallback)
local function playerStates()
    local out = {}
    local ok = pcall(function()
        local gs = pc:GetWorld().GameState
        gs.PlayerArray:ForEach(function(_, e)
            local ps = val(e)
            if ps ~= nil then out[#out + 1] = ps end
        end)
    end)
    if ok and #out > 0 then return out, "game state" end
    local list = guard.get(FindAllOf, "PalPlayerState")
    return type(list) == "table" and list or {}, "all objects"
end
local farFrom = nil

function M.readFarPlayers()
    local out = {}
    local list, from = playerStates()
    if from ~= farFrom then
        farFrom = from
        guard.log("other players read from " .. from)
    end
    local me = myUId()
    local seen = {}
    for _, ps in ipairs(list) do
        if guard.alive(ps) then
            local id = guidKey(guard.get(function() return ps.PlayerUId end))
            if id and id ~= me and not seen[id] then
                seen[id] = true
                local x, y = vec(guard.get(function() return ps.CachedPlayerLocation end))
                local dead = guard.get(function() return ps.CachedIsPlayerDead end) == true
                if x and not dead then
                    local name = stateNames[id]
                    if not name then
                        local n = guard.get(rStateName, ps)
                        if type(n) == "string" and n ~= "" then name = n; stateNames[id] = n end
                    end
                    out[#out + 1] = { x = x, y = y, name = name, id = id, state = true,
                        yaw = quatYaw(guard.get(function() return ps.CachedPlayerRotation end)) }
                end
            end
        end
    end
    if not farLogged then
        farLogged = true
        guard.log(string.format("other players from player states: %d", #out))
    end
    return out
end

-- -------------------------------------------------------------------
-- tracked quest: PalLocalWorldSaveGame.SaveData.TrackingQuestId names it,
-- and the local player's PalQuestManager.LocalLocationMap lists the
-- location point ids of each quest. Returns a set of point id keys, or nil
-- when the tracked quest can't be read (then the compass flag decides).
-- -------------------------------------------------------------------
local trackedLogged = nil
local function fname(n)
    if type(n) == "string" then return n end
    local ok, v = pcall(function() return n:ToString() end)
    return ok and v or nil
end

-- Which quest is tracked: the TrackingQuestId of the local save the game
-- has loaded (PalSaveGameManager.LoadedLocalWorldSaveData). Old copies of
-- PalLocalWorldSaveGame can linger with stale values, so the manager's
-- pointer decides; failing that, the newest copy (last in the list).
local savesLogged, questsLogged = false, false
local function trackingOf(sg)
    local v = fname(guard.get(function() return sg.SaveData.TrackingQuestId end))
    if v and v ~= "" and v ~= "None" then return v end
    return nil
end

-- Live source: a game function returning the tracked quest. Found once by
-- scanning every loaded UFunction for "Track" + "Quest" (logged), then
-- called on the quest manager. The save data is only written on save.
local liveGetter = nil   -- function name, or false when none
local getterFailLogged = false
local function findLiveGetter()
    local found, getter = {}, false
    pcall(function()
        ForEachUObject(function(obj)
            local ok, full = pcall(function() return obj:GetFullName() end)
            if ok and type(full) == "string" and full:find("^Function ")
               and full:find("Track") and full:find("Quest") then
                found[#found + 1] = full:gsub("^Function ", "")
            end
        end)
    end)
    table.sort(found)
    guard.log("quest tracking functions: " .. (#found > 0 and table.concat(found, " | ") or "none"))
    for _, f in ipairs(found) do
        local n = f:match("[:%.]([%w_]+)$")
        if n and n:find("^Get") and n:find("QuestId$") and f:find("QuestManager") then getter = n; break end
    end
    return getter
end

function M.readTrackedQuest()
    local qm = guard.get(function() return pc.PlayerState.QuestManager end)
    local qid, from
    if qm and guard.alive(qm) then
        if liveGetter == nil then liveGetter = findLiveGetter() end
        if liveGetter then
            local ok, v = pcall(function() return qm[liveGetter](qm) end)
            if not ok and not getterFailLogged then
                getterFailLogged = true
                guard.log("quest manager " .. liveGetter .. " failed: " .. tostring(v))
            end
            v = ok and fname(v) or nil
            if v and v ~= "" and v ~= "None" then qid, from = v, "quest manager" end
        end
    end
    local mgrs = not qid and guard.get(FindAllOf, "PalSaveGameManager")
    if type(mgrs) == "table" then
        for _, m in ipairs(mgrs) do
            if guard.alive(m) then
                local sg = guard.get(function() return m.LoadedLocalWorldSaveData end)
                if sg and guard.alive(sg) then
                    qid = trackingOf(sg)
                    if qid then from = "loaded save"; break end
                end
            end
        end
    end
    local saves = guard.get(FindAllOf, "PalLocalWorldSaveGame")
    if not savesLogged and type(saves) == "table" then
        savesLogged = true
        local vals = {}
        for i, sg in ipairs(saves) do vals[i] = tostring(trackingOf(sg)) end
        guard.log(string.format("local saves: %d (%s)", #saves, table.concat(vals, ", ")))
    end
    if not qid and type(saves) == "table" then
        for i = #saves, 1, -1 do
            local sg = saves[i]
            if guard.alive(sg) then
                qid = trackingOf(sg)
                if qid then from = "newest save"; break end
            end
        end
    end
    if not questsLogged and qm then
        questsLogged = true
        local all = {}
        pcall(function()
            qm.LocalLocationMap:ForEach(function(k, v)
                local n = 0
                pcall(function() val(v).LocationIdArray:ForEach(function() n = n + 1 end) end)
                all[#all + 1] = string.format("%s=%d", tostring(fname(val(k))), n)
            end)
        end)
        table.sort(all)
        guard.log("quests with locations: " .. (#all > 0 and table.concat(all, " ") or "none"))
    end
    local ids, count = {}, 0
    if qid then
        pcall(function()
            local qm = pc.PlayerState.QuestManager
            qm.LocalLocationMap:ForEach(function(k, v)
                if fname(val(k)) == qid then
                    val(v).LocationIdArray:ForEach(function(_, g)
                        local key = guidKey(val(g))
                        if key then ids[key] = true; count = count + 1 end
                    end)
                end
            end)
        end)
    end
    local msg = qid and string.format("tracked quest: %s (%d locations, from %s)", qid, count, from)
        or "tracked quest: none"
    if msg ~= trackedLogged then
        trackedLogged = msg
        guard.log(msg)
    end
    -- unknown or nothing found: fall back to the compass flag rather than
    -- risk hiding the marker
    if not qid or count == 0 then return nil end
    return ids
end

-- my guild: { group = guid key, guild = PalGroupGuildBase } (this call only)
local function myGuild()
    local me = myUId()
    local list = guard.get(FindAllOf, "PalGuildInfo")
    if type(list) ~= "table" then return nil end
    local pick, only = nil, 0
    for _, info in ipairs(list) do
        if guard.alive(info) then
            only = only + 1
            local mine = false
            if me then
                pcall(function()
                    info.PlayerUIds:ForEach(function(_, g)
                        if guidKey(val(g)) == me then mine = true end
                    end)
                end)
            end
            if mine then pick = info; break end
            if only == 1 then pick = info end
        end
    end
    if not pick then return nil end
    -- with several guilds visible and no match, do not guess
    if only > 1 and me and pick ~= nil then
        local matched = false
        pcall(function()
            pick.PlayerUIds:ForEach(function(_, g) if guidKey(val(g)) == me then matched = true end end)
        end)
        if not matched then return nil end
    end
    local okg, group = pcall(function() return guidKey(pick.GroupId) end)
    local okd, guild = pcall(function() return pick.Guild end)
    return { group = okg and group or nil, guild = okd and guild or nil }
end

function M.readGuild()
    local g = myGuild()
    if not g then return nil, nil end
    local guild = g.guild
    if not (guild and guard.alive(guild)) then
        -- the info's pointer is not set on this client: find the group by id
        guild = nil
        local list = guard.get(FindAllOf, "PalGroupGuildBase")
        if type(list) == "table" and g.group then
            for _, o in ipairs(list) do
                local ok, id = pcall(function() return guidKey(o.ID) end)
                if ok and id == g.group then guild = o; break end
            end
        end
    end
    local out
    if guild then
        out = {}
        local ok, err = pcall(function()
            guild.GuildMarkers:ForEach(function(_, e)
                local d = val(e)
                local x, y = vec(d.IconLocation)
                if x then out[#out + 1] = { x = x, y = y, icon = tonumber(d.IconType) } end
            end)
        end)
        if not ok then
            once("guildErr", "guild markers not readable: " .. tostring(err))
            out = nil
        else
            once("guild" .. #out, string.format("guild markers: %d", #out))
        end
    else
        once("noGuild", "guild not found on this client")
    end
    return out, g.group
end

function M.readBases(group)
    local list = guard.get(FindAllOf, "PalBaseCampModel")
    if type(list) ~= "table" then return nil end
    local out, all = {}, 0
    for _, b in ipairs(list) do
        if guard.alive(b) then
            local ok, x, y, owner = pcall(function()
                local t = b.Transform.Translation
                return t.X, t.Y, guidKey(b.GroupIdBelongTo)
            end)
            if ok and type(x) == "number" and not (x == 0 and y == 0) then
                all = all + 1
                if group == nil or owner == nil or owner == group then
                    out[#out + 1] = { x = x, y = y }
                end
            end
        end
    end
    once("bases" .. #out, string.format("bases: %d of %d", #out, all))
    if all == 0 then return nil end
    return out
end

M.actorNext = {}
M.extraNext = 0

function M.scanStatic(now, cfg)
    if now < M.paused or not M.player.valid then return end
    if now >= M.sweepNext then
        M.sweepNext = now + 1.0
        local found = sweepPoints(now, cfg)
        local static = {}
        for _, c in ipairs(markers.LIST) do
            if c.src == "points" and cfg.markers[c.id].show then
                static[c.id] = found[c.id]
            end
        end
        -- custom markers, guild markers and bases live elsewhere; read
        -- them every 2 s and keep the result in between
        local mk = cfg.markers
        if mk.players.show and now >= (M.farNext or 0) then
            M.farNext = now + 1.0
            M.far = M.readFarPlayers()
        elseif not mk.players.show then
            M.far = nil
        end
        if now >= M.extraNext then
            M.extraNext = now + 2.0
            M.extra = {}
            if mk.custom.show then M.extra.custom = M.readCustomMarkers() end
            if mk.quest.show then M.questIds = M.readTrackedQuest() end
            if mk.guild.show or mk.base.show then
                local gm, group = M.readGuild()
                if mk.guild.show then M.extra.guild = gm end
                if mk.base.show then M.extra.base = M.readBases(group) end
            end
        end
        for id, l in pairs(M.extra or {}) do
            if mk[id].show and (not static[id] or #static[id] == 0) then static[id] = l end
        end

        -- fallbacks keep their last result between their own refreshes
        for _, c in ipairs(markers.LIST) do
            if c.src ~= "chars" and cfg.markers[c.id].show
               and (not static[c.id] or #static[c.id] == 0) then
                -- Only actor scans. Custom markers have no fallback on
                -- purpose: reading the compass's marker widgets crashed the
                -- game when a marker was removed (the widget was being torn
                -- down), and the game's own marker list covers them.
                local useActor = c.actor ~= nil
                if useActor then
                    if now >= (M.actorNext[c.id] or 0) then
                        M.actorNext[c.id] = now + math.max(cfg.staticInterval, c.every or 8)
                        local l = scanActors(c.actor)
                        M.static[c.id] = l
                        if cfg.debug then guard.log(string.format("fallback %s: %d", c.id, #l)) end
                    end
                    static[c.id] = M.static[c.id]
                end
            end
        end
        M.static = static
    end
end

function M.reset()
    pc = nil
    collector, collectorState, collectorTries = nil, 0, 0
    M.player.valid = false
    M.onTeleport(os.clock())
    M.paused = 0
    M.sweepNext = 0
    pointCache, typeNames, reported, M.pointsOk = {}, nil, false, nil
    M.extraNext, M.extra, found1 = 0, nil, {}
end

return M
