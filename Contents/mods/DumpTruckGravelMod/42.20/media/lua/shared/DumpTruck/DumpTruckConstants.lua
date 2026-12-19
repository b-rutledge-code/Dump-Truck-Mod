local DumpTruckConstants = {}

--Misc Information
DumpTruckConstants.DUMP_KEY = 34  -- Key code for 'G'
DumpTruckConstants.UPDATE_INTERVAL = 0.5 -- how often to drop gravel in seconds
DumpTruckConstants.AXIS = {
    X = "X",
    Y = "Y",
    Z = "Z"
}

--Sprite Information
DumpTruckConstants.VEHICLE_SCRIPT_NAME = "Base.DumpTruck"
DumpTruckConstants.PART_NAME = "TruckBed"

--[[
    What the truck can pour, and what a poured tile becomes.

    Bag, canonical floor sprite and floor type are vanilla's own triple: ISInventoryBuildMenu
    spills each bag onto `sprite` and ISNaturalFloor stamps these `pouredFloor` values.
    Gravel also lists `sprites` — the four tiles ISShovelGroundCursor treats as gravel — so
    truck pours can vary visually while the stamp stays the road identity.

    A mixed load is spent in the order the bags sit in the bed, not in the order listed
    here, so a striped road records how the truck was packed.
]]
DumpTruckConstants.POURABLES = {
    {
        bag = "Base.Gravelbag",
        sprite = "blends_street_01_55",
        sprites = {
            "blends_street_01_48",
            "blends_street_01_53",
            "blends_street_01_54",
            "blends_street_01_55",
        },
        floorType = "gravel",
    },
    { bag = "Base.Sandbag",   sprite = "blends_natural_01_5",  floorType = "sand" },
    { bag = "Base.Dirtbag",   sprite = "blends_natural_01_64", floorType = "dirt" },
}

DumpTruckConstants.POURABLE_BY_BAG = {}
DumpTruckConstants.POURABLE_BY_FLOOR_TYPE = {}
DumpTruckConstants.POURABLE_BY_SPRITE = {}
for _, pourable in ipairs(DumpTruckConstants.POURABLES) do
    DumpTruckConstants.POURABLE_BY_BAG[pourable.bag] = pourable
    DumpTruckConstants.POURABLE_BY_FLOOR_TYPE[pourable.floorType] = pourable
    DumpTruckConstants.POURABLE_BY_SPRITE[pourable.sprite] = pourable
    if pourable.sprites then
        for _, spriteName in ipairs(pourable.sprites) do
            DumpTruckConstants.POURABLE_BY_SPRITE[spriteName] = pourable
        end
    end
end

-- Build-menu entity floors (GravelFloor / SandFloor / DirtFloor) use these sprites.
-- Sand and dirt differ from the bag-spill sprites in POURABLES; map both.
DumpTruckConstants.POURABLE_BY_SPRITE["blends_natural_01_5"] = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.sand
DumpTruckConstants.POURABLE_BY_SPRITE["blends_natural_01_64"] = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.dirt

--[[
    Floor sprite to place for a pour. Gravel picks uniformly from `sprites`; sand and dirt
    use their single canonical sprite. ZombRand(n) returns 0 .. n-1.
]]
function DumpTruckConstants.pickFloorSprite(pourable)
    if not pourable then
        return nil
    end
    local sprites = pourable.sprites
    if sprites and #sprites > 0 then
        return sprites[ZombRand(#sprites) + 1]
    end
    return pourable.sprite
end

-- What a pourable bag becomes once drained, per the bags' own ReplaceOnDeplete
DumpTruckConstants.EMPTY_BAG_TYPE = "Base.EmptySandbag"

-- Spawned with the truck bed in DumpTruckBed; stays with the empties when stash tips out
DumpTruckConstants.INCLUDED_SHOVEL_TYPE = "Base.Shovel2"

-- Maps pairs of adjacent gravel tile directions to the appropriate gap filler triangle offset
-- Each entry is {adjacent_directions = {dir1, dir2}, triangle_offset = N}
DumpTruckConstants.ADJACENT_TO_BLEND_MAPPING = {
    {
        adjacent_directions = {"EAST", "SOUTH"},
        triangle_offset = 1
    },
    {
        adjacent_directions = {"WEST", "SOUTH"},
        triangle_offset = 4
    },
    {
        adjacent_directions = {"NORTH", "EAST"},
        triangle_offset = 3
    },
    {
        adjacent_directions = {"WEST", "NORTH"},
        triangle_offset = 2
    }
}

--[[
    A gap filler's triangle covers the half of its tile away from the two road arms that
    opened the pocket, so those arms are the only cardinals where a solid full road belongs.
    The other two cardinals run along the triangle half and take the complementary filler,
    whose triangle meets this one across the shared edge: 1 with 2, and 3 with 4.
]]
DumpTruckConstants.GAP_FILLER_OPPOSITE_OFFSET = {
    [1] = 2,
    [2] = 1,
    [3] = 4,
    [4] = 3
}

--[[
    Road arms and triangle faces per triangle offset, derived from ADJACENT_TO_BLEND_MAPPING
    so the arms a filler is placed for and the arms it is later judged by are one fact.
]]
DumpTruckConstants.GAP_FILLER_ROAD_ARMS = {}
DumpTruckConstants.GAP_FILLER_TRIANGLE_FACES = {}
local OPPOSITE_CARDINAL = { NORTH = "SOUTH", SOUTH = "NORTH", EAST = "WEST", WEST = "EAST" }
for _, mapping in ipairs(DumpTruckConstants.ADJACENT_TO_BLEND_MAPPING) do
    local arms = mapping.adjacent_directions
    DumpTruckConstants.GAP_FILLER_ROAD_ARMS[mapping.triangle_offset] = { arms[1], arms[2] }
    DumpTruckConstants.GAP_FILLER_TRIANGLE_FACES[mapping.triangle_offset] = {
        OPPOSITE_CARDINAL[arms[1]],
        OPPOSITE_CARDINAL[arms[2]]
    }
end

-- Gravel alone is known by its sprite as well as by modData: it is the one poured floor
-- that wears a street tile, which no natural ground uses. Sand and dirt pour onto the same
-- tiles beaches and dirt fields are made of, so only `pouredFloor` tells those apart.
DumpTruckConstants.GRAVEL_SPRITE = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.gravel.sprite
DumpTruckConstants.EDGE_BLEND_SPRITES = "blends_natural_01"

-- Tile type constants for unified metadata system (gap fillers are just gravel with attached sprites)
DumpTruckConstants.TILE_TYPES = {
    EDGE_BLEND = "edgeBlend",
    GAP_FILLER = "gapFiller",
    GRAVEL = "gravel"
}

DumpTruckConstants.EDGE_BLEND_DIRECTION_OFFSETS = {
    NORTH = {8, 12},   -- Top edge + variation
    WEST = {9, 13},    -- Left edge + variation
    EAST = {10, 14},   -- Right edge + variation
    SOUTH = {11, 15}   -- Bottom edge + variation
}

-- Pour effect: overlay sprites shown briefly when gravel is placed (client-only visual)
-- Stages progress from sparse to dense; fake floor + speckle overlay hide gravel until removed
DumpTruckConstants.POUR_SPRITES = { "dumptruck_pour_00", "dumptruck_pour_005", "dumptruck_pour_01" }
DumpTruckConstants.POUR_STAGE_MS = 120

-- Snap Line: snap gravel placement to a cardinal grid line
DumpTruckConstants.SNAP_LINE_DRIFT_MAX = 3
DumpTruckConstants.SNAP_LINE_ENGAGE_THRESHOLD = 25

-- Raised-bed speed limit, in km/h. A Volvo body-up module holds the truck at 5.
DumpTruckConstants.BED_UP_LIMIT_KMH = 5

return DumpTruckConstants

