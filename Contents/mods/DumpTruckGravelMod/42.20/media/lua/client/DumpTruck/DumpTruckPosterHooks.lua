-- PzDev staging hooks for Workshop/Reddit pour GIFs.
local DumpTruckConstants = require("DumpTruck/DumpTruckConstants")
local DumpTruck = require("DumpTruck/DumpTruckGravel")
local DumpTruckCore = require("DumpTruck/DumpTruckCore")
local DumpTruckOverlays = require("DumpTruck/DumpTruckOverlays")
local DumpTruckSnapLine = require("DumpTruck/DumpTruckSnapLine")

local SCRIPT = DumpTruckConstants.VEHICLE_SCRIPT_NAME
local BAG = "Base.Gravelbag"
local BAG_WEIGHT = 2

local function findDumpTruck(player)
	local cell = getCell()
	if not cell or not player then
		return nil
	end
	local best, bestDist = nil, 1e9
	local px, py = player:getX(), player:getY()
	local vehicles = cell:getVehicles()
	if not vehicles then
		return nil
	end
	local function consider(v)
		if not v or not v.getScriptName then
			return
		end
		if v:getScriptName() ~= SCRIPT then
			return
		end
		local dx = v:getX() - px
		local dy = v:getY() - py
		local d = dx * dx + dy * dy
		if d < bestDist then
			best, bestDist = v, d
		end
	end
	if vehicles.iterator then
		local it = vehicles:iterator()
		while it:hasNext() do
			consider(it:next())
		end
	elseif vehicles.size and vehicles.get then
		for i = 0, vehicles:size() - 1 do
			consider(vehicles:get(i))
		end
	end
	return best
end

local function bedContainer(vehicle)
	local part = vehicle and vehicle:getPartById(DumpTruckConstants.PART_NAME)
	return part and part:getItemContainer() or nil
end

local function runForceEnter(_payload)
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local v = findDumpTruck(player)
	if not v then
		return { ok = false, error = "no DumpTruck nearby" }
	end
	-- Instant seat — pathfind enter often cancels during poster staging.
	ISTimedActionQueue.clear(player)
	if DumpTruck.dumpingActive then
		DumpTruck.stopDumping(v)
	end
	if player:getVehicle() and player:getVehicle() ~= v then
		player:getVehicle():exit(player)
	end
	local doorPart = v:getPassengerDoor(0)
	if doorPart and doorPart:getDoor() then
		local door = doorPart:getDoor()
		if door:isLocked() then
			door:setLocked(false)
		end
		if not door:isOpen() then
			door:setOpen(true)
		end
	end
	v:enter(0, player)
	local driving = player:getVehicle() == v
	local out = {
		ok = driving,
		vehicleId = v:getId(),
		script = v:getScriptName(),
		driving = driving,
	}
	if not driving then
		out.error = "enter did not seat player"
	end
	return out
end

local function runForceExit(_payload)
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local v = player:getVehicle()
	if not v then
		return { ok = false, error = "not in vehicle" }
	end
	ISTimedActionQueue.clear(player)
	v:exit(player)
	return { ok = true }
end

local function runFillGravel(payload)
	payload = payload or {}
	local player = getPlayer()
	local v = (player and player:getVehicle()) or findDumpTruck(player)
	if not v or v:getScriptName() ~= SCRIPT then
		return { ok = false, error = "no DumpTruck" }
	end
	local container = bedContainer(v)
	if not container then
		return { ok = false, error = "no TruckBed container" }
	end
	-- Clear empty sacks so weight room opens for gravel.
	local removed = 0
	local items = container:getItems()
	if items then
		for i = items:size() - 1, 0, -1 do
			local it = items:get(i)
			if it and it:getFullType() == DumpTruckConstants.EMPTY_BAG_TYPE then
				container:Remove(it)
				removed = removed + 1
			end
		end
	end
	local added = 0
	local capacity = container:getCapacity()
	while true do
		local weight = container:getContentsWeight()
		if weight + BAG_WEIGHT > capacity then
			break
		end
		local bag = container:AddItem(BAG)
		if not bag then
			break
		end
		added = added + 1
		if added >= 200 then
			break
		end
	end
	-- Endless pour for long takes without console spam unless requested.
	if payload.endless == true then
		DumpTruckCore.debugMode = true
	elseif payload.debug == false then
		DumpTruckCore.debugMode = false
	end
	return {
		ok = true,
		removedEmpty = removed,
		added = added,
		uses = DumpTruck.getPourableUses(v),
		debugMode = DumpTruckCore.debugMode == true,
	}
end

local function runStartDump(payload)
	payload = payload or {}
	local player = getPlayer()
	local v = player and player:getVehicle() or nil
	if not v or v:getScriptName() ~= SCRIPT then
		return { ok = false, error = "not driving DumpTruck" }
	end
	DumpTruckCore.debugMode = false
	if payload.fill ~= false then
		runFillGravel({ endless = payload.endless == true, debug = false })
	end
	if not v:isEngineRunning() and v.tryStartEngine then
		v:tryStartEngine(true)
	elseif not v:isEngineRunning() then
		v:engineDoStartingSuccess()
	end
	DumpTruck.startDumping(v)
	if payload.snap then
		DumpTruckSnapLine.engage(v)
	end
	local forward = v:getForwardVector(Vector3f.new())
	return {
		ok = true,
		dumping = DumpTruck.dumpingActive == true,
		snap = DumpTruckSnapLine.isActive(v),
		uses = DumpTruck.getPourableUses(v),
		fx = forward and forward:x() or nil,
		fy = forward and forward:z() or nil,
		dir = tostring(v:getDir() or ""),
		debugMode = DumpTruckCore.debugMode == true,
	}
end

local function runStopDump(_payload)
	local player = getPlayer()
	local v = player and player:getVehicle() or nil
	if not v then
		return { ok = false, error = "not in vehicle" }
	end
	DumpTruck.stopDumping(v)
	if DumpTruckSnapLine.isActive(v) then
		DumpTruckSnapLine.disengage(v)
	end
	return { ok = true, dumping = false }
end

-- Scan nearby poured floors for attached edge blends / gap fillers.
local function runInspectRoad(payload)
	payload = payload or {}
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local cell = getCell()
	if not cell then
		return { ok = false, error = "no cell" }
	end
	local radius = tonumber(payload.radius) or 12
	local px = math.floor(player:getX())
	local py = math.floor(player:getY())
	local pz = math.floor(player:getZ())
	local gravel, blends, gapFillers, samples = 0, 0, 0, {}
	for x = px - radius, px + radius do
		for y = py - radius, py + radius do
			local sq = cell:getGridSquare(x, y, pz)
			if sq then
				local overlay = DumpTruckCore.classifySquare(sq)
				if overlay then
					gravel = gravel + 1
					local floor = sq:getFloor()
					local attached = DumpTruckCore.getAttachedSpriteNames(floor)
					local hasBlend, hasGap = false, false
					for i = 1, #attached do
						if overlay.type == "gapFiller" then
							hasGap = true
						end
						local name = attached[i]
						if name and name:find("^blends_natural_01_") then
							local n = tonumber(name:match("_(%d+)$"))
							if n then
								local off = n % 16
								if off >= 8 and off <= 15 then
									hasBlend = true
								elseif off >= 1 and off <= 4 then
									hasGap = true
								end
							end
						end
					end
					if hasBlend then blends = blends + 1 end
					if overlay.type == "gapFiller" or hasGap then gapFillers = gapFillers + 1 end
					if #samples < 12 then
						table.insert(samples, {
							x = x, y = y,
							type = overlay.type,
							material = overlay.material,
							floor = floor and floor:getSprite() and floor:getSprite():getName() or nil,
							attached = attached,
							isClient = isClient(),
							isServer = isServer(),
						})
					end
				end
			end
		end
	end
	return {
		ok = true,
		radius = radius,
		gravel = gravel,
		blends = blends,
		gapFillers = gapFillers,
		isClient = isClient(),
		isServer = isServer(),
		samples = samples,
	}
end

-- Place a gravel band east of the player and run smoothRoad.
-- Default axis y: width across X, length along Y (north-south road).
-- axis "x": length along X, width across Y (east-west road).
local function runPourTest(payload)
	payload = payload or {}
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local cell = getCell()
	if not cell then
		return { ok = false, error = "no cell" }
	end
	local length = tonumber(payload.length) or 6
	local width = tonumber(payload.width) or 3
	local axis = payload.axis == "x" and "x" or "y"
	-- One tile of east shift per row → staircase outer pockets for gap fillers.
	local diagonal = payload.diagonal == true and axis == "y"
	local px = math.floor(player:getX())
	local py = math.floor(player:getY())
	local pz = math.floor(player:getZ())
	-- Offset so we don't pour under the truck: east of player.
	local ox = px + 4
	local oy
	if axis == "x" then
		oy = py - math.floor(width / 2)
	else
		oy = py - math.floor(length / 2)
	end
	local pourable = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.gravel
	local columns = {}
	local bandSet = {}
	local placed = 0
	-- Each column is a cross-section across road width, swept along length.
	-- addEdgeBlends only borders a column's two ends, which must be the road edges.
	if axis == "x" then
		for col = 0, length - 1 do
			local column = {}
			local x = ox + col
			for row = 0, width - 1 do
				local y = oy + row
				local sq = cell:getGridSquare(x, y, pz)
				if sq then
					DumpTruck.placeRoadFloorOnSquare(pourable, sq)
					table.insert(column, sq)
					bandSet[x .. "," .. y .. "," .. pz] = true
					placed = placed + 1
				end
			end
			if #column >= 2 then
				table.insert(columns, column)
			end
		end
	else
		for row = 0, length - 1 do
			local column = {}
			local rowOx = ox + (diagonal and row or 0)
			for col = 0, width - 1 do
				local x = rowOx + col
				local y = oy + row
				local sq = cell:getGridSquare(x, y, pz)
				if sq then
					DumpTruck.placeRoadFloorOnSquare(pourable, sq)
					table.insert(column, sq)
					bandSet[x .. "," .. y .. "," .. pz] = true
					placed = placed + 1
				end
			end
			if #column >= 2 then
				table.insert(columns, column)
			end
		end
	end
	for _, column in ipairs(columns) do
		DumpTruckOverlays.smoothRoad(column, bandSet)
	end
	local spanX = axis == "x" and length or width
	local spanY = axis == "x" and width or length
	-- Count attachments on the test band
	local blends, gaps = 0, 0
	local sampleAttached = {}
	for col = 0, spanX - 1 do
		for row = 0, spanY - 1 do
			local sq = cell:getGridSquare(ox + col, oy + row, pz)
			if sq then
				local floor = sq:getFloor()
				local attached = DumpTruckCore.getAttachedSpriteNames(floor)
				local overlay = DumpTruckCore.classifySquare(sq)
				if overlay and overlay.type == "gapFiller" then
					gaps = gaps + 1
				end
				for i = 1, #attached do
					local name = attached[i]
					local n = name and tonumber(name:match("_(%d+)$"))
					if n then
						local off = n % 16
						if off >= 8 and off <= 15 then blends = blends + 1 end
					end
				end
				if #sampleAttached < 6 and #attached > 0 then
					table.insert(sampleAttached, {
						x = ox + col, y = oy + row,
						type = overlay and overlay.type or nil,
						attached = attached,
					})
				end
			end
		end
	end
	-- Also count gap fillers just outside the band (staircase pockets sit outside)
	local aroundGaps = 0
	for x = ox - 1, ox + spanX do
		for y = oy - 1, oy + spanY do
			local sq = cell:getGridSquare(x, y, pz)
			if sq then
				local overlay = DumpTruckCore.classifySquare(sq)
				if overlay and overlay.type == "gapFiller" then
					aroundGaps = aroundGaps + 1
				end
			end
		end
	end
	return {
		ok = true,
		placed = placed,
		columns = #columns,
		blendsAttached = blends,
		gapFillersInBand = gaps,
		gapFillersAround = aroundGaps,
		origin = { x = ox, y = oy, z = pz },
		axis = axis,
		span = { x = spanX, y = spanY },
		isClient = isClient(),
		isServer = isServer(),
		sampleAttached = sampleAttached,
	}
end

-- Classify the player square and its four neighbours (for blend-vs-filler bugs).
local function runSquareProbe(_payload)
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local cell = getCell()
	if not cell then
		return { ok = false, error = "no cell" }
	end
	local px = math.floor(player:getX())
	local py = math.floor(player:getY())
	local pz = math.floor(player:getZ())
	local function describe(x, y)
		local sq = cell:getGridSquare(x, y, pz)
		if not sq then
			return { x = x, y = y, missing = true }
		end
		local floor = sq:getFloor()
		local overlay = DumpTruckCore.classifySquare(sq)
		local attached = DumpTruckCore.getAttachedSpriteNames(floor)
		local stamp = floor and floor:hasModData() and floor:getModData().pouredFloor or nil
		local dirs = {}
		for i = 1, #attached do
			local name = attached[i]
			local DumpTruckOverlayClassify = require("DumpTruck/DumpTruckOverlayClassify")
			dirs[#dirs + 1] = {
				sprite = name,
				edge = DumpTruckOverlayClassify.getEdgeBlendDirection(name),
				gap = DumpTruckOverlayClassify.getGapFillerOffset(name),
			}
		end
		return {
			x = x,
			y = y,
			floor = floor and floor:getSprite() and floor:getSprite():getName() or nil,
			pouredFloor = stamp,
			type = overlay and overlay.type or nil,
			material = overlay and overlay.material or nil,
			triangleOffset = overlay and overlay.triangleOffset or nil,
			attached = dirs,
		}
	end
	return {
		ok = true,
		here = describe(px, py),
		N = describe(px, py - 1),
		S = describe(px, py + 1),
		E = describe(px + 1, py),
		W = describe(px - 1, py),
		NE = describe(px + 1, py - 1),
		NW = describe(px - 1, py - 1),
		SE = describe(px + 1, py + 1),
		SW = describe(px - 1, py + 1),
	}
end

-- Build an L of gravel around a dirt pocket and run gap fill once.
local function runGapProbe(payload)
	payload = payload or {}
	local player = getPlayer()
	if not player then
		return { ok = false, error = "no player" }
	end
	local cell = getCell()
	if not cell then
		return { ok = false, error = "no cell" }
	end
	local px = math.floor(player:getX()) + 3
	local py = math.floor(player:getY())
	local pz = math.floor(player:getZ())
	local dirt = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.dirt
	local gravel = DumpTruckConstants.POURABLE_BY_FLOOR_TYPE.gravel
	-- Pocket at (px, py); arms south and east = classic EAST+SOUTH corner → triangle 1
	local pocket = cell:getGridSquare(px, py, pz)
	local armS = cell:getGridSquare(px, py + 1, pz)
	local armE = cell:getGridSquare(px + 1, py, pz)
	if not pocket or not armS or not armE then
		return { ok = false, error = "missing squares" }
	end
	DumpTruck.placeRoadFloorOnSquare(dirt, pocket)
	DumpTruck.placeRoadFloorOnSquare(gravel, armS)
	DumpTruck.placeRoadFloorOnSquare(gravel, armE)
	local before = DumpTruckCore.classifySquare(pocket)
	local foundSq, offset, mat = DumpTruckOverlays.checkForCornerPattern(armS)
	local placed = false
	if foundSq and offset then
		placed = DumpTruckOverlays.placeGapFiller(foundSq, offset, mat) == true
	end
	-- Also run smooth on the two-arm column-ish set
	local column = { armE, armS }
	-- Better: smooth a fake column that includes both arms via fillGaps from armS and armE
	DumpTruckOverlays.fillGaps({ armS, armE })
	local after = DumpTruckCore.classifySquare(pocket)
	return {
		ok = true,
		pocket = { x = px, y = py },
		before = before and { type = before.type, material = before.material } or nil,
		check = {
			found = foundSq ~= nil,
			offset = offset,
			mat = mat,
			foundXY = foundSq and { x = foundSq:getX(), y = foundSq:getY() } or nil,
		},
		placedDirect = placed,
		after = after and { type = after.type, material = after.material, sprite = after.sprite } or nil,
	}
end

-- DumpTruckGravelMod is often listed before PzDevMcp, so register on game start.
local registered = false
local function registerHooks()
	if registered then
		return
	end
	if not PzDevMcpHooks or not PzDevMcpHooks.register then
		return
	end
	PzDevMcpHooks.register("DumpTruck.force_enter", runForceEnter)
	PzDevMcpHooks.register("DumpTruck.force_exit", runForceExit)
	PzDevMcpHooks.register("DumpTruck.fill_gravel", runFillGravel)
	PzDevMcpHooks.register("DumpTruck.start_dump", runStartDump)
	PzDevMcpHooks.register("DumpTruck.stop_dump", runStopDump)
	PzDevMcpHooks.register("DumpTruck.inspect_road", runInspectRoad)
	PzDevMcpHooks.register("DumpTruck.pour_test", runPourTest)
	PzDevMcpHooks.register("DumpTruck.gap_probe", runGapProbe)
	PzDevMcpHooks.register("DumpTruck.square_probe", runSquareProbe)
	PzDevMcpHooks.register("DumpTruck.heal_blends", function(_payload)
		local player = getPlayer()
		local cell = getCell()
		if not player or not cell then
			return { ok = false, error = "no player/cell" }
		end
		local px = math.floor(player:getX())
		local py = math.floor(player:getY())
		local pz = math.floor(player:getZ())
		local cleaned = 0
		for dx = -1, 1 do
			for dy = -1, 1 do
				local sq = cell:getGridSquare(px + dx, py + dy, pz)
				if sq and DumpTruckCore.classifySquare(sq) then
					DumpTruckOverlays.removeOppositeEdgeBlends(sq)
					cleaned = cleaned + 1
				end
			end
		end
		return { ok = true, cleaned = cleaned, at = { x = px, y = py } }
	end)
	registered = true
	print("[DumpTruck] PosterHooks registered")
end

Events.OnGameStart.Add(registerHooks)
Events.OnInitGlobalModData.Add(registerHooks)
registerHooks()
