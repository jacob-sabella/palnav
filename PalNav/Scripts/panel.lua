-- panel.lua: PalNav's own settings panel (F11).
--
-- A separate widget from the map, centred on screen above the HUD. Every
-- control is a UMG Button whose IsPressed() is polled each frame while the
-- panel is open (the same approach edit mode uses): a click is a press that
-- is released while the cursor is still over the button. Nothing here runs
-- while the panel is closed.
--
-- Rows:
--   general   map size, zoom, icon size, opacity, shape, rotation, pals
--   markers   one row per marker type: show, range, rim pin, distance label

local guard   = require("guard")
local markers = require("markers")

local M = { open = false }

local VIS = { visible = 0, collapsed = 1, hidden = 2, hitTestInvisible = 3, selfHitTestInvisible = 4 }
local Z = 110
local SHARED = "PalNav.Panel"

-- palette (synthwave, matching the map)
local BG      = { 0.03, 0.02, 0.07, 0.97 }
local EDGE    = { 1.00, 0.18, 0.62, 1.00 }
local TITLE   = { 1.00, 0.55, 0.85 }
local TEXT    = { 1.00, 1.00, 1.00 }
local DIM     = { 0.72, 0.70, 0.86 }
local BTN     = { 0.22, 0.16, 0.40, 1.0 }
local BTN_ON  = { 0.10, 0.75, 0.90, 1.0 }
local DARK    = { 0.03, 0.02, 0.08 }

-- range steps (metres); 0 = any distance, after the largest
local STEPS = { 10, 20, 30, 50, 70, 90, 120, 150, 200, 300, 400, 600, 800,
                1000, 1500, 2000, 3000, 5000, 0 }

-- -------------------------------------------------------------------
-- widget plumbing (own copy: the panel never touches the map's widgets)
-- -------------------------------------------------------------------
local V2 = { X = 0.0, Y = 0.0 }
local LC = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }
local function color(c, a) LC.R, LC.G, LC.B = c[1], c[2], c[3]; LC.A = a or c[4] or 1 end

local P = {}   -- live state: widget, tree, controls

local function cls(path) return guard.get(StaticFindObject, path) end

local function new(kind)
    local c = cls("/Script/UMG." .. kind)
    if c == nil or P.tree == nil then return nil end
    return guard.get(StaticConstructObject, c, P.tree)
end

local function place(parent, w, x, y, wd, ht, z)
    if not (parent and w) then return nil end
    local s = guard.get(function() return parent:AddChildToCanvas(w) end)
    if not s then return nil end
    pcall(function()
        s:SetAutoSize(false)
        V2.X, V2.Y = x, y; s:SetPosition(V2)
        V2.X, V2.Y = wd, ht; s:SetSize(V2)
        if z then s:SetZOrder(z) end
    end)
    return s
end

local function setText(t, str)
    if t and t.txt ~= str then
        pcall(function() t.w:SetText(FText(str)) end)
        t.txt = str
    end
end

local function textColor(t, c)
    if t and t.col ~= c then
        color(c, 1.0)
        pcall(function() t.w:SetColorAndOpacity({ SpecifiedColor = LC, ColorUseRule = 0 }) end)
        t.col = c
    end
end

local function mkText(str, sz, c)
    local w = new("TextBlock")
    if not w then return nil end
    pcall(function()
        local f = w.Font; f.Size = sz; w:SetFont(f)
        w:SetShadowOffset({ X = 1.0, Y = 1.0 })
        w:SetShadowColorAndOpacity({ R = 0.0, G = 0.0, B = 0.0, A = 0.8 })
    end)
    local t = { w = w }
    setText(t, str)
    textColor(t, c or TEXT)
    return t
end

local function label(str, x, y, wd, sz, c)
    local t = mkText(str, sz or 11, c)
    if t then
        place(P.canvas, t.w, x, y, wd, math.floor((sz or 11) * 1.7), 2)
        pcall(function() t.w:SetVisibility(VIS.hitTestInvisible) end)
    end
    return t
end

local function btnColor(b, c)
    if b.bg ~= c then
        color(c)
        pcall(function() b.w:SetBackgroundColor(LC) end)
        b.bg = c
    end
end

-- a button with a text caption; on(b) is called when it is clicked
local function button(caption, x, y, wd, ht, onClick)
    local w = new("Button")
    if not w then return nil end
    place(P.canvas, w, x, y, wd, ht, 3)
    local t = mkText(caption, 13, TEXT)
    if t then pcall(function() w:SetContent(t.w) end) end
    local b = { w = w, t = t, click = onClick, was = false }
    btnColor(b, BTN)
    P.buttons[#P.buttons + 1] = b
    return b
end

-- -------------------------------------------------------------------
-- values
-- -------------------------------------------------------------------
local function fmtRange(r)
    if r <= 0 then return "any" end
    if r >= 1000 then return string.format("%gkm", r / 1000) end
    return string.format("%dm", r)
end

local function stepRange(r, dir)
    local idx = #STEPS
    if r > 0 then
        idx = 1
        for i, s in ipairs(STEPS) do
            if s ~= 0 and math.abs(s - r) < math.abs(STEPS[idx] - r) then idx = i end
        end
    end
    idx = math.max(1, math.min(#STEPS, idx + dir))
    return STEPS[idx]
end

local function onOff(b, on, onColor)
    setText(b.t, on and "on" or "off")
    textColor(b.t, on and DARK or DIM)
    btnColor(b, on and (onColor or BTN_ON) or BTN)
end

-- -------------------------------------------------------------------
-- build
-- -------------------------------------------------------------------
local W, ROW = 990, 30
local FONT = 14     -- row labels and values
local SMALL = 11    -- column headers, hints
local changed = nil   -- set by click handlers: { layout = bool, markers = bool }

local function mark(kind) changed = changed or {}; changed[kind] = true end

local function stepper(x, y, get, set, fmt, kind)
    local val
    local minus = button("-", x, y, 32, ROW - 4, function()
        set(-1); mark(kind)
    end)
    val = label("", x + 38, y + 3, 80, FONT, TEXT)
    pcall(function() val.w:SetJustification(1) end)   -- centred
    local plus = button("+", x + 122, y, 32, ROW - 4, function()
        set(1); mark(kind)
    end)
    local row = { kind = "stepper", val = val, get = get, fmt = fmt }
    P.rows[#P.rows + 1] = row
    return row
end

local function toggle(x, y, get, set, kind, onColor)
    local b
    b = button("", x, y, 56, ROW - 4, function()
        set(not get()); mark(kind)
    end)
    P.rows[#P.rows + 1] = { kind = "toggle", b = b, get = get, onColor = onColor }
end

local function choice(x, y, opts, get, set, kind)
    local bs = {}
    for i, o in ipairs(opts) do
        bs[i] = button(o[2], x + (i - 1) * 96, y, 90, ROW - 4, function()
            set(o[1]); mark(kind)
        end)
    end
    P.rows[#P.rows + 1] = { kind = "choice", bs = bs, opts = opts, get = get }
end

local function build(pc, cfgRef, actions)
    local world = guard.get(function() return pc:GetWorld() end)
    local wbl = cls("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uw = cls("/Script/UMG.UserWidget")
    if not (world and wbl and uw) then return false end
    local widget = guard.get(function() return wbl:Create(world, uw, pc) end)
    if not guard.alive(widget) then return false end
    P.widget = widget
    if ModRef then pcall(function() ModRef:SetSharedVariable(SHARED, widget) end) end
    P.tree = guard.get(function() return widget.WidgetTree end)
    local root = new("CanvasPanel")
    if not (P.tree and root) then return false end
    guard.get(function() P.tree.RootWidget = root end)
    pcall(function() root:SetVisibility(VIS.selfHitTestInvisible) end)

    P.buttons, P.rows = {}, {}
    P.cfgRef = cfgRef

    -- layout: general block, then the marker table
    local general = 14
    local H = 72 + general * ROW + 34 + #markers.LIST * ROW + 64

    -- the panel canvas, centred on screen
    local canvas = new("CanvasPanel")
    local cs = guard.get(function() return root:AddChildToCanvas(canvas) end)
    if not cs then return false end
    pcall(function()
        cs:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
        V2.X, V2.Y = 0.5, 0.5; cs:SetAlignment(V2)
        V2.X, V2.Y = 0, 0; cs:SetPosition(V2)
        V2.X, V2.Y = W, H; cs:SetSize(V2)
    end)
    P.canvas = canvas

    -- never larger than the screen: fit scale from the viewport in UI units
    pcall(function()
        local l = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
        local v = l:GetViewportSize(world)
        local k = l:GetViewportScale(world)
        if v and k and k > 0 and v.X > 0 then
            local vw, vh = v.X / k, v.Y / k
            P.fit = math.min(0.95 * vh / H, 0.95 * vw / W)
            guard.log(string.format("panel: viewport %dx%d UI units, panel %dx%d, fit %.2f",
                math.floor(vw), math.floor(vh), W, H, P.fit))
        end
    end)

    -- frame: a pink edge under a dark fill
    local edge = new("Border")
    place(canvas, edge, 0, 0, W, H, 0)
    color(EDGE); pcall(function() edge:SetBrushColor(LC) end)
    local fill = new("Border")
    place(canvas, fill, 2, 2, W - 4, H - 4, 1)
    color(BG); pcall(function() fill:SetBrushColor(LC) end)

    local cfg = function() return cfgRef() end

    label("PALNAV  SETTINGS", 28, 18, 360, 20, TITLE)
    button("Move / resize map", W - 330, 18, 200, 30, function() actions.edit() end)
    button("Close", W - 120, 18, 92, 30, function() actions.close() end)

    -- general
    local y = 72
    local function row(name)
        label(name, 28, y + 3, 280, FONT, TEXT)
        local yy = y
        y = y + ROW
        return yy
    end
    local X = 330
    local ry = row("Map size")
    stepper(X, ry, function() return cfg().size end,
        function(d) cfg().size = cfg().size + d * 20 end,
        function(v) return string.format("%d", v) end, "layout")
    ry = row("Zoom (metres to edge)")
    stepper(X, ry, function() return cfg().range end,
        function(d) local c = cfg(); c.range = d > 0 and c.range * c.zoomStep or c.range / c.zoomStep end,
        function(v) return string.format("%dm", math.floor(v + 0.5)) end, "zoom")
    ry = row("Icon size (all)")
    stepper(X, ry, function() return cfg().iconScale end,
        function(d) cfg().iconScale = math.floor((cfg().iconScale + d * 0.1) * 10 + 0.5) / 10 end,
        function(v) return string.format("%.1fx", v) end, "layout")
    ry = row("Text size")
    stepper(X, ry, function() return cfg().textScale end,
        function(d) cfg().textScale = math.floor((cfg().textScale + d * 0.1) * 10 + 0.5) / 10 end,
        function(v) return string.format("%.1fx", v) end, "layout")
    ry = row("Opacity")
    stepper(X, ry, function() return cfg().opacity end,
        function(d) cfg().opacity = math.floor((cfg().opacity + d * 0.1) * 10 + 0.5) / 10 end,
        function(v) return string.format("%d%%", math.floor(v * 100 + 0.5)) end, "layout")
    ry = row("Most pals shown")
    stepper(X, ry, function() return cfg().maxPalIcons end,
        function(d) cfg().maxPalIcons = cfg().maxPalIcons + d * 10 end,
        function(v) return string.format("%d", v) end, "layout")
    ry = row("Shape")
    choice(X, ry, { { "round", "Round" }, { "square", "Square" } },
        function() return cfg().shape end, function(v) cfg().shape = v end, "layout")
    ry = row("Map turns with camera")
    toggle(X, ry, function() return cfg().rotate end, function(v) cfg().rotate = v end, "layout")
    ry = row("Hide in game menus")
    toggle(X, ry, function() return cfg().hideInMenus end, function(v) cfg().hideInMenus = v end, "layout")
    ry = row("Player names on the map")
    toggle(X, ry, function() return cfg().playerNames end, function(v) cfg().playerNames = v end, "layout")
    ry = row("Players on the compass")
    toggle(X, ry, function() return cfg().compassPlayers end, function(v) cfg().compassPlayers = v end, "layout")
    ry = row("Live terrain camera (close zoom)")
    toggle(X, ry, function() return cfg().liveCamera end, function(v) cfg().liveCamera = v end, "zoom")
    ry = row("Camera look")
    choice(X, ry, { { "flat", "Flat" }, { "lit", "Lit" } },
        function() return cfg().cameraLook end, function(v) cfg().cameraLook = v end, "layout")
    ry = row("Camera detail")
    choice(X, ry, { { 512, "Low" }, { 1024, "Medium" }, { 2048, "High" } },
        function() return cfg().cameraRes end, function(v) cfg().cameraRes = v end, "layout")

    -- marker table
    y = y + 10
    local cx = { name = 52, show = 330, range = 420, pin = 610, lab = 700, size = 800 }
    label("MARKER", cx.name, y, 200, SMALL, DIM)
    label("SHOW", cx.show + 6, y, 80, SMALL, DIM)
    label("RANGE", cx.range + 52, y, 100, SMALL, DIM)
    label("ON RIM", cx.pin - 2, y, 80, SMALL, DIM)
    label("DISTANCE", cx.lab - 14, y, 90, SMALL, DIM)
    label("SIZE", cx.size + 58, y, 80, SMALL, DIM)
    y = y + 24
    for _, c in ipairs(markers.LIST) do
        local id = c.id
        local m = function() return cfg().markers[id] end
        label(c.name, cx.name, y + 3, 270, FONT, TEXT)
        -- colour swatch: names stay white so every row is readable
        local sw = new("Border")
        place(P.canvas, sw, 28, y + 8, 14, 14, 2)
        P.rows[#P.rows + 1] = { kind = "swatch", w = sw, get = function() return m().color end }
        toggle(cx.show, y, function() return m().show end, function(v) m().show = v end, "markers")
        stepper(cx.range, y, function() return m().range end,
            function(d) m().range = stepRange(m().range, d) end, fmtRange, "markers")
        toggle(cx.pin, y, function() return m().pin end, function(v) m().pin = v end, "markers")
        toggle(cx.lab, y, function() return m().label end, function(v) m().label = v end, "markers")
        stepper(cx.size, y, function() return m().size end,
            function(d) m().size = math.floor((m().size + d * 0.1) * 10 + 0.5) / 10 end,
            function(v) return string.format("%.1fx", v) end, "markers")
        y = y + ROW
    end

    y = y + 10
    button("Reset markers to defaults", 28, y, 260, 30, function()
        cfg().markers = markers.defaults(); mark("markers")
    end)
    label("F11 closes  /  saved automatically", W - 330, y + 6, 310, SMALL, DIM)

    guard.get(function() widget:AddToViewport(Z) end)
    return true
end

-- refresh every value shown (cheap: each write is skipped if unchanged)
local function refresh()
    -- the whole panel follows the text size setting
    local sc = P.cfgRef and P.cfgRef().textScale or 1
    if P.fit then sc = math.min(sc, P.fit) end
    if P.scale ~= sc and P.canvas then
        V2.X, V2.Y = sc, sc
        pcall(function() P.canvas:SetRenderScale(V2) end)
        P.scale = sc
    end
    for _, r in ipairs(P.rows) do
        if r.kind == "stepper" then
            setText(r.val, r.fmt(r.get()))
        elseif r.kind == "toggle" then
            onOff(r.b, r.get() == true, r.onColor)
        elseif r.kind == "choice" then
            local v = r.get()
            for i, o in ipairs(r.opts) do
                local on = o[1] == v
                btnColor(r.bs[i], on and BTN_ON or BTN)
                textColor(r.bs[i].t, on and DARK or TEXT)
            end
        elseif r.kind == "swatch" then
            local c = r.get()
            if r.col ~= c then
                color(c, 1.0); pcall(function() r.w:SetBrushColor(LC) end); r.col = c
            end
        end
    end
end

-- -------------------------------------------------------------------
-- public
-- -------------------------------------------------------------------
function M.removeLeftover()
    if not ModRef then return end
    local ok, w = pcall(function() return ModRef:GetSharedVariable(SHARED) end)
    if ok and w ~= nil and guard.alive(w) then
        guard.get(function() w:RemoveFromParent() end)
    end
    pcall(function() ModRef:SetSharedVariable(SHARED, nil) end)
end

-- cfgRef: function returning the live settings table (it is replaced on F10)
-- actions: { close = fn, edit = fn }
function M.show(pc, cfgRef, actions)
    if M.open then return true end
    if not build(pc, cfgRef, actions) then
        M.hide()
        guard.log("could not build the settings panel")
        return false
    end
    M.open = true
    refresh()
    return true
end

function M.hide()
    if P.widget and guard.alive(P.widget) then
        guard.get(function() P.widget:RemoveFromParent() end)
    end
    if ModRef then pcall(function() ModRef:SetSharedVariable(SHARED, nil) end) end
    for k in pairs(P) do P[k] = nil end
    M.open = false
end

-- poll the buttons; returns a table of what changed ({ layout, zoom,
-- markers }) or nil
function M.tick()
    if not M.open or not P.buttons then return nil end
    if not guard.alive(P.widget) then M.hide(); return nil end
    changed = nil
    local clicked
    for _, b in ipairs(P.buttons) do
        local ok, down = pcall(function() return b.w:IsPressed() end)
        down = ok and down == true
        if b.was and not down then
            -- released: a click only if the cursor is still on it
            local okh, hov = pcall(function() return b.w:IsHovered() end)
            if okh and hov == true then clicked = b end
        end
        b.was = down
    end
    if clicked then
        guard.try("panel click", clicked.click)
        if M.open then refresh() end
    end
    return changed
end

-- for tests
M.state = P

return M
