-- camera.lua: live top-down terrain for close zooms (optional, off by default).
--
-- A SceneCapture2D actor hovers above you looking straight down with an
-- orthographic projection and renders the real world into a render
-- target, which the map draws over the world-map texture. Same axes as the
-- map texture (image up = +X, right = +Y), so it lines up exactly.
--
-- Cost control:
--   * capture only on demand (bCaptureEveryFrame off): when you have moved
--     a few percent of the view, when the zoom changed, or every few
--     seconds, and never more often than cameraHz
--   * "flat" look renders base colour only (no lighting, fog, shadows or
--     post-processing to compute, and no day/night change); "lit" renders
--     the final image
--   * only used below cameraMaxRange; zoomed out, the world map texture is
--     sharp enough and the capture actor sits idle
--
-- The actor is PalNav's own; it is checked with IsValid before every use
-- and destroyed on world change, reload and when switched off.

local guard = require("guard")

local M = { ready = false }

local C = {}   -- actor, comp, rt, res, width, x, y, at, failed
local SHARED = "PalNav.Camera"

local FLAT, LIT = 7, 2          -- ESceneCaptureSource: SCS_BaseColor, SCS_FinalColorLDR
-- 1.5 km above you: an orthographic view has no perspective, so height
-- costs nothing, and it clears any hill next to you (caves still show the
-- ceiling: that's the world above you)
local HEIGHT = 150000
local ALWAYS_SPAWN = 1          -- ESpawnActorCollisionHandlingMethod::AlwaysSpawn

local function cls(p) return guard.get(StaticFindObject, p) end

-- UE4SS calls UFunctions with exactly the parameters it is given, and the
-- engine version decides how many there are: try the known signatures
local function call(obj, fn, variants)
    local last
    for _, args in ipairs(variants) do
        local ok, r = pcall(function() return obj[fn](obj, table.unpack(args, 1, args.n or #args)) end)
        if ok then return true, r end
        last = r
    end
    return false, last
end

-- Scene captures come back with alpha 0 unless the engine keeps alpha
-- through post-processing, and the map's Image draws with alpha. So while
-- the camera is on, r.PostProcessing.PropagateAlpha is switched on; the
-- player's own value is put back when the camera goes away.
local CVAR = "r.PostProcessing.PropagateAlpha"
local savedAlpha = nil   -- the value before PalNav changed it

local function ksl() return cls("/Script/Engine.Default__KismetSystemLibrary") end

local function cvarInt(name)
    local k = ksl()
    if not k then return nil end
    local ok, v = pcall(function() return k:GetConsoleVariableIntValue(name) end)
    if ok and type(v) == "number" then return v end
    return nil
end

local function console(world, cmd)
    local k = ksl()
    if not k then return false end
    local ok, err = call(k, "ExecuteConsoleCommand", { { world, cmd, nil, n = 3 } })
    if not ok then guard.log("terrain camera: console command failed: " .. tostring(err)) end
    return ok
end

local function alphaOn(world)
    if savedAlpha ~= nil then return end
    local before = cvarInt(CVAR)
    if before == nil then
        guard.log("terrain camera: " .. CVAR .. " not readable here")
        return
    end
    if before ~= 0 then
        savedAlpha = false   -- already on; nothing to restore
        guard.log(string.format("terrain camera: %s already %d", CVAR, before))
        return
    end
    console(world, CVAR .. " 1")
    local after = cvarInt(CVAR)
    guard.log(string.format("terrain camera: %s %d -> %s", CVAR, before, tostring(after)))
    savedAlpha = before
end

local function alphaRestore()
    if savedAlpha == nil then return end
    if savedAlpha ~= false then
        local world = nil
        pcall(function()
            local pcs = FindAllOf("PlayerController")
            if pcs and pcs[1] then world = pcs[1]:GetWorld() end
        end)
        if world then
            console(world, CVAR .. " " .. tostring(savedAlpha))
            guard.log(string.format("terrain camera: %s back to %d", CVAR, savedAlpha))
        end
    end
    savedAlpha = nil
end

-- give up until the switch is flipped or the world changes, and put the
-- engine setting back
local function fail()
    C.failed = true
    alphaRestore()
end

local function share(a)
    if ModRef then pcall(function() ModRef:SetSharedVariable(SHARED, a) end) end
end

function M.removeLeftover()
    if not ModRef then return end
    local ok, a = pcall(function() return ModRef:GetSharedVariable(SHARED) end)
    if ok and a ~= nil and guard.alive(a) then
        pcall(function() a:K2_DestroyActor() end)
        guard.log("removed the terrain camera left over from before a reload")
    end
    share(nil)
end

function M.destroy()
    if C.actor and guard.alive(C.actor) then
        pcall(function() C.actor:K2_DestroyActor() end)
    end
    share(nil)
    local failed, bad = C.failed, C.bad
    for k in pairs(C) do C[k] = nil end
    C.failed, C.bad = failed, bad   -- failures stick until reset() (toggle, new world)
    M.ready = false
end

-- forget a failure: the switch was flipped or the world changed
function M.reset()
    M.destroy()
    alphaRestore()
    C.failed, C.bad = nil, nil
end

local checkAlpha   -- defined below

local function makeTarget(world, res)
    local krl = cls("/Script/Engine.Default__KismetRenderingLibrary")
    if not krl then return nil end
    local clear = { R = 0, G = 0, B = 0, A = 0 }
    local ok, rt = call(krl, "CreateRenderTarget2D", {
        { world, res, res, 2, clear, false },          -- UE 5.0/5.1
        { world, res, res, 2, clear, false, false },   -- 5.2+: bSupportUAVs
    })
    if ok and guard.alive(rt) then return rt end
    guard.log("terrain camera: could not create a render target: " .. tostring(rt))
    return nil
end

local function spawn(world, x, y, z)
    local gs = cls("/Script/Engine.Default__GameplayStatics")
    local ac = cls("/Script/Engine.SceneCapture2D")
    if not (gs and ac) then return nil, "engine classes not found" end
    local tr = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
                 Translation = { X = x, Y = y, Z = z }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    local ok, actor = call(gs, "BeginDeferredActorSpawnFromClass", {
        { world, ac, tr, ALWAYS_SPAWN, nil, n = 5 },      -- (owner = none)
        { world, ac, tr, ALWAYS_SPAWN, nil, 0, n = 6 },   -- 5.3+: TransformScaleMethod
    })
    if not (ok and guard.alive(actor)) then return nil, tostring(actor) end
    -- before the actor finishes spawning: no capture every frame
    pcall(function()
        local c = actor.CaptureComponent2D
        c.bCaptureEveryFrame = false
        c.bCaptureOnMovement = false
    end)
    local fin, ferr = call(gs, "FinishSpawningActor", { { actor, tr }, { actor, tr, 0, n = 3 } })
    if not fin then
        pcall(function() actor:K2_DestroyActor() end)
        return nil, "could not finish spawning: " .. tostring(ferr)
    end
    return actor
end

-- set up (or rebuild) the camera for the current settings; false if it
-- cannot run on this game build (then the map just keeps the texture)
function M.ensure(pc, cfg)
    if C.failed then return false end
    if M.ready and guard.alive(C.actor) and C.res == cfg.cameraRes then return true end
    M.destroy()
    local world = guard.get(function() return pc:GetWorld() end)
    if not world then return false end
    alphaOn(world)
    local rt = makeTarget(world, cfg.cameraRes)
    if not rt then fail(); return false end
    local actor, err = spawn(world, 0, 0, HEIGHT)
    if not actor then
        guard.log("terrain camera: could not spawn the capture actor: " .. tostring(err))
        fail()
        return false
    end
    local comp = guard.get(function() return actor.CaptureComponent2D end)
    if not guard.alive(comp) then
        pcall(function() actor:K2_DestroyActor() end)
        guard.log("terrain camera: no capture component")
        fail()
        return false
    end
    local ok, err2 = pcall(function()
        comp.ProjectionType = 1                 -- orthographic
        comp.TextureTarget = rt
        comp.bCaptureEveryFrame = false
        comp.bCaptureOnMovement = false
    end)
    local target = ok and guard.get(function() return comp.TextureTarget end)
    if not ok or target == nil then
        pcall(function() actor:K2_DestroyActor() end)
        guard.log("terrain camera: setup failed: " .. tostring(err2 or "render target not taken"))
        fail()
        return false
    end
    -- nice to have; older builds may not have them
    pcall(function() comp.bAlwaysPersistRenderingState = true end)
    pcall(function() comp.bUseRayTracingIfEnabled = false end)
    pcall(function() actor:K2_SetActorRotation({ Pitch = -90.0, Yaw = 0.0, Roll = 0.0 }, true) end)
    C.actor, C.comp, C.rt, C.res = actor, comp, rt, cfg.cameraRes
    C.look = nil
    share(actor)
    M.ready = true
    guard.log(string.format("terrain camera ready (%d px)", cfg.cameraRes))
    return true
end

-- world units the capture covers: the visible map plus room for the pan,
-- and for the corners when the map rotates
function M.coverage(cfg)
    local k = 1.0 + math.max(math.abs(cfg.panX or 0), math.abs(cfg.panY or 0))
    if cfg.rotate then k = k * 1.42 end
    return cfg.range * 100 * 2 * k * 1.05
end

-- Some capture sources leave the alpha channel at 0, and the map's Image
-- draws with alpha, so the picture would be invisible. Read a few pixels
-- once per look (a one-off wait for the GPU) and mark the look bad if they
-- are all transparent.
checkAlpha = function(look)
    local krl = cls("/Script/Engine.Default__KismetRenderingLibrary")
    local world = guard.get(function() return C.actor:GetWorld() end)
    if not (krl and world) then return true end
    local res, seen, clear = C.res, 0, 0
    for _, f in ipairs({ { 0.5, 0.5 }, { 0.25, 0.3 }, { 0.75, 0.7 } }) do
        local ok, px = pcall(function()
            return krl:ReadRenderTargetPixel(world, C.rt, math.floor(res * f[1]), math.floor(res * f[2]))
        end)
        if ok and px ~= nil then
            local a = guard.get(function() return px.A end)
            if a ~= nil then
                seen = seen + 1
                if a < 16 then clear = clear + 1 end
            end
        end
    end
    if seen > 0 and clear == seen then
        C.bad = C.bad or {}
        C.bad[look] = true
        guard.log(string.format("terrain camera: %s look draws transparent here, trying the other",
            look == FLAT and "flat" or "lit"))
        C.look, C.at = nil, nil
        return false
    end
    guard.log(string.format("terrain camera: %s look ok (%d/%d pixels opaque)",
        look == FLAT and "flat" or "lit", seen - clear, seen))
    return true
end

-- capture if needed. Returns the capture's centre and width in world
-- units, or nil when there is nothing to show.
function M.update(now, cfg, p)
    if not (M.ready and guard.alive(C.actor) and guard.alive(C.comp)) then
        M.ready = false
        return nil
    end
    local look = cfg.cameraLook == "lit" and LIT or FLAT
    -- a look whose pixels came out transparent (see checkAlpha) falls back
    -- to the other one; if both did, the camera is off
    if C.bad and C.bad[look] then look = (look == FLAT) and LIT or FLAT end
    if C.bad and C.bad[look] then
        guard.log("terrain camera: both looks draw transparent here, turning it off")
        fail()
        M.destroy()
        alphaRestore()
        return nil
    end
    if C.look ~= look then
        pcall(function() C.comp.CaptureSource = look end)
        C.look = look
        C.at = nil
    end
    local width = M.coverage(cfg)
    local stale = C.at == nil
        or math.abs(width - (C.width or 0)) > width * 0.02
        or (C.x and ((p.x - C.x) ^ 2 + (p.y - C.y) ^ 2) > (width * 0.03) ^ 2)
        or now - C.at > 3.0
    if stale and (C.at == nil or now - C.at >= 1 / cfg.cameraHz) then
        local ok, err = pcall(function()
            C.actor:K2_SetActorLocation({ X = p.x, Y = p.y, Z = p.z + HEIGHT }, false, {}, true)
            C.comp.OrthoWidth = width
            C.comp:CaptureScene()
        end)
        if ok then
            C.x, C.y, C.width, C.at = p.x, p.y, width, now
            C.captures = (C.captures or 0) + 1
            -- the engine renders a capture with the next frame, so the
            -- transparency check waits a moment before reading pixels
            C.checked = C.checked or {}
            if not C.checked[look] and not C.pending then
                C.pending = { look = look, at = now + 0.4 }
            end
        else
            guard.log("terrain camera: capture failed, turning it off: " .. tostring(err))
            fail()
            M.destroy()
            return nil
        end
    end
    if C.pending and now >= C.pending.at then
        local look2 = C.pending.look
        C.pending = nil
        C.checked[look2] = true
        if not checkAlpha(look2) then return nil end
    end
    if not C.x then return nil end
    return C.x, C.y, C.width, C.rt
end

function M.captures() return C.captures or 0 end
function M.failed() return C.failed == true end

return M
