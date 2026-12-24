-- Cycle hopper interior gravel frames while a fill is changing stock.
-- Shimmer is baked with radial UV falloff so motion reads strongest at the outlet.
-- OnTick runs only while a crawl is active: fill pings start it, and the hold
-- ending removes it. Frame swaps need a timed tick; there is no fill-only event
-- that also covers the 4 s settle after the last bag.

local DumpTruckHopper = require("DumpTruck/DumpTruckHopper")

-- 0.15 * 3/2: one-third slower frame swaps (ripples read clearer).
local FRAME_SECONDS = 0.225
local HOLD_SECONDS = 4.0

local lastFrameSwap = 0
local shimmerUntil = 0
local frameIndex = 1
local anchorX = nil
local anchorY = nil
local anchorZ = nil
local tickListening = false

local onTick

local function now()
    if getTimestampMs ~= nil then
        return getTimestampMs() / 1000.0
    end
    return getGameTime():getWorldAgeHours() * 3600.0
end

local function findGravelObject(square, plane)
    if square == nil then
        return nil
    end
    local objs = square:getObjects()
    for i = 0, objs:size() - 1 do
        local obj = objs:get(i)
        local data = obj.getModData ~= nil and obj:getModData() or nil
        if data ~= nil and data.hopperGravelPlane == plane then
            return obj
        end
        local spr = obj:getSprite()
        local name = spr ~= nil and spr:getName() or nil
        if name ~= nil and string.sub(name, 1, 14) == "hopper_gravel_" then
            return obj
        end
    end
    return nil
end

local function applyFrame(anchor, plane, index)
    local entries = DumpTruckHopper.gravelCellsForPlane(plane)
    if entries == nil or anchor == nil then
        return
    end
    local cell = getCell()
    if cell == nil then
        return
    end
    local ax = anchor:getX()
    local ay = anchor:getY()
    local az = anchor:getZ()
    for i = 1, #entries do
        local e = entries[i]
        local frames = e.frames
        if frames ~= nil and #frames >= 1 then
            local spriteName = frames[((index - 1) % #frames) + 1]
            local sprite = spriteName ~= nil and getSprite(spriteName) or nil
            if sprite ~= nil then
                local sq = cell:getGridSquare(ax + e.gx, ay + e.gy, az + (e.fz or 2))
                local obj = findGravelObject(sq, plane)
                if obj ~= nil and obj.setSprite ~= nil then
                    obj:setSprite(sprite)
                end
            end
        end
    end
end

local function stopTick()
    if not tickListening then
        return
    end
    Events.OnTick.Remove(onTick)
    tickListening = false
    shimmerUntil = 0
    frameIndex = 1
    anchorX = nil
    anchorY = nil
    anchorZ = nil
end

local function currentAnchor()
    if anchorX == nil then
        return nil
    end
    local cell = getCell()
    if cell == nil then
        return nil
    end
    return cell:getGridSquare(anchorX, anchorY, anchorZ)
end

onTick = function()
    local t = now()
    local anchor = currentAnchor()
    if anchor == nil then
        stopTick()
        return
    end
    local plane = DumpTruckHopper.planeForStock(DumpTruckHopper.getStock(anchor))
    if plane == nil then
        stopTick()
        return
    end

    if t >= shimmerUntil then
        applyFrame(anchor, plane, 1)
        stopTick()
        return
    end

    if t - lastFrameSwap >= FRAME_SECONDS then
        lastFrameSwap = t
        frameIndex = frameIndex + 1
        if frameIndex > 3 then
            frameIndex = 1
        end
        applyFrame(anchor, plane, frameIndex)
    end
end

local function startShimmer(anchor)
    if isServer() then
        return
    end
    if anchor == nil then
        return
    end
    local t = now()
    anchorX = anchor:getX()
    anchorY = anchor:getY()
    anchorZ = anchor:getZ()
    shimmerUntil = t + HOLD_SECONDS
    if tickListening then
        return
    end
    lastFrameSwap = t
    frameIndex = 1
    Events.OnTick.Add(onTick)
    tickListening = true
end

DumpTruckHopper.onShimmer = startShimmer

Events.OnServerCommand.Add(function(module, command, args)
    if module ~= "DumpTruckGravelMod" or command ~= "hopperShimmer" or args == nil then
        return
    end
    if args.x == nil or args.y == nil or args.z == nil then
        return
    end
    local cell = getCell()
    if cell == nil then
        return
    end
    local anchor = cell:getGridSquare(args.x, args.y, args.z)
    if anchor == nil then
        return
    end
    startShimmer(anchor)
end)
