local DumpTruckConstants = require("DumpTruck/DumpTruckConstants")

BAG_WEIGHT = 2.0

DumpTruck_part = {}
DumpTruck_part.Create = {}
DumpTruck_part.Init = {}
DumpTruck_part.Update = {}

local DEBUG_HIDE_BED = false
local BED_ANGLE_RAISED = -40
local BED_TRAVEL_SECONDS = 1.2
local HINGE_Y = 0.424840
local HINGE_Z = -1.150195
local LIVE_BED = "BedLive"
local LIVE_GRAVEL = {
    GravelBrim = "GravelBrimLive",
    GravelFull = "GravelFullLive",
    Gravel3_4 = "Gravel3_4Live",
    Gravel1_2 = "Gravel1_2Live",
    Gravel1_4 = "Gravel1_4Live",
}
local REST_BED = "Bed_0"
local REST_GRAVEL = {
    GravelBrim = "GravelBrim_0",
    GravelFull = "GravelFull_0",
    Gravel3_4 = "Gravel3_4_0",
    Gravel1_2 = "Gravel1_2_0",
    Gravel1_4 = "Gravel1_4_0",
}
local POOL_LISTS = 3
local SETS_PER_LIST = 3
local POOL_SIZE = POOL_LISTS * SETS_PER_LIST
local BURY_Y = -100
-- Four rolls across the gravel photo, 60px apart. 60 * 4 = 240, the texture width, so the cycle meets.
local SHIFT_SUFFIX = { "", "_s1", "_s2", "_s3" }
local GRAVEL_SHIFT_SECONDS = 0.15
local FILL_PREFIX = {
    GravelBrim = "GravelBrim",
    GravelFull = "GravelFull",
    Gravel3_4 = "Gravel3_4_",
    Gravel1_2 = "Gravel1_2_",
    Gravel1_4 = "Gravel1_4_",
}

local SETS = {}
for listIndex = 1, POOL_LISTS do
    local partId = string.format("BedAngle%02d", listIndex)
    for slot = 1, SETS_PER_LIST do
        local setId = (listIndex - 1) * SETS_PER_LIST + slot
        local suffix = string.format("%02d", slot)
        local gravel = {}
        for key, prefix in pairs(FILL_PREFIX) do
            local ids = {}
            for shift = 1, #SHIFT_SUFFIX do
                ids[shift] = prefix .. suffix .. SHIFT_SUFFIX[shift]
            end
            gravel[key] = ids
        end
        local rods = {}
        for rod = 1, 8 do
            rods[rod] = "HoistRod" .. rod .. "_" .. suffix
        end
        SETS[setId] = {
            partId = partId,
            bedId = "Bed" .. suffix,
            gravel = gravel,
            hoist = {
                frame = "HoistFrame" .. suffix,
                lower = "HoistLower" .. suffix,
                upper = "HoistUpper" .. suffix,
                lift = "HoistLift" .. suffix,
                barrel = "HoistBarrel" .. suffix,
                rods = rods,
            },
        }
    end
end

local poseByVehicle = {}
local setOwner = {}
local BED_FILL_POLL_MS = 500

local function gravelLevelFor(part, pose)
    local container = part:getItemContainer()
    if not container then return nil end
    if not pose.bedCapacity then
        pose.bedCapacity = container:getCapacity()
    end
    -- Pour count for one full bag. The bag can report a smaller max than the pours it still holds.
    local remaining = 0
    local usesPerBag = 1
    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if item and DumpTruckConstants.POURABLE_BY_BAG[item:getFullType()] then
            local current = item:getCurrentUses()
            remaining = remaining + current
            local n = item:getMaxUses()
            if current > n then n = current end
            if n > usesPerBag then usesPerBag = n end
        end
    end
    if remaining <= 0 then return nil end
    local full = math.floor(pose.bedCapacity / BAG_WEIGHT) * usesPerBag
    if full <= 0 then return "Gravel1_4" end
    local frac = remaining / full
    if frac > 0.90 then
        return "GravelBrim"
    elseif frac > 0.75 then
        return "GravelFull"
    elseif frac > 0.5 then
        return "Gravel3_4"
    elseif frac > 0.25 then
        return "Gravel1_2"
    end
    return "Gravel1_4"
end

local function pourableUses(vehicle)
    local part = vehicle:getPartById(DumpTruckConstants.PART_NAME)
    if not part then
        return 0
    end
    local container = part:getItemContainer()
    if not container then
        return 0
    end
    local remaining = 0
    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if item and DumpTruckConstants.POURABLE_BY_BAG[item:getFullType()] then
            remaining = remaining + item:getCurrentUses()
        end
    end
    return remaining
end

local function writeModelAngle(scriptPart, modelId, angle, oy, oz)
    local model = scriptPart:getModelById(modelId)
    if not model then return end
    model:getOffset():set(0, oy, oz)
    model:getRotate():set(angle, 0, 0)
end

local function hingeOffset(angle)
    local theta = math.rad(angle)
    local cosine = math.cos(theta)
    local sine = math.sin(theta)
    local rotatedY = HINGE_Y * cosine - HINGE_Z * sine
    local rotatedZ = HINGE_Y * sine + HINGE_Z * cosine
    return HINGE_Y - rotatedY, HINGE_Z - rotatedZ
end

-- Part meshes are scaled before rotate, then the Lua offset is added. Pin deltas use that scale.
local MODEL_SCALE = 0.59

-- Hoist pivots in the same Y-up space as the loaded mesh.
-- Assimp keeps Blender length on Z, so the cab is positive Z and these pivots stay at Blender Y.
local ARM_LEN = 0.92
local BARREL_LEN = 0.26
local ROD_COUNT = 8
local ROD_MIN = 0.4514
local ROD_MAX = 0.7271
local LOWER_Y = 0.438
local LOWER_Z = -0.80
local UPPER_Y = 0.545
local UPPER_Z = -0.80
-- Ram barrel pin stays on the hoist rear cross, the same base the arms use.
-- The piston pin is the plate above the knee.
local BASE_Y = 0.377
local BASE_Z = -0.96
local PLATE_ALONG = 0.16
local PIN_HINGE_Y = 0.425
local PIN_HINGE_Z = -2.727
local REST_HOIST = {
    frame = "HoistFrame",
    lower = "HoistLower",
    upper = "HoistUpper",
    lift = "HoistLift",
    barrel = "HoistBarrel",
    rods = { "HoistRod1", "HoistRod2", "HoistRod3", "HoistRod4", "HoistRod5", "HoistRod6", "HoistRod7", "HoistRod8" },
}

local function rotateYZ(y, z, pivotY, pivotZ, angle)
    local theta = math.rad(angle)
    local cosine = math.cos(theta)
    local sine = math.sin(theta)
    local relY = y - pivotY
    local relZ = z - pivotZ
    return pivotY + relY * cosine - relZ * sine, pivotZ + relY * sine + relZ * cosine
end

-- The bed stays on its rear hinge. The hoist pin follows that same rear-hinge swing.
local function bedPin(angle)
    local meshY, meshZ = rotateYZ(UPPER_Y, UPPER_Z, PIN_HINGE_Y, PIN_HINGE_Z, angle)
    return meshY * MODEL_SCALE, meshZ * MODEL_SCALE, meshY, meshZ
end

local function pivotOffset(pivotY, pivotZ, angle)
    local rotatedY, rotatedZ = rotateYZ(pivotY, pivotZ, 0, 0, angle)
    return (pivotY - rotatedY) * MODEL_SCALE, (pivotZ - rotatedZ) * MODEL_SCALE
end

local function movedPivotOffset(restY, restZ, nowY, nowZ, angle)
    local rotatedY, rotatedZ = rotateYZ(restY, restZ, 0, 0, angle)
    return (nowY - rotatedY) * MODEL_SCALE, (nowZ - rotatedZ) * MODEL_SCALE
end

local function segAngle(ay, az, by, bz)
    return math.deg(math.atan2(bz - az, by - ay))
end

local function kneePoint(upperY, upperZ, previousY, previousZ)
    local dy = upperY - LOWER_Y
    local dz = upperZ - LOWER_Z
    local dist = math.sqrt(dy * dy + dz * dz)
    if dist < 0.001 or dist > ARM_LEN * 2 - 0.001 then
        return previousY or LOWER_Y, previousZ or LOWER_Z
    end
    local half = dist * 0.5
    local height = math.sqrt(math.max(0, ARM_LEN * ARM_LEN - half * half))
    local midY = (LOWER_Y + upperY) * 0.5
    local midZ = (LOWER_Z + upperZ) * 0.5
    local perpY = -dz / dist
    local perpZ = dy / dist
    local ay, az = midY + perpY * height, midZ + perpZ * height
    local by, bz = midY - perpY * height, midZ - perpZ * height
    if previousY == nil then
        if az <= bz then return ay, az end
        return by, bz
    end
    local da = (ay - previousY) * (ay - previousY) + (az - previousZ) * (az - previousZ)
    local db = (by - previousY) * (by - previousY) + (bz - previousZ) * (bz - previousZ)
    if da <= db then return ay, az end
    return by, bz
end

local REST_KNEE_Y, REST_KNEE_Z = kneePoint(UPPER_Y, UPPER_Z, nil, nil)
local REST_LOWER_ANGLE = segAngle(LOWER_Y, LOWER_Z, REST_KNEE_Y, REST_KNEE_Z)
-- Upper arms stay pinned at the bed end, so the rest angle is measured from that top pin.
local REST_UPPER_ANGLE = segAngle(UPPER_Y, UPPER_Z, REST_KNEE_Y, REST_KNEE_Z)

local function pushPlate(kneeY, kneeZ, upperY, upperZ)
    local dy = upperY - kneeY
    local dz = upperZ - kneeZ
    local dist = math.sqrt(dy * dy + dz * dz)
    if dist < 0.001 then
        return kneeY, kneeZ
    end
    return kneeY + dy / dist * PLATE_ALONG, kneeZ + dz / dist * PLATE_ALONG
end

local REST_PLATE_Y, REST_PLATE_Z = pushPlate(REST_KNEE_Y, REST_KNEE_Z, UPPER_Y, UPPER_Z)
local REST_RAM_ANGLE = segAngle(BASE_Y, BASE_Z, REST_PLATE_Y, REST_PLATE_Z)

local function solveHoist(angle)
    local kneeY, kneeZ = kneePoint(UPPER_Y, UPPER_Z, nil, nil)
    local step = angle < 0 and -2 or 2
    local walked = 0
    local upperY, upperZ = UPPER_Y, UPPER_Z
    while math.abs(walked - angle) > 0.001 do
        if angle < walked then
            walked = math.max(angle, walked + step)
        else
            walked = math.min(angle, walked + step)
        end
        local _, _, meshY, meshZ = bedPin(walked)
        upperY, upperZ = meshY, meshZ
        kneeY, kneeZ = kneePoint(upperY, upperZ, kneeY, kneeZ)
    end
    local _, _, meshY, meshZ = bedPin(angle)
    upperY, upperZ = meshY, meshZ
    -- Barrel stays on the chassis. The piston stays on the plate above the knee.
    local baseY, baseZ = BASE_Y, BASE_Z
    local plateY, plateZ = pushPlate(kneeY, kneeZ, upperY, upperZ)
    local ramDY = plateY - baseY
    local ramDZ = plateZ - baseZ
    local ramLen = math.sqrt(ramDY * ramDY + ramDZ * ramDZ)
    return kneeY, kneeZ, upperY, upperZ, baseY, baseZ, ramLen, plateY, plateZ
end

local function rodIndex(ramLen)
    local rodLen = ramLen - BARREL_LEN + 0.10
    local span = ROD_MAX - ROD_MIN
    local index = 1
    if span > 0 then
        index = math.floor(((rodLen - ROD_MIN) / span) * (ROD_COUNT - 1) + 0.5) + 1
    end
    if index < 1 then index = 1 end
    if index > ROD_COUNT then index = ROD_COUNT end
    return index
end

local function writeHoist(scriptPart, hoist, angle)
    if not scriptPart or not hoist then return end
    local kneeY, kneeZ, upperY, upperZ, baseY, baseZ, ramLen, plateY, plateZ = solveHoist(angle)
    local lowerAngle = segAngle(LOWER_Y, LOWER_Z, kneeY, kneeZ) - REST_LOWER_ANGLE
    local upperAngle = segAngle(upperY, upperZ, kneeY, kneeZ) - REST_UPPER_ANGLE
    local ramAngle = segAngle(baseY, baseZ, plateY, plateZ) - REST_RAM_ANGLE
    local lowerOY, lowerOZ = pivotOffset(LOWER_Y, LOWER_Z, lowerAngle)
    -- Hold the bed pin on the lift. The knee end then meets the lower arms.
    local renderY, renderZ = bedPin(angle)
    local spunY, spunZ = rotateYZ(UPPER_Y, UPPER_Z, 0, 0, upperAngle)
    local upperOY = renderY - MODEL_SCALE * spunY
    local upperOZ = renderZ - MODEL_SCALE * spunZ
    local chosen = rodIndex(ramLen)

    writeModelAngle(scriptPart, hoist.frame, 0, 0, 0)
    writeModelAngle(scriptPart, hoist.lower, lowerAngle, lowerOY, lowerOZ)
    writeModelAngle(scriptPart, hoist.upper, upperAngle, upperOY, upperOZ)
    local liftSpunY, liftSpunZ = rotateYZ(UPPER_Y, UPPER_Z, 0, 0, angle)
    writeModelAngle(scriptPart, hoist.lift, angle, renderY - MODEL_SCALE * liftSpunY, renderZ - MODEL_SCALE * liftSpunZ)
    local barrel = scriptPart:getModelById(hoist.barrel)
    if barrel then
        barrel:getOffset():set(0, baseY * MODEL_SCALE, baseZ * MODEL_SCALE)
        barrel:getRotate():set(ramAngle, 0, 0)
    end
    for index, modelId in ipairs(hoist.rods) do
        local rod = scriptPart:getModelById(modelId)
        if rod then
            if index == chosen then
                rod:getOffset():set(0, plateY * MODEL_SCALE, plateZ * MODEL_SCALE)
                rod:getRotate():set(ramAngle, 0, 0)
            else
                rod:getOffset():set(0, BURY_Y, 0)
                rod:getRotate():set(0, 0, 0)
            end
        end
    end
end

local function setHoistVisible(part, hoist, visible, angle)
    if not part or not hoist then return end
    part:setModelVisible(hoist.frame, visible)
    part:setModelVisible(hoist.lower, visible)
    part:setModelVisible(hoist.upper, visible)
    part:setModelVisible(hoist.lift, visible)
    part:setModelVisible(hoist.barrel, visible)
    local chosen = nil
    if visible then
        local _, _, _, _, _, _, ramLen = solveHoist(angle or 0)
        chosen = rodIndex(ramLen)
    end
    for index, modelId in ipairs(hoist.rods) do
        part:setModelVisible(modelId, visible and index == chosen)
    end
end

local function onDedicatedServer()
    return isServer() and not isClient()
end

local function poseFor(vehicle)
    local pose = poseByVehicle[vehicle]
    if not pose then
        pose = {
            angle = 0,
            target = 0,
            setId = nil,
            bedShown = false,
            restShown = false,
            gravelKey = nil,
            shift = 1,
            shiftTime = 0,
            bedCapacity = nil,
            bedUses = nil,
            nextFillPollMs = nil,
        }
        poseByVehicle[vehicle] = pose
    end
    return pose
end

local function truckBedPart(vehicle)
    return vehicle:getPartById("TruckBed")
end

local function anglePart(vehicle, setId)
    local set = SETS[setId]
    if not set then return nil end
    return vehicle:getPartById(set.partId)
end

local function hideLiveModels(truckBed)
    truckBed:setModelVisible(LIVE_BED, false)
    for _, modelId in pairs(LIVE_GRAVEL) do
        truckBed:setModelVisible(modelId, false)
    end
end

local function hideRestModels(truckBed)
    truckBed:setModelVisible(REST_BED, false)
    setHoistVisible(truckBed, REST_HOIST, false, 0)
    for _, modelId in pairs(REST_GRAVEL) do
        truckBed:setModelVisible(modelId, false)
    end
end

-- Shared closed bed at angle 0. Uses the baked Bed_0 / Gravel*_0 pictures so the
-- load does not depend on runtime bury offsets shared across every truck.
-- Gravel is shown before the bed so a render between visibility writes still
-- has the load in the box.
local function showRestFlat(truckBed, pose, level, force)
    if not force and pose.restShown and pose.gravelKey == level then
        return
    end
    hideLiveModels(truckBed)
    local gravelId = level and REST_GRAVEL[level] or nil
    writeHoist(truckBed:getScriptPart(), REST_HOIST, 0)
    for key, modelId in pairs(REST_GRAVEL) do
        truckBed:setModelVisible(modelId, (not DEBUG_HIDE_BED) and modelId == gravelId)
    end
    truckBed:setModelVisible(REST_BED, not DEBUG_HIDE_BED)
    setHoistVisible(truckBed, REST_HOIST, true, 0)
    pose.restShown = true
    pose.gravelKey = level
end

local function hideSetModels(vehicle, setId)
    local set = SETS[setId]
    if not set then return end
    local part = vehicle:getPartById(set.partId)
    if not part then return end
    part:setModelVisible(set.bedId, false)
    setHoistVisible(part, set.hoist, false, 0)
    for _, ids in pairs(set.gravel) do
        for _, modelId in ipairs(ids) do
            part:setModelVisible(modelId, false)
        end
    end
end

local function writeSetAngle(vehicle, setId, angle, activeGravelKey, activeShift)
    local set = SETS[setId]
    if not set then return end
    local part = vehicle:getPartById(set.partId)
    if not part then return end
    local scriptPart = part:getScriptPart()
    local oy, oz = hingeOffset(angle)
    writeModelAngle(scriptPart, set.bedId, angle, oy, oz)
    writeHoist(scriptPart, set.hoist, angle)
    setHoistVisible(part, set.hoist, true, angle)
    activeShift = activeShift or 1
    for key, ids in pairs(set.gravel) do
        for shift, modelId in ipairs(ids) do
            if key == activeGravelKey and shift == activeShift then
                writeModelAngle(scriptPart, modelId, angle, oy, oz)
            else
                writeModelAngle(scriptPart, modelId, 0, BURY_Y, 0)
            end
        end
    end
end

local function showSetModels(vehicle, setId, activeGravelKey)
    local set = SETS[setId]
    if not set then return end
    local part = vehicle:getPartById(set.partId)
    if not part then return end
    for key, ids in pairs(set.gravel) do
        local show = key == activeGravelKey
        for _, modelId in ipairs(ids) do
            part:setModelVisible(modelId, (not DEBUG_HIDE_BED) and show)
        end
    end
    part:setModelVisible(set.bedId, not DEBUG_HIDE_BED)
    setHoistVisible(part, set.hoist, true, 0)
end

local function clearSetOwner(setId, vehicle)
    if setId and setOwner[setId] == vehicle then
        setOwner[setId] = nil
    end
end

local function releaseSet(vehicle, pose)
    if not pose.setId then return end
    hideSetModels(vehicle, pose.setId)
    clearSetOwner(pose.setId, vehicle)
    pose.setId = nil
    pose.bedShown = false
end

-- Rest models go up before the pool set comes down. Each setModelVisible rebuilds
-- the vehicle mesh, and a render between those rebuilds would otherwise catch an
-- empty bed.
local function settleToRest(vehicle, pose, level)
    local truckBed = truckBedPart(vehicle)
    if truckBed then
        showRestFlat(truckBed, pose, level, true)
    end
    releaseSet(vehicle, pose)
end

local function reclaimIdleSet(exceptVehicle)
    for vehicle, pose in pairs(poseByVehicle) do
        if vehicle ~= exceptVehicle and pose.setId and pose.angle == 0 and pose.target == 0 then
            local setId = pose.setId
            local truckBed = truckBedPart(vehicle)
            settleToRest(vehicle, pose, truckBed and gravelLevelFor(truckBed, pose) or nil)
            return setId
        end
    end
    return nil
end

local function acquireSet(vehicle)
    for setId = 1, POOL_SIZE do
        if not setOwner[setId] then
            setOwner[setId] = vehicle
            return setId
        end
    end
    local reclaimed = reclaimIdleSet(vehicle)
    if reclaimed then
        setOwner[reclaimed] = vehicle
        return reclaimed
    end
    print("[DumpTruck] bed angle pool exhausted (" .. POOL_SIZE .. " dumping trucks)")
    return nil
end

local function publishBedPose(vehicle, pose)
    if not DumpTruck or not DumpTruck.publishBedPose then return end
    DumpTruck.publishBedPose(vehicle, pose.setId, pose.angle, pose.target)
end

local function applyShown(vehicle, pose, force)
    if onDedicatedServer() then return end
    local truckBed = truckBedPart(vehicle)
    if not truckBed then return end
    local level = gravelLevelFor(truckBed, pose)
    local moving = pose.angle ~= 0 or pose.target ~= 0

    if moving and not pose.setId then
        pose.setId = acquireSet(vehicle)
        if pose.setId then
            force = true
            publishBedPose(vehicle, pose)
        end
    end

    if pose.setId then
        if pose.angle == 0 and pose.target == 0 then
            settleToRest(vehicle, pose, level)
            return
        end
        local set = SETS[pose.setId]
        if not set then
            settleToRest(vehicle, pose, level)
            return
        end
        setOwner[pose.setId] = vehicle
        writeSetAngle(vehicle, pose.setId, pose.angle, level, pose.shift)
        if force or not pose.bedShown or pose.gravelKey ~= level then
            showSetModels(vehicle, pose.setId, level)
            pose.bedShown = true
        end
        hideLiveModels(truckBed)
        hideRestModels(truckBed)
        pose.restShown = false
        pose.gravelKey = level
        return
    end

    showRestFlat(truckBed, pose, level, force)
    pose.bedShown = false
end

local function showGravel(part, force)
    if onDedicatedServer() then return end
    local vehicle = part:getVehicle()
    if not vehicle then return end
    local pose = poseByVehicle[vehicle]
    if not pose then return end
    applyShown(vehicle, pose, force)
end

function DumpTruck_part.SetBedRaised(vehicle, raised, instant)
    if not vehicle then return end
    local pose = poseFor(vehicle)
    local target = raised and BED_ANGLE_RAISED or 0
    pose.target = target
    if instant then
        pose.angle = target
    end
    if raised and not pose.setId then
        pose.setId = acquireSet(vehicle)
    end
    applyShown(vehicle, pose, instant and true or false)
    publishBedPose(vehicle, pose)
end

function DumpTruck_part.ApplyRemoteBedPose(vehicle, setId, angle, target)
    if onDedicatedServer() or not vehicle then return end
    local pose = poseFor(vehicle)
    if setId and SETS[setId] then
        local previousOwner = setOwner[setId]
        if previousOwner and previousOwner ~= vehicle then
            local previousPose = poseByVehicle[previousOwner]
            if previousPose and previousPose.setId == setId then
                local previousBed = truckBedPart(previousOwner)
                settleToRest(previousOwner, previousPose, previousBed and gravelLevelFor(previousBed, previousPose) or nil)
            end
        end
        if pose.setId and pose.setId ~= setId then
            hideSetModels(vehicle, pose.setId)
            clearSetOwner(pose.setId, vehicle)
            pose.bedShown = false
            pose.restShown = false
        end
        pose.setId = setId
        setOwner[setId] = vehicle
    end
    if angle ~= nil then
        pose.angle = angle
    end
    if target ~= nil then
        pose.target = target
    end
    applyShown(vehicle, pose, true)
end

local function advanceGravelShift(pose, dt)
    if pose.angle == 0 and pose.target == 0 then
        pose.shift = 1
        pose.shiftTime = 0
        return
    end
    pose.shift = pose.shift or 1
    pose.shiftTime = (pose.shiftTime or 0) + dt
    while pose.shiftTime >= GRAVEL_SHIFT_SECONDS do
        pose.shiftTime = pose.shiftTime - GRAVEL_SHIFT_SECONDS
        pose.shift = pose.shift % #SHIFT_SUFFIX + 1
    end
end

local function truckIsLoaded(vehicle)
    return not vehicle:isRemovedFromWorld() and vehicle:getSquare() ~= nil
end

function DumpTruck_part.UpdateBedPose(dt)
    local interpolate = dt and dt > 0
    local rate = interpolate and (math.abs(BED_ANGLE_RAISED) / BED_TRAVEL_SECONDS) or 0
    local unloaded = {}
    for vehicle, pose in pairs(poseByVehicle) do
        if not truckIsLoaded(vehicle) then
            unloaded[#unloaded + 1] = vehicle
        else
            local moving = pose.angle ~= 0 or pose.target ~= 0
            local parkedRest = pose.angle == 0 and pose.target == 0 and pose.restShown and pose.setId == nil
            if interpolate and moving then
                if pose.angle ~= pose.target then
                    if pose.target < pose.angle then
                        pose.angle = math.max(pose.target, pose.angle - rate * dt)
                    else
                        pose.angle = math.min(pose.target, pose.angle + rate * dt)
                    end
                end
                advanceGravelShift(pose, dt)
            end
            if parkedRest then
                local now = getTimestampMs()
                if pose.nextFillPollMs == nil or now >= pose.nextFillPollMs then
                    pose.nextFillPollMs = now + BED_FILL_POLL_MS
                    local uses = pourableUses(vehicle)
                    if pose.bedUses == nil or uses ~= pose.bedUses then
                        applyShown(vehicle, pose, false)
                        pose.bedUses = uses
                    end
                end
            else
                applyShown(vehicle, pose, false)
            end
        end
    end
    for i = 1, #unloaded do
        local vehicle = unloaded[i]
        local pose = poseByVehicle[vehicle]
        if pose then
            releaseSet(vehicle, pose)
            poseByVehicle[vehicle] = nil
        end
    end
end

function DumpTruck_part.Create.TruckBedDumpTruck(vehicle, part)
    local invItem = VehicleUtils.createPartInventoryItem(part)
    DumpTruck_part.SetBedRaised(vehicle, false, true)

    local modData = vehicle:getModData()
    if modData.initialized == nil then
        modData.initialized = true

        if not part then return end

        local truckbedcontainer = part:getItemContainer()
        if not truckbedcontainer then
            return
        end

        local vehicleID = vehicle:getID()
        if not vehicleID then
            return
        end

        -- Always add a shovel
        local shovel = truckbedcontainer:AddItem("Base.Shovel2")
        if shovel and isServer() then
            sendAddItemToContainer(truckbedcontainer, shovel)
        end

        -- 50% chance to have gravel, otherwise empty sacks
        if ZombRand(2) == 0 then
            local totalWeight = truckbedcontainer:getContentsWeight()
            local capacity = truckbedcontainer:getCapacity()
            local maxItems = math.floor((capacity - totalWeight) / BAG_WEIGHT)
            local fillPercentage = (80 + ZombRand(21)) / 100.0
            local numBags = math.floor(maxItems * fillPercentage)

            for i = 1, numBags do
                local gravelBag = truckbedcontainer:AddItem("Base.Gravelbag")
                if gravelBag and isServer() then
                    sendAddItemToContainer(truckbedcontainer, gravelBag)
                end
            end
        else
            local emptySacks = truckbedcontainer:AddItems("Base.EmptySandbag", 50)
            if emptySacks and isServer() then
                sendAddItemsToContainer(truckbedcontainer, emptySacks)
            end
        end

        -- Distro-style: rolls + weighted items (item, chance, item, chance, ...)
        local function addToPartContainerWeighted(partId, rolls, weightedItems)
            local p = vehicle:getPartById(partId)
            if not p then return end
            local cont = p:getItemContainer()
            if not cont or cont:getCapacity() <= 0 then return end
            local totalChance = 0
            for i = 2, #weightedItems, 2 do
                totalChance = totalChance + weightedItems[i]
            end
            if totalChance <= 0 then return end
            for _ = 1, rolls do
                local r = ZombRand(totalChance)
                for i = 1, #weightedItems - 1, 2 do
                    r = r - weightedItems[i + 1]
                    if r < 0 then
                        local item = cont:AddItem(weightedItems[i])
                        if item and isServer() then
                            sendAddItemToContainer(cont, item)
                        end
                        break
                    end
                end
            end
        end

        addToPartContainerWeighted("GloveBox", 2, {
            "Base.Map", 12, "Base.Pen", 15, "Base.Paper", 12, "Base.Book", 5,
            "Base.Newspaper", 8, "Base.Cigarettes", 10, "Base.Lighter", 6, "Base.KeyRing", 4,
        })

        addToPartContainerWeighted("SeatFrontLeft", 2, {
            "Base.Magazine", 15, "Base.Map", 12, "Base.CandyPackage", 10,
            "Base.WaterBottleFull", 8, "Base.Newspaper", 8, "Base.Book", 5,
        })

        addToPartContainerWeighted("SeatFrontRight", 2, {
            "Base.Gloves_LeatherGloves", 25, "Base.Hat_HardHat", 20,
            "Base.Magazine", 15, "Base.CandyPackage", 10, "Base.WaterBottleFull", 8,
        })
    end

    showGravel(part, true)
end

function DumpTruck_part.Init.TruckBedDumpTruck(vehicle, part)
    part = vehicle:getPartById("TruckBed")
    local dumping = DumpTruck and DumpTruck.dumpingActive and getPlayer() and getPlayer():getVehicle() == vehicle
    DumpTruck_part.SetBedRaised(vehicle, dumping and true or false, true)
end

function DumpTruck_part.Update.TruckBedDumpTruck(vehicle, part)
end
