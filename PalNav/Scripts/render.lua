-- render.lua: the minimap widget.
--
--   UserWidget (in viewport)
--   └ root CanvasPanel
--     ├ frame CanvasPanel            anchored to a screen corner, clipped
--     │ ├ backdrop                   disc (round) or Border (square)
--     │ ├ terrain                    one Image (square), or one Image per
--     │ │                            clipped strip (round, see below)
--     │ ├ view cone
--     │ ├ marker pool                badge + glyph per slot, allocated once
--     │ ├ player arrow               always centred
--     │ ├ bezel                      ring image (round) or 4 bars (square)
--     │ ├ N / scale labels
--     │ └ edit handles               move button, resize grip (edit mode)
--     ├ toast                        short feedback text under the map
--     └ hint                         edit-mode instructions
--
-- ROUND MASK. UMG clips to rectangles only. The terrain is cut into ~25
-- horizontal strips, each a clipped CanvasPanel as wide as the circle at
-- that height, each holding its own copy of the terrain quad. Strip heights
-- are chosen so every strip corner lands inside the bezel band (radius
-- 1.0 .. 1.04 of the map) and no gap opens inside the circle, so the bezel
-- hides the stair-step completely. Same idea as PalMiniMap 2.x (MIT).
--
-- PERFORMANCE. Each widget property is cached and only written when it
-- changes; markers are culled by arithmetic before any widget is touched;
-- nothing is allocated per frame on the hot path; no asset is ever loaded
-- outside build().

local guard   = require("guard")
local map     = require("map")
local markers = require("markers")

local M = {}

local VIS = { visible = 0, collapsed = 1, hidden = 2, hitTestInvisible = 3, selfHitTestInvisible = 4 }
local CLIP = 1

local UI = "/Game/Pal/Texture/UI/InGame/"
local function ui(n) return UI .. n .. "." .. n end

M.GAME_TEX = {
    member  = ui("T_icon_map_member"),
    travel  = ui("T_icon_compass_Teleport"),
    dungeon = ui("T_icon_compass_dungeon"),
    tower   = ui("T_icon_compass_tower"),
    base    = ui("T_icon_compass_camp"),
    camp    = ui("T_icon_compass_EnemyCamp"),
    alpha   = ui("T_icon_compass_boss"),
}

local RING_INNER = 0.93    -- ring.png inner edge, fraction of its half-size
local DISC_EDGE  = 0.93    -- disc.png edge, fraction of its half-size
local STRIP_R    = 1.03    -- strip corners reach this far (x map radius); band ends at 1.04

local S = { built = false }
M.state = S

local Z_NORMAL, Z_EDIT = -10, 100   -- under the HUD; above it while editing

-- -------------------------------------------------------------------
-- reflection helpers (hoisted; pass args instead of closing over them)
-- -------------------------------------------------------------------
local V2 = { X = 0.0, Y = 0.0 }
local LC = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }

local function rPos(s, x, y) V2.X, V2.Y = x, y; s:SetPosition(V2) end
local function rSize(s, w, h) V2.X, V2.Y = w, h; s:SetSize(V2) end
local function rPivot(w, x, y) V2.X, V2.Y = x, y; w:SetRenderTransformPivot(V2) end
local function rAngle(w, a) w:SetRenderTransformAngle(a) end
local function rVis(w, v) w:SetVisibility(v) end
local function rBrush(w, t) w:SetBrushFromTexture(t, false) end
local function rTint(w) w:SetColorAndOpacity(LC) end
local function rBrushColor(w) w:SetBrushColor(LC) end
local function rZ(s, z) s:SetZOrder(z) end
local function rOpacity(w, a) w:SetRenderOpacity(a) end
local function rText(w, t) w:SetText(FText(t)) end
local function rAddChild(c, w) return c:AddChildToCanvas(w) end
local function rAutoSize(s, on) s:SetAutoSize(on) end
local function rAlign(s, x, y) V2.X, V2.Y = x, y; s:SetAlignment(V2) end
local function rAnchors(s, x, y)
    s:SetAnchors({ Minimum = { X = x, Y = y }, Maximum = { X = x, Y = y } })
end
local function rClip(w) w:SetClipping(CLIP) end
local function rPressed(b) return b:IsPressed() end
local function rHovered(b) return b:IsHovered() end
local function rBtnColor(b) b:SetBackgroundColor(LC) end
local function rTextColor(w)
    w:SetColorAndOpacity({ SpecifiedColor = LC, ColorUseRule = 0 })
end
local function rShadow(w)
    w:SetShadowOffset({ X = 1.0, Y = 1.0 })
    w:SetShadowColorAndOpacity({ R = 0.0, G = 0.0, B = 0.0, A = 0.85 })
end
local function rFontSize(w, size)
    local f = w.Font
    f.Size = size
    w:SetFont(f)
end
local function rJustify(w, j) w:SetJustification(j) end

local function color(c, a)
    LC.R, LC.G, LC.B = c[1] or 1, c[2] or 1, c[3] or 1
    LC.A = a or c[4] or 1
end

local classCache = {}
local function cls(path)
    local c = classCache[path]
    if c ~= nil and guard.alive(c) then return c end
    c = guard.get(StaticFindObject, path)
    classCache[path] = c
    return c
end

local function new(kind)
    local c = cls("/Script/UMG." .. kind)
    if c == nil or S.tree == nil then return nil end
    return guard.get(StaticConstructObject, c, S.tree)
end

-- a widget record caches every property we write
local function rec(w, slot)
    return { w = w, s = slot, x = nil, y = nil, sw = nil, sh = nil,
             px = nil, py = nil, a = nil, vis = nil, tex = nil, col = nil, op = nil }
end

local function add(parent, w, z)
    if w == nil or parent == nil then return nil end
    local slot = guard.get(rAddChild, parent, w)
    if slot == nil then return nil end
    pcall(rAutoSize, slot, false)
    pcall(rAlign, slot, 0, 0)
    if z then pcall(rZ, slot, z) end
    return rec(w, slot)
end

local function pos(r, x, y)
    if r and (r.x ~= x or r.y ~= y) then
        pcall(rPos, r.s, x, y); r.x, r.y = x, y
    end
end
local function size(r, w, h)
    if r and (r.sw ~= w or r.sh ~= h) then
        pcall(rSize, r.s, w, h); r.sw, r.sh = w, h
    end
end
local function rect(r, x, y, w, h) pos(r, x, y); size(r, w, h) end
local function pivot(r, x, y)
    if r and (r.px ~= x or r.py ~= y) then
        pcall(rPivot, r.w, x, y); r.px, r.py = x, y
    end
end
local function angle(r, a)
    if r and r.a ~= a then pcall(rAngle, r.w, a); r.a = a end
end
local function vis(r, v)
    if r and r.vis ~= v then pcall(rVis, r.w, v); r.vis = v end
end
local function show(r, on) vis(r, on and VIS.hitTestInvisible or VIS.collapsed) end
local function brush(r, t)
    if r and t and r.tex ~= t and guard.alive(t) then
        if pcall(rBrush, r.w, t) then r.tex = t end
    end
end

-- Keep a texture alive for as long as the minimap exists. Lua references
-- are invisible to Unreal's garbage collector: a texture PalNav loaded
-- (imported PNGs, game icons pulled in with LoadAsset) was only held by
-- whichever Image happened to show it. Once no marker of that kind was on
-- the map, the GC freed it, and the next SetBrushFromTexture handed Slate
-- a dangling pointer. The game crashed while drawing it (IsA on a freed
-- object, EXCEPTION_ACCESS_VIOLATION reading 0x38). A collapsed Image per
-- texture inside our own widget tree is a reference the GC can see.
local function keep(t, key)
    if not (t and S.root) then return end
    S.kept = S.kept or {}
    if S.kept[key] then return end
    -- every texture is listed for the GC test (M.gcTest), kept or not
    S.loaded = S.loaded or {}
    S.loaded[#S.loaded + 1] = { key = key, t = t }
    local r = add(S.root, new("Image"), 0)
    if r then
        vis(r, VIS.collapsed)
        if pcall(rBrush, r.w, t) then S.kept[key] = true end
    end
end
-- colour as a table identity; callers pass long-lived tables
local function tint(r, c, a)
    if r and (r.col ~= c or r.op ~= a) then
        color(c, a); pcall(rTint, r.w); r.col, r.op = c, a
    end
end
local function opacity(r, a)
    if r and r.ro ~= a then pcall(rOpacity, r.w, a); r.ro = a end
end
local function text(r, t)
    if r and r.txt ~= t then pcall(rText, r.w, t); r.txt = t end
end

-- -------------------------------------------------------------------
-- textures
-- -------------------------------------------------------------------
local function gameTexture(path)
    local t = guard.get(StaticFindObject, path)
    if not guard.alive(t) and LoadAsset then
        guard.get(LoadAsset, path)   -- synchronous: build() only
        t = guard.get(StaticFindObject, path)
    end
    if guard.alive(t) then keep(t, path); return t end
    return nil
end

-- The terrain is one texture magnified across the map, so which mip level
-- is resident decides sharp versus mush. Pin the full chain and skip the
-- streaming bias (same fix as PalMiniMap 2.x, MIT). Only for the map:
-- doing it to icons would waste VRAM on texels that get scaled away.
local function rPinMips(t)
    t.bForceMiplevelsToBeResident = true
    t.bIgnoreStreamingMipBias = true
end
local function rGlobalPin(t) t.bGlobalForceMipLevelsToBeResident = true end
local function rTrilinear(t) t.Filter = 2 end
local function rSizeX(t) return t:Blueprint_GetSizeX() end

local function rForceResident(t) t:SetForceMipLevelsToBeResident(3600.0, 0) end

local function pinTexture(t)
    pcall(rPinMips, t)
    pcall(rForceResident, t)
    pcall(rGlobalPin, t)
    pcall(rTrilinear, t)
end

local function fileTexture(name, dir, world)
    if not dir then return nil end
    local lib = cls("/Script/Engine.Default__KismetRenderingLibrary")
    if lib == nil then return nil end
    local path = dir .. "../icons/" .. name
    local t = guard.get(function() return lib:ImportFileAsTexture2D(world, path) end)
    if guard.alive(t) then keep(t, path); return t end
    guard.log("could not load " .. path)
    return nil
end

-- -------------------------------------------------------------------
-- round-mask strips, in units of the map radius
-- -------------------------------------------------------------------
local function stripLayout()
    local R2 = STRIP_R * STRIP_R
    local out, y = {}, -1.0
    while y < 1.0 - 1e-6 and #out < 64 do
        local lo, hi = 0.0, 1.0 - y
        for _ = 1, 30 do
            local h = (lo + hi) / 2
            local y1 = y + h
            local dn = (y <= 0 and y1 >= 0) and 0 or math.min(math.abs(y), math.abs(y1))
            local df = math.max(math.abs(y), math.abs(y1))
            if df * df - dn * dn <= R2 - 1 then lo = h else hi = h end
        end
        local h = math.max(lo, 0.005)
        local y1 = math.min(1.0, y + h)
        local df = math.max(math.abs(y), math.abs(y1))
        out[#out + 1] = { y = y, h = y1 - y, w = math.sqrt(math.max(0, R2 - df * df)) }
        y = y1
    end
    return out
end

-- -------------------------------------------------------------------
-- build / destroy
-- -------------------------------------------------------------------
-- The widget is also recorded in a UE4SS shared variable. Those survive a
-- hot reload (Ctrl+R), so the fresh copy of the mod can find and remove the
-- old map instead of leaving two on screen. See main.lua.
local SHARED = "PalNav.Widget"
local function share(w)
    if ModRef then pcall(function() ModRef:SetSharedVariable(SHARED, w) end) end
end

function M.removeLeftover()
    if not ModRef then return end
    local ok, w = pcall(function() return ModRef:GetSharedVariable(SHARED) end)
    if ok and w ~= nil and guard.alive(w) then
        guard.get(function() w:RemoveFromParent() end)
        guard.log("removed the map left over from before a reload")
    end
    share(nil)
end

function M.destroy()
    if S.widget and guard.alive(S.widget) then
        guard.get(function() S.widget:RemoveFromParent() end)
    end
    share(nil)
    for k in pairs(S) do S[k] = nil end
    S.built = false
    classCache = {}
end

local function poolSize(cfg)
    return math.floor(cfg.maxPalIcons) + 140
end
local LABELS = 12   -- distance labels for pinned markers
local TIP_LINES = 8 -- groups listed in the hover tooltip (then "+N more")
local NAMES = 8      -- player name labels on the map
local COMPASS = 8    -- player marks on the compass bar

-- font size scaled by the text size setting (fonts are set at build)
local function fs(cfg, base) return math.max(6, math.floor(base * cfg.textScale + 0.5)) end

-- -------------------------------------------------------------------
-- resolution: every PNG ships at several sizes (name@SIZE.png); each is
-- loaded at the smallest size that covers it on screen in real pixels
-- (UI units x the viewport's DPI scale), so nothing is stretched up
-- -------------------------------------------------------------------
local VARIANTS = {
    ring = { 512, 1024, 2048 }, disc = { 512, 1024, 2048 }, cone = { 256, 512, 1024 },
}
local GLYPH = { 64, 128, 256 }
local FILES = { "ring", "disc", "cone", "arrow", "dot", "badge", "handle",
                "pin", "flag", "star", "diamond", "cross", "excl" }

local function pickSize(name, px)
    local v = VARIANTS[name] or GLYPH
    for _, s in ipairs(v) do if s >= px then return s end end
    return v[#v]
end

-- real pixels each image covers at the current settings
local function needPx(cfg, name, dpi)
    if name == "ring" or name == "disc" then return cfg.size * dpi end
    if name == "cone" then return cfg.size * 0.55 * dpi end
    if name == "handle" then return 24 * dpi end
    -- markers: the largest a glyph can be drawn (size multiplier, badge)
    local base = math.max(cfg.poiIconSize, cfg.playerIconSize, cfg.palDotSize)
    local mult = 1
    for _, m in pairs(cfg.markers) do if m.size > mult then mult = m.size end end
    return base * cfg.iconScale * mult * 1.3 * dpi
end

local function texKey(cfg, dpi)
    local parts = {}
    for i, n in ipairs(FILES) do parts[i] = pickSize(n, needPx(cfg, n, dpi)) end
    return table.concat(parts, ",")
end

local wll
local function rViewScale(l, w) return l:GetViewportScale(w) end
local function viewportScale(world)
    if not guard.alive(wll) then wll = guard.get(StaticFindObject, "/Script/UMG.Default__WidgetLayoutLibrary") end
    local v = wll and world and guard.get(rViewScale, wll, world)
    if type(v) == "number" and v > 0.1 and v < 20 then return v end
    return nil
end

function M.needsRebuild(cfg)
    return not S.built or S.shape ~= cfg.shape or S.poolN ~= poolSize(cfg)
        or S.textScale ~= cfg.textScale
        or S.texKey ~= texKey(cfg, S.dpi or 1)
        or not guard.alive(S.widget)
end

local function newText(parent, z, sz)
    local r = add(parent, new("TextBlock"), z)
    if r then
        pcall(rAutoSize, r.s, true)
        pcall(rShadow, r.w)
        if sz then pcall(rFontSize, r.w, sz) end
    end
    return r
end

-- a visible pill button with a caption (edit mode: MOVE, CENTER)
local PILL = { 0.10, 0.06, 0.22, 0.88 }
local function pillButton(parent, z, caption, cfg)
    local r = add(parent, new("Button"), z)
    if r then
        color(PILL); pcall(rBtnColor, r.w)
        local t = new("TextBlock")
        if t then
            pcall(rFontSize, t, fs(cfg, 10))
            pcall(rText, t, caption)
            color({ 0.55, 0.95, 1.0 }, 1.0); pcall(rTextColor, t)
            pcall(function() r.w:SetContent(t) end)
        end
        vis(r, VIS.collapsed)
    end
    return r
end

local function newButton(parent, z)
    local r = add(parent, new("Button"), z)
    if r then
        color({ 1, 1, 1 }, 0.0)
        pcall(rBtnColor, r.w)
        vis(r, VIS.collapsed)
    end
    return r
end

function M.build(pc, cfg, dir)
    M.destroy()
    local world = guard.get(function() return pc:GetWorld() end)
    local wbl = cls("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uw = cls("/Script/UMG.UserWidget")
    if not (world and wbl and uw) then return false end
    local widget = guard.get(function() return wbl:Create(world, uw, pc) end)
    if not guard.alive(widget) then
        guard.log("could not create the widget")
        return false
    end
    S.widget = widget
    share(widget)
    S.tree = guard.get(function() return widget.WidgetTree end)
    if not S.tree then M.destroy(); return false end

    local root = new("CanvasPanel")
    if not root then M.destroy(); return false end
    guard.get(function() S.tree.RootWidget = root end)
    pcall(rVis, root, VIS.selfHitTestInvisible)
    S.root = root

    local frameW = new("CanvasPanel")
    S.frame = add(root, frameW, 1)
    if not S.frame then M.destroy(); return false end
    pcall(rClip, frameW)
    vis(S.frame, VIS.selfHitTestInvisible)

    local round = cfg.shape == "round"
    S.shape = cfg.shape

    -- textures
    S.tex = {}
    for k, p in pairs(M.GAME_TEX) do S.tex[k] = gameTexture(p) end
    S.terrainTex = gameTexture(map.texture)
    if S.terrainTex then pinTexture(S.terrainTex) end
    S.tpm, S.sizeTries = nil, 0
    S.dpi = S.dpiNext or viewportScale(world) or 1.0
    S.texKey = texKey(cfg, S.dpi)
    for _, f in ipairs(FILES) do
        local px = pickSize(f, needPx(cfg, f, S.dpi))
        S.tex[f] = fileTexture(string.format("%s@%d.png", f, px), dir, world)
    end
    guard.log(string.format("DPI scale %.2f; art %s", S.dpi, S.texKey))
    if not S.terrainTex then guard.log("world map texture not found; markers only") end
    -- if the shipped PNGs could not be imported, fall back to game art
    -- rather than drawing untextured (white) squares
    S.tex.arrow = S.tex.arrow or gameTexture(ui("T_icon_map_player"))
    S.tex.dot = S.tex.dot or S.tex.member

    -- each marker type's glyph; game glyphs sit on a badge, PalNav's own
    -- glyphs carry their outline and stand alone
    S.cat = {}
    for _, c in ipairs(markers.LIST) do
        local kind, name = c.tex:match("^(%a+):(.+)$")
        local t, badge
        if kind == "game" then
            t = gameTexture(ui(name)); badge = true
        else
            t = S.tex[name]; badge = false
        end
        if not t then t, badge = S.tex.dot, false end
        S.cat[c.id] = { tex = t, badge = badge }
    end
    -- the 17 icons a custom or guild marker can carry (IconType 0..16):
    -- the game's compass sheet T_icon_compass_00..16
    S.markerIcons = {}
    for i = 0, 16 do
        local tx = gameTexture(ui(string.format("T_icon_compass_%02d", i)))
        if tx then S.markerIcons[i] = { tex = tx, badge = true } end
    end

    -- backdrop
    if round then
        S.backdrop = add(frameW, new("Image"), 0)
        brush(S.backdrop, S.tex.disc)
    else
        S.backdrop = add(frameW, new("Border"), 0)
    end

    -- terrain
    S.strips = {}
    if S.terrainTex then
        if round then
            S.stripLayout = stripLayout()
            for i, g in ipairs(S.stripLayout) do
                local panel = new("CanvasPanel")
                local pr = add(frameW, panel, 1)
                if pr then
                    pcall(rClip, panel)
                    local ir = add(panel, new("Image"), 0)
                    brush(ir, S.terrainTex)
                    S.strips[i] = { p = pr, i = ir, g = g }
                end
            end
        else
            local ir = add(frameW, new("Image"), 1)
            brush(ir, S.terrainTex)
            S.strips[1] = { p = nil, i = ir, g = nil }
        end
    end

    -- view cone
    S.cone = add(frameW, new("Image"), 5)
    brush(S.cone, S.tex.cone)

    -- marker pool
    S.pool = {}
    local n = poolSize(cfg)
    for i = 1, n do
        local bg = add(frameW, new("Image"), 8)
        local fg = add(frameW, new("Image"), 9)
        if fg then
            show(bg, false); show(fg, false)
            pivot(fg, 0.5, 0.5)
            S.pool[i] = { bg = bg, fg = fg, on = false, bgOn = false }
        end
    end
    S.poolN = n
    S.textScale = cfg.textScale
    S.labels = {}
    for i = 1, LABELS do
        local l = newText(frameW, 20, fs(cfg, 13))
        if l then
            show(l, false)
            pcall(rAlign, l.s, 0.5, 0.5)
            S.labels[i] = l
        end
    end

    S.names = {}
    for i = 1, NAMES do
        local l = newText(frameW, 21, fs(cfg, 12))
        if l then
            show(l, false)
            pcall(rAlign, l.s, 0.5, 0)
            pcall(rJustify, l.w, 1)
            S.names[i] = l
        end
    end
    S.compass = {}
    for i = 1, COMPASS do
        local d = add(root, new("Image"), 30)
        local t = newText(root, 31, fs(cfg, 11))
        if d and t then
            for _, e in ipairs({ d, t }) do pcall(rAnchors, e.s, 0.5, 0) end
            pcall(rAlign, t.s, 0.5, 0)
            pcall(rJustify, t.w, 1)
            show(d, false); show(t, false)
            S.compass[i] = { dot = d, txt = t }
        end
    end

    -- player
    S.player = add(frameW, new("Image"), 50)
    brush(S.player, S.tex.arrow)

    -- bezel
    if round then
        S.ring = add(frameW, new("Image"), 60)
        brush(S.ring, S.tex.ring)
    else
        S.bars = {}
        for i = 1, 4 do S.bars[i] = add(frameW, new("Border"), 60) end
    end

    -- labels
    S.north = newText(frameW, 70, fs(cfg, 15))
    text(S.north, "N")
    pcall(rAlign, S.north and S.north.s, 0.5, 0.5)
    S.scale = newText(frameW, 70, fs(cfg, 12))
    pcall(rAlign, S.scale and S.scale.s, 0.5, 1.0)

    -- edit handles
    S.moveBtn = newButton(frameW, 90)
    S.grip = add(frameW, new("Image"), 95)
    brush(S.grip, S.tex.handle)
    show(S.grip, false)
    S.gripBtn = newButton(frameW, 96)
    S.barBtn = pillButton(frameW, 97, "MOVE", cfg)
    S.centerBtn = pillButton(frameW, 97, "CENTER", cfg)

    -- outside the frame
    S.toast = newText(root, 5, fs(cfg, 16))
    show(S.toast, false)
    S.hint = newText(root, 5, fs(cfg, 10))
    show(S.hint, false)

    -- hover tooltip (edit mode): a dark box with one line per group
    S.tip = add(root, new("Border"), 200)
    if S.tip then
        pcall(rAutoSize, S.tip.s, true)
        color({ 0.03, 0.02, 0.08 }, 0.92); pcall(rBrushColor, S.tip.w)
        pcall(function() S.tip.w:SetPadding({ Left = 12, Top = 8, Right = 12, Bottom = 8 }) end)
        local vb = new("VerticalBox")
        pcall(function() S.tip.w:SetContent(vb) end)
        S.tipLines = {}
        for i = 1, TIP_LINES + 1 do
            local t = new("TextBlock")
            if t and vb then
                pcall(function() vb:AddChildToVerticalBox(t) end)
                local tr = rec(t, nil)
                pcall(rFontSize, t, fs(cfg, i == 1 and 14 or 13))
                pcall(rShadow, t)
                S.tipLines[i] = tr
            end
        end
        show(S.tip, false)
    end

    -- below the game's HUD (z 0), so quest trackers and prompts always
    -- draw over the map rather than under it
    guard.get(function() widget:AddToViewport(Z_NORMAL) end)
    S.wvis = nil
    S.built = true
    S.layoutKey = nil
    M.applyLayout(cfg, true)
    guard.log(string.format("minimap built (%s, %d strips, %d marker slots)",
        cfg.shape, #S.strips, #S.pool))
    return true
end

-- -------------------------------------------------------------------
-- layout: corner, size, shape geometry, colours
-- -------------------------------------------------------------------
local ANCHOR = { TL = { 0, 0 }, TR = { 1, 0 }, BL = { 0, 1 }, BR = { 1, 1 } }
M.ANCHOR = ANCHOR

-- radius of the visible map in UI units
local function radius(cfg)
    local half = cfg.size / 2
    if cfg.shape == "round" then return half * RING_INNER end
    return half
end
M.radius = radius

local EDIT_BORDER = { 0.10, 0.90, 1.00, 1.0 }
local WHITE = { 1, 1, 1, 1 }

function M.applyLayout(cfg, force)
    if not S.built then return end
    local key = cfg.corner .. "|" .. cfg.offsetX .. "|" .. cfg.offsetY .. "|" .. cfg.size
        .. "|" .. cfg.opacity .. "|" .. cfg.mapOpacity .. "|" .. cfg.backdropOpacity
        .. "|" .. cfg.borderSize .. "|" .. tostring(S.editing) .. "|" .. cfg.terrainTint[1]
        .. cfg.terrainTint[2] .. cfg.terrainTint[3] .. "|" .. cfg.colorBackdrop[1]
    if not force and key == S.layoutKey then return end
    S.layoutKey = key

    local a = ANCHOR[cfg.corner] or ANCHOR.TR
    local sz = cfg.size
    local half = sz / 2
    local r = radius(cfg)

    pcall(rAnchors, S.frame.s, a[1], a[2])
    pcall(rAlign, S.frame.s, a[1], a[2])
    local ox = a[1] == 0 and cfg.offsetX or -cfg.offsetX
    local oy = a[2] == 0 and cfg.offsetY or -cfg.offsetY
    S.frame.x, S.frame.sw = nil, nil
    rect(S.frame, ox, oy, sz, sz)
    opacity(S.frame, cfg.opacity)

    -- backdrop
    if S.shape == "round" then
        local d = (r * STRIP_R) / DISC_EDGE * 2
        rect(S.backdrop, half - d / 2, half - d / 2, d, d)
        S.backdrop.col = nil
        tint(S.backdrop, cfg.colorBackdrop, cfg.backdropOpacity)
    else
        rect(S.backdrop, 0, 0, sz, sz)
        color(cfg.colorBackdrop, cfg.backdropOpacity)
        pcall(rBrushColor, S.backdrop and S.backdrop.w)
    end

    -- strips
    for _, st in ipairs(S.strips) do
        if st.p then
            local g = st.g
            local x0 = half - g.w * r
            local y0 = half + g.y * r
            st.x0, st.y0 = x0, y0
            -- round outward by a pixel so neighbours never leave a seam
            rect(st.p, math.floor(x0), math.floor(y0),
                 math.ceil(g.w * 2 * r) + 1, math.ceil(g.h * r) + 1)
            st.x0, st.y0 = math.floor(x0), math.floor(y0)
        else
            st.x0, st.y0 = 0, 0
        end
        st.i.col = nil
        tint(st.i, cfg.terrainTint, cfg.mapOpacity)
    end

    -- bezel
    if S.ring then
        rect(S.ring, 0, 0, sz, sz)
        tint(S.ring, S.editing and EDIT_BORDER or cfg.colorBezel, 1.0)
    elseif S.bars then
        local bw = S.editing and math.max(3, cfg.borderSize + 2) or cfg.borderSize
        local rects = { { 0, 0, sz, bw }, { 0, sz - bw, sz, bw }, { 0, 0, bw, sz }, { sz - bw, 0, bw, sz } }
        for i, b in ipairs(S.bars) do
            local q = rects[i]
            rect(b, q[1], q[2], q[3], q[4])
            color(S.editing and EDIT_BORDER or cfg.colorBezel, 1.0)
            pcall(rBrushColor, b.w)
            show(b, bw > 0)
        end
    end

    -- labels
    if S.north then
        color(cfg.colorNorth, 1.0); pcall(rTextColor, S.north.w)
    end
    if S.scale then
        color({ 0.9, 0.9, 1.0 }, 0.9); pcall(rTextColor, S.scale.w)
        pos(S.scale, half, S.shape == "round" and half + r * 0.93 or sz - 4)
    end


    -- edit handles
    rect(S.moveBtn, 0, 0, sz, sz)
    local g = 24
    -- grip on the corner away from the anchor: dragging it outward grows the map
    local gx = a[1] == 0 and (sz - g) or 0
    local gy = a[2] == 0 and (sz - g) or 0
    if S.shape == "round" then
        local k = 0.5 + 0.5 * 0.7071 * RING_INNER
        gx = (a[1] == 0 and sz * k or sz * (1 - k)) - g / 2
        gy = (a[2] == 0 and sz * k or sz * (1 - k)) - g / 2
    end
    rect(S.grip, gx, gy, g, g)
    rect(S.gripBtn, gx - 6, gy - 6, g + 12, g + 12)
    -- MOVE sits near the top inside the bezel, CENTER under it
    local bw, bh = 76 * cfg.textScale, 22 * cfg.textScale
    local by = S.shape == "round" and sz * 0.14 or 10
    rect(S.barBtn, half - bw / 2, by, bw, bh)
    rect(S.centerBtn, half - bw / 2, by + bh + 4, bw, bh)

    -- toast and hint sit just outside the map, toward the screen centre
    local below = a[2] == 0
    for _, t in ipairs({ S.toast, S.hint }) do
        if t then
            pcall(rAnchors, t.s, a[1], a[2])
            pcall(rAlign, t.s, a[1] == 0 and 0 or 1, below and 0 or 1)
        end
    end
    local tx = ox
    local ty = below and (oy + sz + 6) or (oy - sz - 6)
    pos(S.toast, tx, ty)
    pos(S.hint, tx, below and (ty + 22) or (ty - 22))
    color({ 1.0, 0.85, 0.95 }, 1.0); pcall(rTextColor, S.toast and S.toast.w)
    color({ 0.78, 0.76, 0.92 }, 0.6); pcall(rTextColor, S.hint and S.hint.w)
end

-- closest zoom (metres to edge) before the map texture is magnified more
-- than 1.6x; nil until the texture size is known
function M.minRange(cfg)
    if not S.tpm then return nil end
    -- real pixels per metre at most 1.4x the texture's texels per metre
    return radius(cfg) * (S.dpi or 1) / (1.4 * S.tpm)
end

-- -------------------------------------------------------------------
-- per-frame update
-- -------------------------------------------------------------------
local used = 0

-- place pool slot at frame-local centre (cx, cy)
local function put(tex, cx, cy, sz, ang, col, alpha, badge, badgeCol)
    used = used + 1
    local e = S.pool[used]
    if not e then return end
    local fg = e.fg
    brush(fg, tex)
    size(fg, sz, sz)
    pos(fg, cx - sz / 2, cy - sz / 2)
    angle(fg, ang)
    tint(fg, col, alpha)
    if not e.on then show(fg, true); e.on = true end
    if badge and S.tex.badge then
        local bg = e.bg
        local bs = sz * 1.3
        brush(bg, S.tex.badge)
        size(bg, bs, bs)
        pos(bg, cx - bs / 2, cy - bs / 2)
        tint(bg, badgeCol, alpha)
        if not e.bgOn then show(bg, true); e.bgOn = true end
    elseif e.bgOn then
        show(e.bg, false); e.bgOn = false
    end
end

local labelsUsed = 0
local LABEL_COL = { 1.0, 1.0, 1.0 }

local function fmtDist(units)
    local m = units / 100
    if m >= 1000 then return string.format("%.1fkm", m / 1000) end
    return string.format("%dm", math.floor(m / 10 + 0.5) * 10)
end

-- distance text just inside a pinned marker, toward the map centre
local function label(cx, cy, half, sz, units, col, prefix)
    labelsUsed = labelsUsed + 1
    local l = S.labels and S.labels[labelsUsed]
    if not l then return end
    local dx, dy = cx - half, cy - half
    local d = math.sqrt(dx * dx + dy * dy)
    if d > 0 then dx, dy = dx / d, dy / d end
    local off = sz * 0.9 + 14
    pos(l, math.floor(cx - dx * off + 0.5), math.floor(cy - dy * off + 0.5))
    text(l, prefix and (prefix .. " " .. fmtDist(units)) or fmtDist(units))
    if l.col ~= col then color(col, 1.0); pcall(rTextColor, l.w); l.col = col end
    if not l.on then show(l, true); l.on = true end
end

-- one marker at world (x, y). Returns nothing; draws, pins or skips it
-- according to its type's settings.
-- what was drawn where, for the edit-mode hover tooltip (only filled while
-- editing; entries are reused, nothing is allocated per frame after warm-up)
local hits, hitN = {}, 0
local function hit(cx, cy, sz, id, name, d2)
    hitN = hitN + 1
    local h = hits[hitN]
    if not h then h = {}; hits[hitN] = h end
    h.x, h.y, h.r, h.id, h.name, h.d = cx, cy, sz / 2, id, name, math.sqrt(d2)
end

-- -------------------------------------------------------------------
-- player names
-- -------------------------------------------------------------------
local CHAR = utf8 and utf8.charpattern or "[%z\1-\127\194-\244][\128-\191]*"
local function chars(s, n)
    local out, k = {}, 0
    for ch in s:gmatch(CHAR) do
        k = k + 1
        if k > n then break end
        out[k] = ch
    end
    return table.concat(out), k > n
end
local shortCache, fullCache = {}, {}
-- "Vertigo" -> "Ve", "Mommy Milky" -> "MM"
function M.shortName(n)
    local c = shortCache[n]
    if c then return c end
    local words = {}
    for w in n:gmatch("[^%s_%-%.]+") do words[#words + 1] = w end
    if #words >= 2 then
        c = chars(words[1], 1):upper() .. chars(words[2], 1):upper()
    else
        c = chars(n, 2)
    end
    shortCache[n] = c
    return c
end
-- at most 16 characters
function M.fullName(n)
    local c = fullCache[n]
    if c then return c end
    local head, cut = chars(n, 15)
    if cut and select(2, chars(n, 16)) then c = head .. "\u{2026}" else c = n end
    fullCache[n] = c
    return c
end

-- names under the players drawn inside the map; two players close
-- together on the map get two letters each instead of full names
local onMap = {}
local function nameLabels(cfg, n, sz, col)
    local pool = S.names or {}
    local near = 64 * cfg.textScale
    for i = 1, #pool do
        local l = pool[i]
        local e = i <= n and onMap[i]
        if e then
            local crowded = false
            for j = 1, n do
                if j ~= i then
                    local o = onMap[j]
                    local dx, dy = o.x - e.x, o.y - e.y
                    if dx * dx + dy * dy < near * near then crowded = true; break end
                end
            end
            text(l, crowded and M.shortName(e.name) or M.fullName(e.name))
            pos(l, math.floor(e.x + 0.5), math.floor(e.y + sz * 0.55 + 2))
            if l.col ~= col then color(col, 1.0); pcall(rTextColor, l.w); l.col = col end
            if not l.on then show(l, true); l.on = true end
        elseif l.on then
            show(l, false); l.on = false
        end
    end
end

-- -------------------------------------------------------------------
-- compass: other players on the game's compass bar, drawn by PalNav on
-- top of it. The bar is centred on the screen, cfg.compassScale UI units
-- per degree of turn, following the camera.
-- -------------------------------------------------------------------
local compassList = {}
local DIM = 0.45
local function compass(cfg, src, p)
    local pool = S.compass
    if not pool then return end
    local n = 0
    local pm = cfg.markers.players
    if cfg.compassPlayers and pm.show then
        local span, k = cfg.compassSpan, cfg.compassScale
        for i = 1, #src.players do
            local q = src.players[i]
            local wx, wy = q.x - p.x, q.y - p.y
            local d2 = wx * wx + wy * wy
            if (pm.range <= 0 or d2 <= (pm.range * 100) ^ 2) and n < #pool then
                -- bearing clockwise from +X (north on the map), relative
                -- to where the camera looks
                local rel = math.deg(math.atan(wy, wx)) - p.yaw
                rel = (rel + 180) % 360 - 180
                local edge = math.abs(rel) > span
                if edge then rel = rel > 0 and span or -span end
                n = n + 1
                local e = compassList[n]
                if not e then e = {}; compassList[n] = e end
                e.x, e.edge, e.name, e.d = rel * k, edge, q.name, math.sqrt(d2)
            end
        end
    end
    local near = 56 * cfg.textScale
    local isz = math.floor(22 * cfg.iconScale + 0.5)
    local look = S.cat and S.cat.players
    for i = 1, #pool do
        local c = pool[i]
        local e = i <= n and compassList[i]
        if e then
            local crowded = false
            for j = 1, n do
                if j ~= i and math.abs(compassList[j].x - e.x) < near then crowded = true; break end
            end
            local nm = e.name and (crowded and M.shortName(e.name) or M.fullName(e.name)) or nil
            local x = math.floor(e.x + 0.5)
            local a = e.edge and DIM or 1.0
            if look then brush(c.dot, look.tex) end
            rect(c.dot, x - isz / 2, cfg.compassY - isz / 2, isz, isz)
            tint(c.dot, pm.color, a)
            text(c.txt, nm and (nm .. "\n" .. fmtDist(e.d)) or fmtDist(e.d))
            pos(c.txt, x, cfg.compassY + isz / 2 + 2)
            if c.txt.col ~= pm.color then color(pm.color, 1.0); pcall(rTextColor, c.txt.w); c.txt.col = pm.color end
            opacity(c.txt, a)
            if not c.on then show(c.dot, true); show(c.txt, true); c.on = true end
        elseif c.on then
            show(c.dot, false); show(c.txt, false); c.on = false
        end
    end
end

-- where the player sits relative to the map centre (UI units): the pan
local OX, OY = 0, 0

local function marker(m, look, x, y, ang, half, r, round, scale, rot, px, py, sz, alpha, id, name)
    local wx, wy = x - px, y - py
    local d2 = wx * wx + wy * wy
    if m.range > 0 and d2 > (m.range * 100) ^ 2 then return end
    local dx, dy = map.delta(x, y, px, py, scale)
    dx, dy = map.rotate(dx, dy, rot)
    dx, dy = dx + OX, dy + OY
    local lim = r - sz * 0.6
    local inside
    if round then inside = dx * dx + dy * dy <= lim * lim
    else inside = math.abs(dx) <= lim and math.abs(dy) <= lim end
    if inside then
        put(look.tex, half + dx, half + dy, sz, ang, m.color, alpha or 1.0, look.badge, m.color)
        if S.editing and id then hit(half + dx, half + dy, sz, id, name, d2) end
        return half + dx, half + dy, true
    elseif m.pin then
        local ext = round and math.sqrt(dx * dx + dy * dy) or math.max(math.abs(dx), math.abs(dy))
        local f = lim / ext
        local cx, cy = half + dx * f, half + dy * f
        put(look.tex, cx, cy, sz * 0.85, ang, m.color, 0.75, look.badge, m.color)
        if m.label then
            label(cx, cy, half, sz, math.sqrt(d2), m.color,
                id == "players" and name and M.shortName(name) or nil)
        end
        if S.editing and id then hit(cx, cy, sz * 0.85, id, name, d2) end
        return cx, cy, false
    end
end

-- "BP_PinkCat_C_2147" -> "Pink Cat" (the game's internal species name)
local speciesCache = {}
local function species(n)
    if not n then return nil end
    local c = speciesCache[n]
    if c then return c end
    local s = n:match("^BP_(.-)_C_%d+$") or n:match("^BP_(.-)_C$") or n:match("^(.-)_C_%d+$") or n
    s = s:gsub("^BOSS_", ""):gsub("_", " "):gsub("(%l)(%u)", "%1 %2")
    speciesCache[n] = s
    return s
end

-- GC test (debug = true; runs by itself, see M.update): force a full garbage collection, then
-- after 2 s report which of PalNav's textures the GC freed. With the
-- keep-alive in place none should be. Without it (0.4.0) the ones no
-- Image was showing at the time went, which is what crashed the game.
local ksl
function M.gcTest(now)
    if not S.built then return "minimap not built" end
    if not guard.alive(ksl) then ksl = guard.get(StaticFindObject, "/Script/Engine.Default__KismetSystemLibrary") end
    if not ksl or not pcall(function() ksl:CollectGarbage() end) then
        return "could not ask for a garbage collection"
    end
    S.gcCheckAt = now + 2.0
    guard.log(string.format("GC test: collection requested; checking %d textures in 2 s",
        #(S.loaded or {})))
    return "GC test running..."
end

local function gcCheck(now)
    if not S.gcCheckAt or now < S.gcCheckAt then return end
    S.gcCheckAt = nil
    local dead = {}
    for _, e in ipairs(S.loaded or {}) do
        if not guard.alive(e.t) then dead[#dead + 1] = e.key:match("([^/]+)$") or e.key end
    end
    local n = #(S.loaded or {})
    guard.log(string.format("GC test: %d of %d textures freed%s", #dead, n,
        #dead > 0 and (": " .. table.concat(dead, ", ")) or ""))
    M.toast(string.format("GC test: %d of %d textures freed", #dead, n), now, 6)
end

function M.update(cfg, src, now)
    if not S.built then return end
    -- debug: run the GC test by itself, 20 s after the map is built, then
    -- once a minute (a rebuild, e.g. F10, starts the count again)
    if cfg.debug then
        if not S.gcAutoAt then S.gcAutoAt = now + 20 end
        if now >= S.gcAutoAt then S.gcAutoAt = now + 60; M.gcTest(now) end
    end
    gcCheck(now)
    -- the DPI scale changes with the window size; a change rebuilds the
    -- widget at the matching art resolution (see needsRebuild)
    if now >= (S.dpiAt or 0) then
        S.dpiAt = now + 2.0
        local _, pcNow = src.pawn(now)
        local w = pcNow and guard.get(function() return pcNow:GetWorld() end)
        local v = w and viewportScale(w)
        -- unknown stays as it was: a failed read must never pick new art
        if v and math.abs(v - (S.dpi or 1)) > 0.01 then S.dpiNext = v; S.dpi = v end
        if not S.pinnedAt or now - S.pinnedAt > 1800 then
            S.pinnedAt = now
            if S.terrainTex then pcall(rForceResident, S.terrainTex) end
        end
    end
    M.applyLayout(cfg)

    local p = src.player
    local half = cfg.size / 2
    local r = radius(cfg)
    local round = S.shape == "round"
    local scale = r / (cfg.range * 100)          -- UI units per world unit
    local rot = cfg.rotate and -p.yaw or 0
    local px, py = p.x, p.y
    OX, OY = (cfg.panX or 0) * r, (cfg.panY or 0) * r

    -- learn how far the map texture can be magnified before it turns to mush
    if S.terrainTex and not S.tpm and S.sizeTries < 5 then
        S.sizeTries = S.sizeTries + 1
        local sx = guard.get(rSizeX, S.terrainTex)
        if type(sx) == "number" and sx > 0 then
            S.tpm = sx / (map.span() / 100)   -- map texels per metre
            guard.log(string.format("map texture %d px wide: %.2f texels/m, sharpest zoom %d m at size %d",
                sx, S.tpm, math.floor(M.minRange(cfg)), cfg.size))
        end
    end

    -- terrain
    if #S.strips > 0 then
        local inside = map.inside(px, py)
        local side = map.span() * scale
        local u, v = map.toUV(px, py)
        local left, top = half + OX - u * side, half + OY - v * side
        for _, st in ipairs(S.strips) do
            local ir = st.i
            if inside then
                rect(ir, left - st.x0, top - st.y0, side, side)
                -- the pivot only matters while rotated; skipping it saves
                -- one call per strip per frame in north-up mode
                if rot ~= 0 then pivot(ir, u, v) end
                angle(ir, rot)
            end
            show(ir, inside)
        end
    end

    -- view cone (only meaningful when the map does not turn with you)
    local coneSz = r * 1.1
    if S.cone then
        local on = cfg.viewCone and S.tex.cone ~= nil
        if on then
            rect(S.cone, half + OX - coneSz / 2, half + OY - coneSz / 2, coneSz, coneSz)
            pivot(S.cone, 0.5, 0.5)
            angle(S.cone, p.yaw + rot)
            tint(S.cone, cfg.colorPlayer, 0.5)
        end
        show(S.cone, on)
    end

    used = 0
    local is = cfg.iconScale

    labelsUsed = 0
    hitN = 0
    local poi = cfg.poiIconSize * is
    local M_ = cfg.markers

    -- other players first, then the marker types in their listed order
    -- (custom and guild markers before landmarks), then pals: if the pool
    -- ever runs short, pals are what gets dropped
    local pm = M_.players
    if pm.show then
        local mem = cfg.playerIconSize * is * 0.85 * pm.size
        local look = S.cat.players
        local nn = 0
        for i = 1, #src.players do
            local q = src.players[i]
            local cx, cy, inside = marker(pm, look, q.x, q.y, q.yaw + rot, half, r, round, scale,
                rot, px, py, mem, nil, "players", q.name)
            if inside and q.name and cfg.playerNames then
                nn = nn + 1
                local e = onMap[nn]
                if not e then e = {}; onMap[nn] = e end
                e.x, e.y, e.name = cx, cy, q.name
            end
        end
        nameLabels(cfg, nn, mem, pm.color)
    else
        nameLabels(cfg, 0)
    end
    compass(cfg, src, p)

    for _, c in ipairs(markers.LIST) do
        if c.src ~= "chars" then
            local list = src.static[c.id]
            local m = M_[c.id]
            if list and m.show then
                local look = S.cat[c.id]
                local icons = S.markerIcons
                local sz = poi * m.size
                for i = 1, #list do
                    local q = list[i]
                    local lk = (q.icon and icons and icons[q.icon]) or look
                    marker(m, lk, q.x, q.y, 0, half, r, round, scale, rot, px, py, sz, nil, c.id, nil)
                end
            end
        end
    end

    -- pals, interpolated between scans so they glide instead of jumping
    local dot = cfg.palDotSize * is
    local pals = src.pals
    local t = 1.0
    if src.palSpan and src.palSpan > 0 then
        t = math.min(1.0, (now - src.palAt) / src.palSpan)
    end
    for i = 1, #pals do
        local q = pals[i]
        local id = markers.PAL_KIND[q.kind]
        local m = id and M_[id]
        if m and m.show then
            local x = q.x0 + (q.x - q.x0) * t
            local y = q.y0 + (q.y - q.y0) * t
            if q.kind == "alpha" then
                marker(m, S.cat.alpha, x, y, 0, half, r, round, scale, rot, px, py, poi * m.size,
                    nil, id, S.editing and species(q.name) or nil)
            else
                marker(m, S.cat[id], x, y, 0, half, r, round, scale, rot, px, py, dot * m.size,
                    nil, id, S.editing and species(q.name) or nil)
            end
        end
    end

    for i = labelsUsed + 1, #(S.labels or {}) do
        local l = S.labels[i]
        if l.on then show(l, false); l.on = false end
    end

    -- hide what is left of the pool
    for i = used + 1, #S.pool do
        local e = S.pool[i]
        if e.on then show(e.fg, false); e.on = false end
        if e.bgOn then show(e.bg, false); e.bgOn = false end
    end

    -- the player
    local ps = cfg.playerIconSize * is
    rect(S.player, half + OX - ps / 2, half + OY - ps / 2, ps, ps)
    pivot(S.player, 0.5, 0.5)
    angle(S.player, p.yaw + rot)
    tint(S.player, cfg.colorPlayer, 1.0)

    -- north: on the bezel band (round) or inside the edge (square)
    if S.north then
        show(S.north, cfg.northMarker)
        if cfg.northMarker then
            local nx, ny = map.rotate(0, -1, rot)
            local d = round and (half * (1 + RING_INNER) / 2) or (half - 10)
            if not round then d = d / math.max(math.abs(nx), math.abs(ny)) end
            pos(S.north, math.floor(half + nx * d + 0.5), math.floor(half + ny * d + 0.5))
        end
    end

    -- scale label
    if S.scale then
        show(S.scale, cfg.scaleLabel)
        if cfg.scaleLabel then
            local m = cfg.range
            text(S.scale, m >= 1000 and string.format("%.1f km", m / 1000)
                or string.format("%d m", math.floor(m + 0.5)))
        end
    end

    -- toast fade
    if S.toastUntil then
        local left = S.toastUntil - now
        if left <= 0 then
            show(S.toast, false); S.toastUntil = nil
        else
            opacity(S.toast, math.min(1.0, left / 0.4))
        end
    end
end

-- -------------------------------------------------------------------
-- hover tooltip (edit mode)
-- -------------------------------------------------------------------
local function lighten(c) return { 0.45 + 0.55 * c[1], 0.45 + 0.55 * c[2], 0.45 + 0.55 * c[3] } end
local lightCache = setmetatable({}, { __mode = "k" })

-- lx, ly: cursor in map-local UI units; vx, vy: cursor in viewport UI
-- units; vw, vh: viewport size in UI units. nil hides the tooltip.
function M.hover(cfg, lx, ly, vx, vy, vw, vh)
    if not (S.tip and S.tipLines) then return end
    if not lx then
        if S.tipOn then show(S.tip, false); S.tipOn = false end
        return
    end
    -- everything under the cursor or close to it: stacked icons count
    -- together, and a slightly generous reach means no pixel hunting
    local pad = 6 * cfg.iconScale
    local groups, order = {}, {}
    for i = 1, hitN do
        local h = hits[i]
        local dx, dy = h.x - lx, h.y - ly
        local reach = h.r + pad
        if dx * dx + dy * dy <= reach * reach then
            local key = h.id .. "|" .. (h.name or "")
            local g = groups[key]
            if not g then
                g = { id = h.id, name = h.name, n = 0, lo = h.d, hi = h.d }
                groups[key] = g
                order[#order + 1] = g
            end
            g.n = g.n + 1
            if h.d < g.lo then g.lo = h.d end
            if h.d > g.hi then g.hi = h.d end
        end
    end
    if #order == 0 then
        if S.tipOn then show(S.tip, false); S.tipOn = false end
        return
    end
    table.sort(order, function(a, b) return a.lo < b.lo end)

    local KIND = { wildPals = "wild", ownPals = "yours", rarePals = "rare", alpha = "alpha" }
    for i = 1, TIP_LINES + 1 do
        local l = S.tipLines[i]
        local g = order[i]
        if l then
            if i == TIP_LINES + 1 and #order > TIP_LINES then
                text(l, string.format("+%d more", #order - TIP_LINES))
                local c = { 0.75, 0.73, 0.88 }
                if l.col ~= "more" then color(c, 1); pcall(rTextColor, l.w); l.col = "more" end
                show(l, true)
            elseif g and i <= TIP_LINES then
                local c = markers.BY_ID[g.id]
                local what = g.name and (KIND[g.id] and string.format("%s (%s)", g.name, KIND[g.id]) or g.name)
                if not what then
                    -- "Field bosses" -> "Field boss" for one; plural for several
                    what = g.n > 1 and c.name or (c.name:gsub("sses$", "ss"):gsub("s$", ""))
                    if g.id == "players" and g.n == 1 then what = "Player" end
                end
                local count = g.n > 1 and string.format("  x%d", g.n) or ""
                local dist = (g.hi - g.lo < 500) and fmtDist(g.lo)
                    or (fmtDist(g.lo) .. " - " .. fmtDist(g.hi))
                text(l, string.format("%s%s   %s", what, count, dist))
                local mc = cfg.markers[g.id].color
                local lc = lightCache[mc]
                if not lc then lc = lighten(mc); lightCache[mc] = lc end
                if l.col ~= lc then color(lc, 1); pcall(rTextColor, l.w); l.col = lc end
                show(l, true)
            else
                show(l, false)
            end
        end
    end

    -- beside the cursor, flipped toward the screen centre so it never
    -- runs off an edge
    local right, below = vx < vw * 0.6, vy < vh * 0.6
    pcall(rAlign, S.tip.s, right and 0 or 1, below and 0 or 1)
    pos(S.tip, vx + (right and 22 or -14), vy + (below and 22 or -14))
    if not S.tipOn then show(S.tip, true); S.tipOn = true end
end

-- for tests
function M.hitList() return hits, hitN end

function M.toast(msg, now, seconds)
    if not S.toast then return end
    text(S.toast, msg)
    show(S.toast, true)
    opacity(S.toast, 1.0)
    S.toastUntil = now + (seconds or 1.6)
end

-- whole-widget visibility; in edit mode children may take the mouse
function M.setShown(on)
    if not S.widget then return end
    local v = on and (S.editing and VIS.selfHitTestInvisible or VIS.hitTestInvisible)
        or VIS.collapsed
    if S.wvis ~= v then pcall(rVis, S.widget, v); S.wvis = v end
end

function M.setEditing(on, cfg)
    S.editing = on
    if not on then M.hover(cfg, nil) end
    S.layoutKey = nil
    -- While editing, sit above the HUD so no HUD layer can take the clicks,
    -- and let children (the move button and grip) be hit-tested. Applied
    -- here directly: the caller's shown/hidden state does not change.
    if S.widget and guard.alive(S.widget) then
        guard.get(function() S.widget:RemoveFromParent() end)
        guard.get(function() S.widget:AddToViewport(on and Z_EDIT or Z_NORMAL) end)
        local v = on and VIS.selfHitTestInvisible or VIS.hitTestInvisible
        pcall(rVis, S.widget, v)
        S.wvis = v
    end
    vis(S.moveBtn, on and VIS.visible or VIS.collapsed)
    vis(S.gripBtn, on and VIS.visible or VIS.collapsed)
    vis(S.barBtn, on and VIS.visible or VIS.collapsed)
    M.showCenter(on and ((cfg.panX or 0) ~= 0 or (cfg.panY or 0) ~= 0))
    show(S.grip, on)
    show(S.hint, on)
    if on then
        text(S.hint, "drag map: pan · MOVE: move · grip: resize · PgUp/PgDn zoom · F7 done")
    end
    M.applyLayout(cfg, true)
end

function M.showCenter(on)
    vis(S.centerBtn, on and VIS.visible or VIS.collapsed)
end

-- pressed state of the edit handles: pan (map body), size (grip),
-- move (MOVE pill), center (CENTER pill)
function M.buttons()
    local pan = S.moveBtn and guard.get(rPressed, S.moveBtn.w) == true
    local gr = S.gripBtn and guard.get(rPressed, S.gripBtn.w) == true
    local hv = S.gripBtn and guard.get(rHovered, S.gripBtn.w) == true
    local mv = S.barBtn and guard.get(rPressed, S.barBtn.w) == true
    local ct = S.centerBtn and S.centerBtn.vis == VIS.visible
        and guard.get(rPressed, S.centerBtn.w) == true
    if S.grip then
        tint(S.grip, (gr or hv) and EDIT_BORDER or WHITE, 1.0)
    end
    return pan, gr, mv, ct
end

return M
