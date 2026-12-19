-- markers.lua: every kind of marker PalNav can show, in one table.
--
-- Each category has user settings (cfg.markers[id], defaults below):
--   show   draw it at all
--   range  metres from you; 0 = no limit
--   pin    when it is beyond the map's edge, keep it on the rim
--   label  show the distance next to it when pinned
--
-- Sources:
--   points   the game's location points (UPalLocationPoint subclasses):
--            the data behind the world map's icons. They exist for the
--            whole world, not only what is streamed in, so far-away things
--            show up. Read with GetLocation / IsShowInMap only.
--   actor    a fallback actor class, used only if the location points of
--            that category cannot be read on this game build
--   custom   location points of type CustomMarker, falling back to the
--            compass's custom-marker widgets (WBP_IngameCompass_
--            CustomMarker_C, property "Target Location"), the approach the
--            MIT lansbe/palworld-mod-minimap uses
--
-- Each points category lists the EPalLocationType names it takes ("types")
-- and the location point classes to use if the type cannot be read.
--   chars    the character scan in sources.lua (players and pals)
--
-- Textures: "game:<name>" is a Pal UI texture, "file:<name>" a PNG in icons/.

local M = {}

local C = function(r, g, b) return { r, g, b } end

M.LIST = {
    { id = "custom",    name = "Custom markers",   src = "points", every = 1,
      types = { "CustomMarker" },
      tex = "file:pin", color = C(1.00, 0.86, 0.25), size = 1.25,
      def = { show = true, range = 0, pin = true, label = true } },
    { id = "guild",     name = "Guild markers",    src = "points", every = 1,
      types = { "GuildMarker", "GuildPin" },
      tex = "file:flag", color = C(0.40, 1.00, 0.55), size = 1.2,
      def = { show = true, range = 0, pin = true, label = true } },
    -- quest points exist for every active quest; the tracked one is the one
    -- the game puts on the compass (bShowInCompass), so only those show
    { id = "quest",     name = "Tracked quests",   src = "points", every = 2, compassOnly = true,
      types = { "QuestTrackingActor", "QuestStatic" },
      classes = { "PalLocationPoint_QuestTracking", "PalLocationPoint_QuestStatic" },
      tex = "file:excl", color = C(1.00, 0.92, 0.45), size = 1.1,
      def = { show = true, range = 0, pin = true, label = true } },
    { id = "death",     name = "Death chests",     src = "points", every = 3,
      types = { "DroppedChest", "DroppedCharacter" },
      classes = { "PalLocationPoint_DroppedChest", "PalLocationPoint_DroppedCharacter" },
      actor = "BP_MapObject_DeathPenaltyChest_C",
      tex = "file:cross", color = C(1.00, 0.30, 0.30), size = 1.1,
      def = { show = true, range = 0, pin = true, label = true } },
    { id = "supply",    name = "Supply drops",     src = "points", every = 3,
      types = { "SupplyMarker" }, classes = { "PalLocationPoint_Supply" },
      tex = "file:diamond", color = C(1.00, 0.55, 0.20), size = 1.0,
      def = { show = true, range = 1500, pin = true, label = true } },
    { id = "treasure",  name = "Treasure maps",    src = "points", every = 4,
      types = { "TreasureMapPoint" }, classes = { "PalLocationPoint_TreasureMapPoint" },
      tex = "game:T_icon_compass_TreasureMap_01", color = C(1.00, 0.80, 0.30), size = 1.0,
      def = { show = true, range = 0, pin = true, label = true } },
    { id = "base",      name = "Bases",            src = "points", every = 8,
      types = { "PointBaseCamp" }, classes = { "PalLocationPointBaseCamp" },
      actor = "PalBuildObjectBaseCampPoint",
      tex = "game:T_icon_compass_camp", color = C(0.20, 1.00, 0.80), size = 1.0,
      def = { show = true, range = 1500, pin = false, label = false } },
    { id = "travel",    name = "Fast travel",      src = "points", every = 8,
      types = { "PointFastTravel" }, classes = { "PalLocationPointFastTravel" },
      actor = "PalLevelObjectUnlockableFastTravelPoint",
      tex = "game:T_icon_compass_Teleport", color = C(0.10, 0.90, 1.00), size = 1.0,
      def = { show = true, range = 600, pin = false, label = false } },
    { id = "tower",     name = "Boss towers",      src = "points", every = 8,
      types = { "PointBossTower" }, classes = { "PalLocationPoint_BossTower" },
      actor = "PalBossTower",
      tex = "game:T_icon_compass_tower", color = C(1.00, 0.18, 0.62), size = 1.0,
      def = { show = true, range = 1500, pin = false, label = false } },
    { id = "fieldBoss", name = "Field bosses",     src = "points", every = 8,
      types = { "StandaloneBoss", "FieldBoss", "HumanBoss" }, classes = { "PalLocationPoint_StandaloneBoss" },
      tex = "file:star", color = C(1.00, 0.30, 0.65), size = 1.0,
      def = { show = true, range = 400, pin = false, label = false } },
    { id = "dungeon",   name = "Dungeons",         src = "points", every = 8,
      types = { "PointDungeonPortal" }, classes = { "PalLocationPointDungeonPortal" },
      actor = "BP_DungeonEntrance_Base_C",
      tex = "game:T_icon_compass_dungeon", color = C(0.62, 0.32, 1.00), size = 1.0,
      def = { show = true, range = 500, pin = false, label = false } },
    { id = "enemyCamp", name = "Enemy camps",      src = "actor", every = 8,
      actor = "PalNPCCampSpawnerBase",
      tex = "game:T_icon_compass_EnemyCamp", color = C(1.00, 0.35, 0.30), size = 0.9,
      def = { show = false, range = 300, pin = false, label = false } },

    -- characters (sources.scanCharacters)
    { id = "players",   name = "Other players",    src = "chars",
      tex = "file:arrow", color = C(0.72, 0.45, 1.00), size = 1.0,
      def = { show = true, range = 0, pin = true, label = true } },
    { id = "alpha",     name = "Alpha pals",       src = "chars",
      tex = "game:T_icon_compass_boss", color = C(1.00, 0.18, 0.62), size = 1.1,
      def = { show = true, range = 300, pin = false, label = false } },
    { id = "ownPals",   name = "Your pals",        src = "chars",
      tex = "file:dot", color = C(0.20, 1.00, 0.80), size = 1.0,
      def = { show = true, range = 90, pin = false, label = false } },
    { id = "rarePals",  name = "Rare pals",        src = "chars",
      tex = "file:dot", color = C(1.00, 0.86, 0.25), size = 1.2,
      def = { show = true, range = 150, pin = false, label = false } },
    { id = "wildPals",  name = "Wild pals",        src = "chars",
      tex = "file:dot", color = C(1.00, 0.50, 0.22), size = 1.0,
      def = { show = true, range = 70, pin = false, label = false } },
}

M.BY_ID = {}
for i, c in ipairs(M.LIST) do
    c.order = i
    M.BY_ID[c.id] = c
end

-- EPalLocationType name -> category id, and class name -> category id
M.BY_TYPE, M.BY_CLASS = {}, {}
for _, c in ipairs(M.LIST) do
    for _, t in ipairs(c.types or {}) do M.BY_TYPE[t] = c.id end
    for _, k in ipairs(c.classes or {}) do M.BY_CLASS[k] = c.id end
end

-- pal kind (from the character scan) -> category id
M.PAL_KIND = { wild = "wildPals", own = "ownPals", rare = "rarePals", alpha = "alpha" }

-- default settings table: { custom = { show = ..., ... }, ... }
M.FIELDS = { "show", "range", "pin", "label", "size", "color" }

function M.default(id)
    local c = M.BY_ID[id]
    return { show = c.def.show, range = c.def.range, pin = c.def.pin, label = c.def.label,
             size = c.size, color = { c.color[1], c.color[2], c.color[3] } }
end

function M.defaults()
    local t = {}
    for _, c in ipairs(M.LIST) do t[c.id] = M.default(c.id) end
    return t
end

-- settings for one category, always complete (config.clamp fills gaps)
function M.get(cfg, id)
    return cfg.markers[id]
end

-- range in world units, or nil for no limit
function M.rangeUnits(cfg, id)
    local r = M.get(cfg, id).range
    if not r or r <= 0 then return nil end
    return r * 100
end

return M
