# Plan: MP performance

Work through this list in order. Highest versioned folder only (`42.20/`). Each item is done when the target behavior is in the code and the verify step passes.

Install-time lag with nobody driving is the first target. Dump-time packet batching comes after the idle path is cheap.

## 1. Resting bed skips the angle-pool hide

**Status:** done

A parked dump truck shows the rest bed, rest gravel, and rest hoist. `showRestFlat` updates those rest models when the gravel level changes.

`hideAllSetModels` runs when a truck leaves a raised pose: hide the one `BedAngle` set that truck owned, then show rest. `releaseSet` already hides that set.

`UpdateBedPose` still visits a resting truck every frame. That visit is a rest-model refresh, and it returns after the rest early-out.

Standing by a parked dump truck, client `OnPlayerUpdate` is about **0.36 ms**. Two-client parked samples later sat around **0.13 ms**.

**Files:** `DumpTruckBed.lua`

**Verify:** With a dump truck loaded and the bed down, a client frame does not walk the angle pool. Raising and lowering the bed still shows the live set, then rest.

## 2. LoadGridsquare classifies candidate road squares

**Status:** done

On the world owner, `LoadGridsquare` reads the floor sprite and the `pouredFloor` stamp first. Attachment names are collected only when that sprite or stamp can be one of our roads. `removeOppositeEdgeBlends` runs on those poured squares.

Grass, interiors, and unmarked natural floors return after the sprite/stamp check.

Idle dedicated ticks stayed around **1 ms**. Chunk-load classify on this path is about **0.0025 ms** per square.

**Files:** `DumpTruckGravel.lua`, `DumpTruckCore.lua`

**Verify:** Drive a fresh area with the mod enabled and nobody in a dump truck. Chunk load still clears stale pad-seam blends on poured roads. Overlay tests stay green.

## 3. Smaller dump-truck model pool

**Status:** done

A dump truck script carries the rest models and a baked pool of independent raise sets. Rest uses `Bed_0`, rest gravel, and rest hoist. A raised bed borrows one pool set, and Lua writes that set’s offset and rotate on the shared vehicle script.

`VehicleScript.Model` offset and rotate live on the script that `ScriptManager.getVehicle` returns. `BaseVehicle.setScript` assigns that same script to every dump truck. `BaseVehicle.updateTransform` reads `scriptModel.getOffset()` and `getRotate()` each frame. `ModelInfo` stores the script model and a render matrix. Lua pose writes go through `part:getScriptPart():getModelById(...)`.

The pool is 9 baked sets across `BedAngle01/02/03` (102 models each). `TruckBed` carries 25 models: live bed and gravel, rest bed, rest gravel, and rest hoist. Attached models on the vehicle script: **339** (was 2783). Up to 9 trucks can dump at once with independent bed angles.

**Files:** `vehicle_dumptruck.txt`, `DumpTruckBed.lua`

**Verify:** Two trucks can dump at once with independent bed angles. Rest, raise, gravel level, and hoist still read correctly. Count attached models on the vehicle script and record the new total in this plan.

## 4. Gravel-load updates walk dump trucks only

**Status:** done

On a client, `UpdateBedPose` is the one frame walk. It visits `poseByVehicle`. Create inserts a new dump truck. After unload, Init puts the truck back. A truck whose `getSquare()` is nil, or whose `isRemovedFromWorld()` is true, leaves that table and releases any pool set it still holds.

A truck with `angle == 0` and `target == 0` skips interpolation and gravel-photo shift. Every 500 ms it recounts bags and refreshes the rest gravel photo when the load changed. `gravelLevelFor` caches bed capacity on the pose and reads remaining pours and uses-per-bag in one container walk.

**Files:** `DumpTruckBed.lua`, `DumpTruckGravel.lua`

**Verify:** A cell full of other vehicles does not change dump-truck gravel visuals. A dump truck entering or leaving the cell joins or leaves the pose walk. Parked gravel still follows bags. Raise and lower still travel, then rest.

## 5. Ship the 42.20 folder

**Status:** done

Workshop content is `42.20/` and `common/`. Road Builder ships that single game-build folder.

**Files:** `Contents/mods/DumpTruckGravelMod/42.20/`, `Contents/mods/DumpTruckGravelMod/common/`, agent brief build-support note

**Verify:** The mod tree has `42.20/` and `common/`. `mod.info` `versionMin` stays `42.20`.

## 6. Batch pour commands

**Status:** pending

One pour tick sends one `consumeGravel` (or equivalent) with every square laid in that sweep. The server places those floors, consumes the matching bags, and syncs erosion and overlays for the swept columns in the same tick.

`disableErosionAt` and `syncOverlay` travel as column or tick payloads. Clients apply the payload to the listed squares.

**Files:** `DumpTruckPourEffect.lua`, `DumpTruckGravel.lua`, `DumpTruckOverlays.lua`

**Verify:** MP pour of a 3-wide road: server command count per tick stays flat as the sweep grows. Road, blends, gap fillers, bed count, and erosion match the current per-tile result. SP pour is unchanged.

## 7. Hopper shimmer starts from the fill

**Status:** done

A fill that spends or refunds hopper bags wakes shimmer once for that hopper square. Singleplayer starts the crawl on the local client. Multiplayer broadcasts one `hopperShimmer` command with the hopper coordinates. A client plays the crawl when that square is loaded.

While the crawl is active, `OnTick` swaps the three baked gravel frames on the known square. Each fill ping refreshes the 4 second hold, so the gravel keeps crawling for the whole pour. After the last bag, the hold ends, the plane settles on frame 1, and the tick comes off.

Idle clients keep shimmer off the tick list. Dedicated servers skip this client path.

**Files:** `DumpTruckHopper.lua`, `DumpTruckHopperShimmer.lua`

**Verify:** Far from both hoppers, a client has no shimmer tick and no gravel frame swaps. A fill at Muldraugh or Brandenburg keeps the crawl going for the whole pour on clients that have that hopper square loaded, then settles about 4 seconds after the last bag. One `applyFill` that spends several bags sends one shimmer ping.

## 8. Poster staging hooks stay in the local capture build

**Status:** pending

Workshop Lua loads the dump, hopper, menu, and pour files. `DumpTruckPosterHooks.lua` registers from the local pz-dev / poster capture deploy.

**Files:** `DumpTruckPosterHooks.lua`, deploy scripts

**Verify:** A Workshop-staged client starts with the dump, hopper, menu, and pour Lua only. Local poster/GIF capture finds the hooks after the capture deploy.

## Out of scope

- Engine `GameProfiler` as a shipped debug feature
- Changing pour geometry, Snap Line, or overlay art
- Dedicated-server tick instrumentation beyond the verify steps above
