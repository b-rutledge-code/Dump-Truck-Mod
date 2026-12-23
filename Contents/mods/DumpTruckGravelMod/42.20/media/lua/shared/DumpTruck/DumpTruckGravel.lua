local DumpTruckConstants = require("DumpTruck/DumpTruckConstants")
local DumpTruckCore = require("DumpTruck/DumpTruckCore")
local DumpTruckOverlays = require("DumpTruck/DumpTruckOverlays")
local DumpTruckSnapLine = require("DumpTruck/DumpTruckSnapLine")
local DumpTruckBandRaster = require("DumpTruck/DumpTruckBandRaster")
local DumpTruckSound = require("DumpTruck/DumpTruckSound")

local DumpTruck = {}

-- A truck with no saved choice pours 3 tiles. false is the 2-tile choice.
function DumpTruck.isWideRoad(data)
    return data.wideRoadMode ~= false
end

-- POURING

function DumpTruck.placeRoadFloorOnSquare(pourable, sq)
    if not pourable or not sq then
        return
    end

    -- Gap-filler upgrade housekeeping: read shovelledSprites first (carry the filler's
    -- list — never re-read this gravel floor), then strip the triangle, then replace floor.
    local shovelledSprites = DumpTruckCore.getShovelledSpritesForPour(sq)

    local existingOverlay = DumpTruckCore.classifySquare(sq)
    local sprite = DumpTruckConstants.pickFloorSprite(pourable)
    if existingOverlay and existingOverlay.type == DumpTruckConstants.TILE_TYPES.GAP_FILLER then
        local existingFloor = sq:getFloor()
        local floorSprite = existingFloor and existingFloor:getSprite()
        local floorName = floorSprite and floorSprite:getName()
        if floorName and DumpTruckConstants.POURABLE_BY_SPRITE[floorName] == pourable then
            sprite = floorName
        end
        existingFloor:RemoveAttachedAnims()
        -- No sync needed: addFloor below replaces this floor outright and announces the
        -- replacement to clients as a whole object, which carries no attachments.
    end

    local newFloor = sq:addFloor(sprite)
    -- Set modData on the new floor so it can be restored when shoveled
    if newFloor and shovelledSprites and #shovelledSprites > 0 then
        local floorModData = newFloor:getModData()
        floorModData.shovelledSprites = shovelledSprites
        --[[
            pouredFloor marks this square as road we laid. Sand and dirt pour onto the same
            tiles beaches and dirt fields wear, so without it the next pass could not tell
            this tile was already paid for.
        ]]
        floorModData.pouredFloor = pourable.floorType
        floorModData.shovelled = nil  -- Clear shovelled flag (matches vanilla behavior)
        -- Server only: client floor objects have no resolvable id on the server; the
        -- ObjectModData null path leaves the payload unread and desyncs the stream,
        -- which can destroy the square's floor. See docs/bugs.md.
        if isServer() then
            newFloor:transmitModData()
        end
    end
    if newFloor then
        DumpTruckCore.debugPrint("[DumpTruck] tile (", sq:getX(), ", ", sq:getY(), ", ", sq:getZ(), ")")
    end

    -- Disable erosion on this square
    sq:disableErosion()
    -- Tell clients to set doNothing on their copy (erosion state does not sync with floor change)
    if isServer() then
        sendServerCommand("DumpTruckGravelMod", "disableErosionAt", { x = sq:getX(), y = sq:getY(), z = sq:getZ() })
    end

    DumpTruckOverlays.removeOppositeEdgeBlends(sq)

    
    sq:RecalcProperties()
    sq:DirtySlice()
end

--[[
    applySmoothRoad: run the smoothing pass exactly once per pour tick, on whoever owns the world.

    Takes every column swept this tick so the heal pass can exempt the whole band — a filler
    the truck just upgraded to solid must stay solid even when a complementary partner sits
    outside the column currently being smoothed.

    An MP client must never run it itself. Gap filling calls IsoGridSquare.addFloor, which is
    asymmetric across the network: the remove half goes out as a RemoveItemFromSquare packet
    from a client, while the add half (transmitCompleteItemToClients) only fires on the server.
    A client calling it therefore deletes the server's terrain floor and puts nothing back,
    leaving an empty square that renders as a black void once the chunk reloads. The server
    has no such problem: both halves transmit, so its result reaches every client.

    Blends and gap fillers are also derived from neighbour state, so computing them twice
    against two different worlds drifts the two copies apart even when nothing is destroyed.
]]
local function buildBandSet(columns)
    local bandSet = {}
    for _, column in ipairs(columns) do
        for _, sq in ipairs(column) do
            if sq then
                bandSet[sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()] = true
            end
        end
    end
    return bandSet
end

local function applySmoothRoad(columns)
    if not columns or #columns == 0 then return end

    local columnsToSmooth = {}
    for _, column in ipairs(columns) do
        if column and #column >= 2 then
            table.insert(columnsToSmooth, column)
        end
    end
    if #columnsToSmooth == 0 then return end

    if isClient() then
        local payloadColumns = {}
        for _, column in ipairs(columnsToSmooth) do
            local squareList = {}
            for _, sq in ipairs(column) do
                if sq then
                    table.insert(squareList, { x = sq:getX(), y = sq:getY(), z = sq:getZ() })
                end
            end
            if #squareList >= 2 then
                table.insert(payloadColumns, squareList)
            end
        end
        if #payloadColumns > 0 then
            sendClientCommand(getPlayer(), "DumpTruckGravelMod", "smoothRoad", { columns = payloadColumns })
        end
        return
    end

    local bandSet = buildBandSet(columnsToSmooth)
    for _, column in ipairs(columnsToSmooth) do
        DumpTruckOverlays.smoothRoad(column, bandSet)
    end
end

-- THE BED

local function getBedContainer(vehicle)
    local truckBed = vehicle:getPartById(DumpTruckConstants.PART_NAME)
    if not truckBed then
        return nil
    end
    return truckBed:getItemContainer()
end

--[[
    isJunk: bed contents the truck tips out rather than pours.

    Empty sacks and the stock shovel stay in the bed — empties for refill, shovel as the
    truck's own tool. Everything else a player left back there rides out, one item per tile.
]]
local function isJunk(item)
    local fullType = item:getFullType()
    return DumpTruckConstants.POURABLE_BY_BAG[fullType] == nil
        and fullType ~= DumpTruckConstants.EMPTY_BAG_TYPE
        and fullType ~= DumpTruckConstants.INCLUDED_SHOVEL_TYPE
end

--[[
    peekNextPourable: what the next tile pours, without spending it.

    The bed is walked in its own order rather than by any ranking of materials, so a load
    packed gravel-then-sand lays gravel until it runs out and then sand. Peeking and
    spending are separate because in multiplayer they happen on different machines: the
    driver's client picks the material for a tile, and the server is told which bag to
    charge for it, so the floor that appears always matches the bag that paid for it even
    if the bed changed in between.
]]
function DumpTruck.peekNextPourable(vehicle)
    if DumpTruckCore.debugMode then
        return DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.gravel
    end

    local container = getBedContainer(vehicle)
    if not container then
        return nil
    end

    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        local pourable = DumpTruckConstants.POURABLE_BY_BAG[item:getFullType()]
        if pourable and item:getCurrentUses() > 0 then
            return pourable
        end
    end

    return nil
end

-- Spend one use of a named bag: the material the tile was scheduled with, not whatever
-- happens to be first in the bed by the time this runs
function DumpTruck.consumePourableFromTruckBed(vehicle, bagType)
    if DumpTruckCore.debugMode then
        return true
    end

    local container = getBedContainer(vehicle)
    if not container or not bagType then
        return false
    end

    local items = container:getItems()

    for i = 0, items:size() - 1 do
        local item = items:get(i)

        if item:getFullType() == bagType then
            local currentUses = item:getCurrentUses()
            if currentUses > 0 then
                local newCount = currentUses - 1
                item:setCurrentUses(newCount)
                if newCount <= 0 then
                    -- Remove empty sack and add EmptySandbag; sync so clients see bed change
                    if isServer() then
                        sendRemoveItemFromContainer(container, item)
                    end
                    container:Remove(item)
                    local newItem = container:AddItem(DumpTruckConstants.EMPTY_BAG_TYPE)
                    if isServer() and newItem then
                        sendAddItemToContainer(container, newItem)
                    end
                else
                    -- Same item, fewer uses; sync so clients see the count change
                    if isServer() then
                        sendReplaceItemInContainer(container, item, item)
                    end
                end
                container:setDrawDirty(true)
                return true
            end
        end
    end

    return false
end

-- Every pour left in the bed, across all materials
function DumpTruck.getPourableUses(vehicle)
    if DumpTruckCore.debugMode then
        return 100
    end

    local totalUses = 0
    local container = getBedContainer(vehicle)
    if not container then
        return totalUses
    end

    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if DumpTruckConstants.POURABLE_BY_BAG[item:getFullType()] then
            totalUses = totalUses + item:getCurrentUses()
        end
    end
    return totalUses
end

function DumpTruck.getJunkCount(vehicle)
    if DumpTruckCore.debugMode then
        return 0
    end

    local count = 0
    local container = getBedContainer(vehicle)
    if not container then
        return count
    end

    local items = container:getItems()
    for i = 0, items:size() - 1 do
        if isJunk(items:get(i)) then
            count = count + 1
        end
    end
    return count
end

-- A run keeps going while the bed holds anything to leave behind, poured or tipped out
function DumpTruck.hasDumpableLoad(vehicle)
    return DumpTruck.getPourableUses(vehicle) > 0 or DumpTruck.getJunkCount(vehicle) > 0
end

--[[
    ejectJunkFromTruckBed: tip one loose item out of the bed onto a square.

    Runs where the world is owned, never on a multiplayer client. AddWorldInventoryItem
    transmits the dropped object to clients only when the server makes the call, so a client
    doing this itself would create an item nobody else can see and that vanishes on reload,
    while the bed it took the item from is the server's to change.
]]
function DumpTruck.ejectJunkFromTruckBed(vehicle, sq)
    local container = getBedContainer(vehicle)
    if not container or not sq then
        return false
    end

    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if isJunk(item) then
            if isServer() then
                sendRemoveItemFromContainer(container, item)
            end
            container:Remove(item)
            container:setDrawDirty(true)
            sq:AddWorldInventoryItem(item, ZombRandFloat(0.1, 0.9), ZombRandFloat(0.1, 0.9), 0)
            DumpTruckCore.debugPrint("[DumpTruck] junk (", sq:getX(), ", ", sq:getY(), ", ", sq:getZ(), ") ", item:getFullType())
            return true
        end
    end

    return false
end

-- Same split as the pour itself: a client asks, whoever owns the world acts
local function requestJunkEject(vehicle, sq)
    if isClient() then
        sendClientCommand(getPlayer(), "DumpTruckGravelMod", "ejectJunk", {
            vehicle = vehicle:getId(),
            x = sq:getX(),
            y = sq:getY(),
            z = sq:getZ(),
        })
        return
    end

    DumpTruck.ejectJunkFromTruckBed(vehicle, sq)
end

-- ROAD BUILDING


--[[
    getPourCentre: where gravel lands for a truck at (cx, cy), behind the bed.
]]
function DumpTruck.getPourCentre(cx, cy, fx, fy, length)
    return DumpTruckBandRaster.offsetBehind(cx, cy, fx, fy, length / 2)
end

--[[
    getBandColumns: the squares a road of `width` covers sweeping between two pour points.

    Columns arrive ordered along the road and each column ordered across it, so a column
    is the same shape of list the smoothing pass has always taken: its two ends are the
    road's edges.
]]
function DumpTruck.getBandColumns(lastX, lastY, currentX, currentY, fx, fy, width, z)
    local cell = getCell()
    if not cell then
        return {}
    end

    local columns = {}
    local tileColumns = DumpTruckBandRaster.getColumns(lastX, lastY, currentX, currentY, fx, fy, width)
    for _, tiles in ipairs(tileColumns) do
        local squares = {}
        for _, tile in ipairs(tiles) do
            local square = cell:getGridSquare(tile.x, tile.y, z)
            if square then
                table.insert(squares, square)
            end
        end
        if #squares > 0 then
            table.insert(columns, squares)
        end
    end
    return columns
end

--[[
    tryPourGravelUnderTruck: lay the road the truck has driven since the last pour.

    One sweep covers the whole tick, so a truck at speed builds the same road as one at
    a crawl: the tick rate decides how often the road is measured, not how it is shaped.
]]
function DumpTruck.tryPourGravelUnderTruck(vehicle)
    if not vehicle or vehicle:getScriptName() ~= DumpTruckConstants.VEHICLE_SCRIPT_NAME then return end

    local data = vehicle:getModData()
    if not DumpTruck.dumpingActive then return end

    local cx, cy, cz = vehicle:getX(), vehicle:getY(), vehicle:getZ()
    cz = 0 -- Assume ground level for simplicity

    -- Axis lock: brake and drift checks before anything else
    if DumpTruckSnapLine.isActive(vehicle) then
        if vehicle:isBraking() or DumpTruckSnapLine.checkDrift(vehicle, cx, cy) then
            DumpTruck.stopDumping(vehicle)
            DumpTruckSnapLine.disengage(vehicle)
            vehicle:playSound("VehicleReverseBuzzer")
            return
        end
    end

    -- Get forward vector (axis lock overrides driver direction)
    local fx, fy
    if DumpTruckSnapLine.isActive(vehicle) then
        fx, fy = DumpTruckSnapLine.getLockedForwardVector(vehicle)
    end
    if not fx or not fy then
        fx, fy = DumpTruckCore.getVectorFromPlayer(vehicle)
    end
    if not fx or not fy then
        DumpTruck.syncPourSound(vehicle)
        return
    end

    -- Calculate perpendicular vector (90 degrees to forward)
    local perpX = -fy
    local perpY = fx
    
    -- Apply threshold only in perpendicular direction (sideways drift)
    local threshold = 0.3
    local adjustedX = cx + (perpX * threshold)
    local adjustedY = cy + (perpY * threshold)
    local tileX = math.floor(adjustedX)
    local tileY = math.floor(adjustedY)
    DumpTruckCore.debugPrint("[DumpTruck] vehicle tile (", tileX, ", ", tileY, ", ", cz, ")")
    
    -- Road dimensions
    local script = vehicle:getScript()
    local extents = script:getExtents()
    local vehicleWidth = math.floor(extents:x() + 0.5)
    local length = math.floor(extents:z() + 0.5)
    local roadWidth = vehicleWidth
    if DumpTruck.isWideRoad(data) and vehicleWidth < 3 then
        roadWidth = vehicleWidth + 1
    end

    -- An empty bed stays raised. The cursor still advances, so loading more bags
    -- continues from here instead of paving the stretch driven with nothing in the bed.
    local firstPour = DumpTruck.dumpLastCentreX == nil
    if not firstPour and tileX == DumpTruck.dumpLastTileX and tileY == DumpTruck.dumpLastTileY then
        DumpTruck.syncPourSound(vehicle)
        return
    end

    local snapCx, snapCy = DumpTruckSnapLine.getSnappedPosition(vehicle, cx, cy)
    local centreX, centreY = DumpTruck.getPourCentre(snapCx, snapCy, fx, fy, length)

    -- The first pour of a run has nothing to sweep from, so it lays a single row under
    -- the bed and the run builds on it from the next tick
    local lastCentreX = firstPour and centreX or DumpTruck.dumpLastCentreX
    local lastCentreY = firstPour and centreY or DumpTruck.dumpLastCentreY

    local DumpTruckPourEffect = require("DumpTruck/DumpTruckPourEffect")
    local columns = DumpTruck.getBandColumns(lastCentreX, lastCentreY, centreX, centreY, fx, fy, roadWidth, cz)
    local pouredColumns = {}
    local loadSpent = false

    for _, column in ipairs(columns) do
        if loadSpent then break end
        table.insert(pouredColumns, column)
        for _, sq in ipairs(column) do
            if DumpTruckCore.isSquareOpenGround(sq) then
                --[[
                    A tile takes a floor and an item independently. A load of bags with a
                    toolbox on top leaves both behind as it goes, and once the bags are gone
                    the run carries on tipping out what is left. Running out does not lower
                    the bed.
                ]]
                local pourable = DumpTruck.peekNextPourable(vehicle)
                if pourable
                        and DumpTruckCore.isSquareValidForPour(sq, pourable.floorType)
                        and not DumpTruckPourEffect.isPending(sq) then
                    DumpTruckPourEffect.schedulePlaceAndEffect(sq, vehicle, pourable)
                end

                if DumpTruck.getJunkCount(vehicle) > 0 and not DumpTruck.hasJunkedSquare(vehicle, sq) then
                    DumpTruck.markJunkedSquare(vehicle, sq)
                    requestJunkEject(vehicle, sq)
                end

                if not DumpTruck.hasDumpableLoad(vehicle) then
                    loadSpent = true
                    break
                end
            end
        end
    end

    applySmoothRoad(pouredColumns)

    DumpTruck.dumpLastTileX = tileX
    DumpTruck.dumpLastTileY = tileY
    DumpTruck.dumpLastCentreX = centreX
    DumpTruck.dumpLastCentreY = centreY
    DumpTruck.syncPourSound(vehicle)
end

-- Update function for player actions
local elapsedTime = 0
function DumpTruck.onPlayerUpdateFunc(player)
    if player and player == getPlayer() and not (isServer() and not isClient()) then
        DumpTruck_part.UpdateBedPose(GameTime:getInstance():getRealworldSecondsSinceLastUpdate())
    end
    if not isServer() and player and player == getPlayer() then
        for vehicleId, handle in pairs(DumpTruck.remoteLoopByVehicleId) do
            local remoteVehicle = getVehicleById(vehicleId)
            if remoteVehicle then
                DumpTruckSound.applyGain(remoteVehicle:getEmitter(), handle)
            end
        end
    end
    if player then
        if not (isServer() and not isClient()) and player == getPlayer() then
            DumpTruckSnapLine.maintain(player)
        end
        local vehicle = player:getVehicle()
        -- Driver only: a passenger's client shares the same vehicle and would pour the same
        -- squares from a second machine, and would retire a session it does not own
        if vehicle and vehicle:getScriptName() == DumpTruckConstants.VEHICLE_SCRIPT_NAME
                and vehicle:getDriver() == player then
            local deltaTime = GameTime:getInstance():getRealworldSecondsSinceLastUpdate()
            elapsedTime = elapsedTime + deltaTime  -- Safe addition
            if elapsedTime < DumpTruckConstants.UPDATE_INTERVAL then
                return
            end
            elapsedTime = 0

            -- Run only where the driver runs (MP client or SP). Dedicated server must not run this (requires client module).
            if isServer() then
                -- Dedicated server: skip (no client module)
            else
                DumpTruck.tryPourGravelUnderTruck(vehicle)
                if DumpTruck.dumpingActive and DumpTruck.dumpLoopHandle then
                    DumpTruckSound.applyGain(vehicle:getEmitter(), DumpTruck.dumpLoopHandle)
                end
            end
        end
    end
end
Events.OnPlayerUpdate.Add(DumpTruck.onPlayerUpdateFunc)

--[[
    Dump switch, loop handle, and last-pour point live on this client. One driver, one
    truck. Vehicle modData is not used — it syncs and is saved, which left trucks
    "still dumping" after logout.
]]
DumpTruck.dumpingActive = false
DumpTruck.dumpLoopHandle = nil
DumpTruck.remoteLoopByVehicleId = {}
DumpTruck.dumpingSoundByVehicleId = {}
DumpTruck.pouringSoundByVehicleId = {}
DumpTruck.dumpLastTileX = nil
DumpTruck.dumpLastTileY = nil
DumpTruck.dumpLastCentreX = nil
DumpTruck.dumpLastCentreY = nil

--[[
    Squares this run has already tipped an item onto, kept beside the session for the same
    reason and cleared with it.

    Consecutive sweeps overlap by design so a crawling truck leaves no seam, which means the
    same tile is offered to the run several times. A pour shrugs that off, since a finished
    road square is skipped on sight; a bare square has no such mark, so without this a truck
    inching along would pile item after item onto one tile.
]]
DumpTruck.junkedSquaresByVehicleId = {}

local function junkKey(sq)
    return sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()
end

function DumpTruck.hasJunkedSquare(vehicle, sq)
    local junked = DumpTruck.junkedSquaresByVehicleId[vehicle:getId()]
    return junked ~= nil and junked[junkKey(sq)] == true
end

function DumpTruck.markJunkedSquare(vehicle, sq)
    local vehicleId = vehicle:getId()
    local junked = DumpTruck.junkedSquaresByVehicleId[vehicleId]
    if not junked then
        junked = {}
        DumpTruck.junkedSquaresByVehicleId[vehicleId] = junked
    end
    junked[junkKey(sq)] = true
end

local function sendDumpSoundCommand(command, vehicle, playEnd)
    if not isClient() or not vehicle then
        return
    end
    sendClientCommand(getPlayer(), "DumpTruckGravelMod", command, {
        vehicle = vehicle:getId(),
        playEnd = playEnd and true or false,
    })
end

local function relayDumpCommand(sender, command, args)
    local players = getOnlinePlayers()
    if not players then
        return
    end
    for i = 0, players:size() - 1 do
        local other = players:get(i)
        if other and other ~= sender then
            sendServerCommand(other, "DumpTruckGravelMod", command, args)
        end
    end
end

local function relayDumpSound(sender, command, args)
    relayDumpCommand(sender, command, args)
end

function DumpTruck.isLocalBedPoseOwner(vehicle)
    if not vehicle then
        return false
    end
    local player = getPlayer()
    return player ~= nil and vehicle:getDriver() == player
end

function DumpTruck.publishBedPose(vehicle, setId, angle, target)
    if not isClient() or not vehicle then
        return
    end
    if not DumpTruck.isLocalBedPoseOwner(vehicle) then
        return
    end
    sendClientCommand(getPlayer(), "DumpTruckGravelMod", "bedPose", {
        vehicle = vehicle:getId(),
        setId = setId,
        angle = angle,
        target = target,
    })
end

function DumpTruck.applyRemoteBedPoseArgs(args)
    if not args or not args.vehicle then
        return
    end
    local vehicle = getVehicleById(args.vehicle)
    if not vehicle then
        return
    end
    if DumpTruck.isLocalBedPoseOwner(vehicle) then
        return
    end
    DumpTruck_part.ApplyRemoteBedPose(vehicle, args.setId, args.angle, args.target)
end

local function silencePourLoop(emitter, handle)
    local wasPlaying = handle ~= nil
    if emitter then
        if emitter:isPlaying("GravelDumpLoop") then
            wasPlaying = true
        end
        if handle ~= nil then
            emitter:stopSound(handle)
        end
    end
    return wasPlaying
end

function DumpTruck.playRemotePourStop(vehicleId, playEnd)
    local handle = DumpTruck.remoteLoopByVehicleId[vehicleId]
    DumpTruck.remoteLoopByVehicleId[vehicleId] = nil
    local vehicle = getVehicleById(vehicleId)
    local emitter = vehicle and vehicle:getEmitter() or nil
    local wasPlaying = silencePourLoop(emitter, handle)
    if playEnd or wasPlaying then
        DumpTruckSound.play(vehicle, "GravelDumpEnd")
    end
end

function DumpTruck.playRemotePourStart(vehicleId)
    if DumpTruck.dumpingActive then
        return
    end
    local vehicle = getVehicleById(vehicleId)
    if not vehicle or DumpTruck.remoteLoopByVehicleId[vehicleId] then
        return
    end
    DumpTruckSound.play(vehicle, "GravelDumpStart")
    DumpTruck.remoteLoopByVehicleId[vehicleId] = DumpTruckSound.play(vehicle, "GravelDumpLoop")
end

function DumpTruck.playRemoteBedUp(vehicleId)
    if DumpTruck.dumpingActive then
        return
    end
    local vehicle = getVehicleById(vehicleId)
    if not vehicle then
        return
    end
    local handle = DumpTruck.remoteLoopByVehicleId[vehicleId]
    DumpTruck.remoteLoopByVehicleId[vehicleId] = nil
    silencePourLoop(vehicle:getEmitter(), handle)
    DumpTruckSound.play(vehicle, "HydraulicLiftRaised")
end

function DumpTruck.playRemoteBedDown(vehicleId, playPourEnd)
    DumpTruck.playRemotePourStop(vehicleId, playPourEnd)
    local vehicle = getVehicleById(vehicleId)
    DumpTruckSound.play(vehicle, "HydraulicLiftDown")
end

--[[
    Pour clips follow bags in the bed. Hydraulic clips follow the bed.
    A tick with uses left starts the pour once. A tick with none left ends it.
    playEnd plays GravelDumpEnd when a loop was going. relay tells other players.
    Returns whether a loop was playing.
]]
function DumpTruck.stopPourSound(vehicle, playEnd, relay)
    if not vehicle then
        return false
    end
    local handle = DumpTruck.dumpLoopHandle
    local emitter = vehicle:getEmitter()
    local wasPlaying = silencePourLoop(emitter, handle)
    DumpTruck.dumpLoopHandle = nil
    if playEnd and wasPlaying then
        DumpTruckSound.play(vehicle, "GravelDumpEnd")
    end
    if relay and wasPlaying then
        sendDumpSoundCommand("pourSoundStop", vehicle, playEnd and true or false)
    end
    return wasPlaying
end

function DumpTruck.startPourSound(vehicle)
    if not vehicle or DumpTruck.dumpLoopHandle then
        return
    end
    DumpTruckSound.play(vehicle, "GravelDumpStart")
    DumpTruck.dumpLoopHandle = DumpTruckSound.play(vehicle, "GravelDumpLoop")
    sendDumpSoundCommand("pourSoundStart", vehicle, false)
end

function DumpTruck.syncPourSound(vehicle)
    if not vehicle or not DumpTruck.dumpingActive then
        return
    end
    if DumpTruck.getPourableUses(vehicle) > 0 then
        DumpTruck.startPourSound(vehicle)
    else
        DumpTruck.stopPourSound(vehicle, true, true)
    end
end

-- Start dumping
function DumpTruck.startDumping(vehicle)
    DumpTruck.stopPourSound(vehicle, false, false)

    local data = vehicle:getModData()
    data.dumpingGravelActive = nil
    data.dumpLastTileX = nil
    data.dumpLastTileY = nil
    data.dumpLastCentreX = nil
    data.dumpLastCentreY = nil
    DumpTruck.dumpingActive = true
    DumpTruck.dumpLastTileX = nil
    DumpTruck.dumpLastTileY = nil
    DumpTruck.dumpLastCentreX = nil
    DumpTruck.dumpLastCentreY = nil
    DumpTruck.junkedSquaresByVehicleId[vehicle:getId()] = nil

    DumpTruckSound.play(vehicle, "HydraulicLiftRaised")
    sendDumpSoundCommand("dumpSoundStart", vehicle, false)
    DumpTruck_part.SetBedRaised(vehicle, true, false)
end

-- VehicleEngine.setFeatures stores loudness as input * this scale. Passing the stored
-- value back in would scale it a second time, so the input is recovered first.
local LOUDNESS_SCALE = 0.37037036

local function loudnessInputFor(stored)
    local guess = math.floor(stored / LOUDNESS_SCALE + 0.5)
    for n = guess - 3, guess + 3 do
        if n >= 0 and math.floor(n * LOUDNESS_SCALE) == stored then
            return n
        end
    end
    return math.max(0, guess)
end

--[[
    Raised-bed governor.

    Bullet.setVehicleVelocityMultiplier is what the game uses for a hard speed ceiling,
    and that class is not exposed to Lua. setMaxSpeed is exposed and is the wrong tool:
    it fades drive force across 20 km/h and rewrites gear spacing and steering.

    While the bed is up the engine power is cut at the limit and speed above the limit
    is shed with applyImpulseFromHitPlant, which pushes back along the current velocity.
    Power is remembered and put back when the bed lowers, or once the truck has dropped
    a kilometre per hour under the limit. Gears and steering stay on the script maxSpeed.
]]
local governed = {}

local function writeGovernedPower(vehicle, power)
    vehicle:setEngineFeature(governed.quality, loudnessInputFor(governed.loudness), power)
end

function DumpTruck.releaseBedGovernor()
    local vehicle = governed.vehicle
    if not vehicle or governed.power == nil then
        governed.vehicle = nil
        governed.power = nil
        return
    end
    writeGovernedPower(vehicle, governed.power)
    governed.vehicle = nil
    governed.power = nil
end

function DumpTruck.applyBedGovernor(vehicle)
    local limit = DumpTruckConstants.BED_UP_LIMIT_KMH
    local speed = math.abs(vehicle:getCurrentSpeedKmHour())
    if speed > limit then
        if governed.power == nil and vehicle:getEnginePower() > 0 then
            governed.quality = vehicle:getEngineQuality()
            governed.loudness = vehicle:getEngineLoudness()
            governed.power = vehicle:getEnginePower()
            governed.vehicle = vehicle
            writeGovernedPower(vehicle, 0)
        end
        local speedMps = speed / 3.6
        local excess = speedMps - (limit / 3.6)
        if speedMps > 0 and excess > 0 then
            local fraction = math.min(0.2, excess / speedMps)
            vehicle:applyImpulseFromHitPlant(vehicle, fraction)
        end
    elseif governed.power ~= nil and speed < limit - 1 then
        DumpTruck.releaseBedGovernor()
    end
end

local function onBedGovernorTick()
    if isServer() then return end
    local player = getPlayer()
    local vehicle = player and player:getVehicle() or nil
    local driving = vehicle
        and vehicle:getScriptName() == DumpTruckConstants.VEHICLE_SCRIPT_NAME
        and vehicle:getDriver() == player
        and DumpTruck.dumpingActive
    if driving then
        DumpTruck.applyBedGovernor(vehicle)
    else
        DumpTruck.releaseBedGovernor()
    end
end
Events.OnTick.Add(onBedGovernorTick)
Events.OnSave.Add(DumpTruck.releaseBedGovernor)

-- Stop dumping
function DumpTruck.stopDumping(vehicle)
    if vehicle then
        DumpTruckSnapLine.disengage(vehicle)
    end
    if not vehicle or not DumpTruck.dumpingActive then
        return
    end
    local data = vehicle:getModData()

    DumpTruck.releaseBedGovernor()
    local pourEnded = DumpTruck.stopPourSound(vehicle, true, false)
    DumpTruckSound.play(vehicle, "HydraulicLiftDown")
    sendDumpSoundCommand("dumpSoundStop", vehicle, pourEnded)
    DumpTruck_part.SetBedRaised(vehicle, false, false)

    DumpTruck.dumpingActive = false
    DumpTruck.dumpLastTileX = nil
    DumpTruck.dumpLastTileY = nil
    DumpTruck.dumpLastCentreX = nil
    DumpTruck.dumpLastCentreY = nil
    data.dumpingGravelActive = nil
    data.dumpLastTileX = nil
    data.dumpLastTileY = nil
    data.dumpLastCentreX = nil
    data.dumpLastCentreY = nil
    DumpTruck.junkedSquaresByVehicleId[vehicle:getId()] = nil
end


-- MP: when server places gravel it sends disableErosionAt; clients run disableErosion() on their copy so erosion (trees/grass) does not run there
-- Client receives commands FROM server (e.g. disableErosionAt after server places gravel)
Events.OnServerCommand.Add(function(module, command, args)
    if module ~= "DumpTruckGravelMod" or not args then return end
    if command == "disableErosionAt" and args.x and args.y and args.z then
        local cell = getCell()
        if cell then
            local sq = cell:getGridSquare(args.x, args.y, args.z)
            if sq then sq:disableErosion() end
        end
    elseif command == "syncOverlay" and args.x and args.y and args.z then
        -- Overlays are addressed by coordinate, not by object index: see syncOverlayToClients
        -- in DumpTruckOverlays for why the engine's UpdateItemSprite cannot be trusted here.
        local cell = getCell()
        if not cell then return end
        local sq = cell:getGridSquare(args.x, args.y, args.z)
        if not sq then return end
        local floor = sq:getFloor()
        if not floor then return end

        floor:RemoveAttachedAnims()
        if args.sprites then
            for i = 1, #args.sprites do
                local spriteObj = getSprite(args.sprites[i])
                if spriteObj then
                    floor:AttachExistingAnim(spriteObj, 0, 0, false, 0, false, 0.0)
                end
            end
        end

        floor:DirtySlice()
        sq:RecalcProperties()
        sq:DirtySlice()
    elseif command == "bedPose" then
        DumpTruck.applyRemoteBedPoseArgs(args)
    elseif command == "dumpSoundStart" and args.vehicle then
        DumpTruck.playRemoteBedUp(args.vehicle)
    elseif command == "dumpSoundStop" and args.vehicle then
        DumpTruck.playRemoteBedDown(args.vehicle, args.playEnd)
    elseif command == "pourSoundStart" and args.vehicle then
        DumpTruck.playRemotePourStart(args.vehicle)
    elseif command == "pourSoundStop" and args.vehicle then
        DumpTruck.playRemotePourStop(args.vehicle, args.playEnd)
    end
end)

-- Server receives commands FROM client (place gravel + consume, and smoothRoad for edge blends)
Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= "DumpTruckGravelMod" or not args then return end
    if command == "consumeGravel" and args.vehicle then
        local vehicle = getVehicleById(args.vehicle)
        if not vehicle then
            return
        end
        if vehicle:getScriptName() ~= DumpTruckConstants.VEHICLE_SCRIPT_NAME then return end
        -- The bag the client picked for this tile, so the floor laid and the bag charged are
        -- the same material even if the bed moved on while the message was in flight
        local pourable = DumpTruckConstants.POURABLE_BY_BAG[args.bag]
        if not pourable then return end
        -- Only place the floor on a dedicated server; in SP the client already placed it
        -- (blends would be wiped by a second place)
        if isServer() and args.x and args.y and args.z then
            local cell = getCell()
            if cell then
                local sq = cell:getGridSquare(args.x, args.y, args.z)
                if sq then
                    DumpTruck.placeRoadFloorOnSquare(pourable, sq)
                end
            end
        end
        DumpTruck.consumePourableFromTruckBed(vehicle, pourable.bag)
    elseif command == "ejectJunk" and args.vehicle and args.x and args.y and args.z then
        local vehicle = getVehicleById(args.vehicle)
        if not vehicle then return end
        if vehicle:getScriptName() ~= DumpTruckConstants.VEHICLE_SCRIPT_NAME then return end
        local cell = getCell()
        if not cell then return end
        local sq = cell:getGridSquare(args.x, args.y, args.z)
        if sq then
            DumpTruck.ejectJunkFromTruckBed(vehicle, sq)
        end
    elseif command == "smoothRoad" and args.columns and #args.columns > 0 then
        local cell = getCell()
        if not cell then
            return
        end
        local serverColumns = {}
        for _, squareList in ipairs(args.columns) do
            local serverSquares = {}
            for _, pt in ipairs(squareList) do
                if pt.x and pt.y and pt.z then
                    local sq = cell:getGridSquare(pt.x, pt.y, pt.z)
                    if sq then table.insert(serverSquares, sq) end
                end
            end
            if #serverSquares >= 2 then
                table.insert(serverColumns, serverSquares)
            end
        end
        if #serverColumns > 0 then
            local bandSet = buildBandSet(serverColumns)
            for _, column in ipairs(serverColumns) do
                DumpTruckOverlays.smoothRoad(column, bandSet)
            end
        end
    elseif command == "setDebugMode" and args.enabled ~= nil then
        -- Debug noise only; admin (or SP host) may flip it. Non-admins are ignored on
        -- a dedicated server so a random client cannot spam server console.
        if isServer() and player and player:getAccessLevel() == "None" then
            return
        end
        DumpTruckCore.debugMode = args.enabled and true or false
        print("[DumpTruck] debugMode " .. (DumpTruckCore.debugMode and "ON" or "OFF")
            .. " (from " .. (player and player:getUsername() or "?") .. ")")
    elseif command == "bedPose" and args.vehicle then
        if not isServer() then
            return
        end
        relayDumpCommand(player, command, args)
    elseif command == "dumpSoundStart" and args.vehicle then
        if not isServer() then
            return
        end
        DumpTruck.dumpingSoundByVehicleId[args.vehicle] = true
        DumpTruck.pouringSoundByVehicleId[args.vehicle] = nil
        relayDumpSound(player, command, args)
    elseif command == "dumpSoundStop" and args.vehicle then
        if not isServer() then
            return
        end
        DumpTruck.dumpingSoundByVehicleId[args.vehicle] = nil
        DumpTruck.pouringSoundByVehicleId[args.vehicle] = nil
        relayDumpSound(player, command, args)
    elseif command == "pourSoundStart" and args.vehicle then
        if not isServer() then
            return
        end
        DumpTruck.pouringSoundByVehicleId[args.vehicle] = true
        relayDumpSound(player, command, args)
    elseif command == "pourSoundStop" and args.vehicle then
        if not isServer() then
            return
        end
        DumpTruck.pouringSoundByVehicleId[args.vehicle] = nil
        relayDumpSound(player, command, args)
    end
end)

-- A save can keep an edge blend that faces gravel across a chunk border. The pour pass
-- clears those seams while both squares are loaded; this clears any that come back with
-- the square. Multiplayer clients leave floor attachments to the server.
-- classifySquare reads the floor sprite and pouredFloor stamp first, and collects
-- attachment names only when that square can be one of our roads.
Events.LoadGridsquare.Add(function(square)
    if isClient() then
        return
    end
    if square and DumpTruckCore.classifySquare(square) then
        DumpTruckOverlays.removeOppositeEdgeBlends(square)
    end
end)

Events.EveryOneMinute.Add(function()
    if not isServer() then
        return
    end
    local pending = {}
    for vehicleId, _ in pairs(DumpTruck.dumpingSoundByVehicleId) do
        pending[vehicleId] = true
    end
    for vehicleId, _ in pairs(DumpTruck.pouringSoundByVehicleId) do
        pending[vehicleId] = true
    end
    for vehicleId, _ in pairs(pending) do
        local vehicle = getVehicleById(vehicleId)
        if not vehicle or not vehicle:getDriver() then
            local pourEnd = DumpTruck.pouringSoundByVehicleId[vehicleId] and true or false
            DumpTruck.dumpingSoundByVehicleId[vehicleId] = nil
            DumpTruck.pouringSoundByVehicleId[vehicleId] = nil
            relayDumpSound(nil, "dumpSoundStop", { vehicle = vehicleId, playEnd = pourEnd })
        end
    end
end)

return DumpTruck