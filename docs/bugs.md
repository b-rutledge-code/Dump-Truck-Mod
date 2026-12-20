# Dump Truck Gravel Mod – Bug Tracking

## Resolved

### Gap fillers visible before pour animation finished (v1.2.0)

**Problem:** Gap filler gravel (triangle on adjacent square) appeared instantly while the main tile was still showing the pour animation, so the corner looked wrong until the animation completed.

**Root cause:** Gap fillers were placed on a separate square without the pour-effect delay; only the primary tile had the fake-floor + overlay sequence.

**Fix:** Delay gap filler placement by the same duration as the pour effect (~360ms) using the `pending` system. The gap filler square gets a fake floor overlay that hides it until the timer expires, then the overlay is removed to reveal the gravel and triangle.

### 16-bit PNG crash when loading Snap Line icons (v1.3.0)

**Problem:** Game threw `Unsupported bit depth: 16` when loading `snap_line_on.png` (and similar icons). Radial menu could crash the game.

**Root cause:** ImageMagick wrote 16-bit PNGs by default; PZ's texture loader only supports 8-bit.

**Fix:** Regenerate all radial UI icons with `-depth 8`. Document in design-notes that PZ requires 8-bit PNGs for UI textures.

### Grey square behind Snap Line arrow on radial menu (v1.3.0)

**Problem:** Snap Line icon showed a visible grey (or white) square behind the arrow, unlike other radial icons.

**Root cause:** Original icons had an opaque background. Later, over-aggressive transparency made the arrow a thin outline only.

**Fix:** Replaced with new 60×60 icons: solid grey arrow (off) and solid green arrow (on), white stroke, transparent background, 8-bit. Same style applied to `road_2.png` and `road_3.png` (morphology dilate + composite for stroke).

### Edge blends next to gap fillers wrong after reload

**Problem:** Edge blends beside gap filler tiles (gravel triangles at corners) were wrong only after log out and come back. In-session cleanup worked; on reload the neighbor tile showed the edge blend again.

**Root cause:** Client cleared the overlay (removeOverlay + resetOverlayMetadata) locally, but the server’s copy of that floor was never updated. The server’s state is what gets saved, so the saved world still had overlaySprite set and LoadGridsquare re-attached the blend.

**Fix:** When the client clears overlay metadata (in `resetOverlayMetadata`), send `clearOverlayAt` (x, y, z) to the server. Server handles it in OnClientCommand and calls `removeOverlayFromSquare(sq)` so the server’s floor has cleared metadata and that state persists to save.

### MP gravel consumption desync / bed contents wrong for other players

**Problem:** In multiplayer, the driver's client ran placement and consumption in client-only code. The server never consumed gravel, so the server's bed state (and other clients' view) stayed out of sync: driver saw empty bed, other players still saw gravel; gravel could appear to duplicate or never deplete.

**Root cause:** Only the driver's client called `consumeGravelFromTruckBed(vehicle)`; the server's copy of the vehicle container was never updated.

**Fix:** Client no longer consumes locally. After placing gravel and scheduling the pour effect, the client sends `sendServerCommand(..., "consumeGravel", { vehicle = vehicle:getId() })`. The server handles it in OnClientCommand and calls `DumpTruck.consumeGravelFromTruckBed(vehicle)` so the server is the source of truth; container state then syncs to all clients. Single-player unchanged (host is both client and server).

### SP: edge blends and pour effect not visible (server re-place)

**Problem:** In singleplayer, edge blends (gravel-to-grass transitions) and the pour effect did not appear even though placement and consume ran and logs showed one `smoothRoad` and `placeEdgeBlend ok=true`.

**Root cause:** In SP the same process acts as both “client” and “server”. The client path placed gravel, ran `smoothRoad` (attaching edge blends to the floor), and sent `consumeGravel`. The server handler then ran `placeGravelFloorOnSquare` again. That second place replaced the floor with a new gravel tile, wiping the blends and the pour-effect floor.

**Fix:** In the server `OnClientCommand` handler for `consumeGravel`, only call `placeGravelFloorOnSquare` when `isServer()` is true (dedicated server). In SP `isServer()` is false, so we skip the server-side place and only run `consumeGravelFromTruckBed`, preserving the floor (and blends) already placed by the client path.

### MP: poured floors destroyed after placement

**Problem:** In multiplayer, roads look correct while pouring and are littered with black voids after leaving the area and returning. The voids give no right-click menu. Edge blends along the same stretch are missing or patchy. Neither symptom occurs in singleplayer.

**Not the older “Black Squares Bug.”** That one was `AddSpecialObject(overlay, 0)` shoving an overlay to object index 0 and breaking rendering while the floor object still existed. This bug is different: the square is **completely empty** (`getFloor()` nil, `getObjects():size()` 0). Same black look, different mechanism.

**How we proved it (reuse if it recurs):**

1. Client scan (around player): classify each square as `NIL_SQUARE` / `NO_FLOOR` / `BLANK_FLOOR` / ok. Voids were `NO_FLOOR` with `objects=0` — not missing chunks, not unresolved sprites.
2. Server lifecycle on every pour: log floor state immediately after `addFloor`, at end of `placeGravelFloorOnSquare` (after `transmitFloor` / `RecalcProperties`), then again ~2s and ~20s later by re-resolving the square from the cell.
3. Correlate destroyed coords with `ObjectModDataPacket.parse: object is null` (and the paired `not consistent` line).

**Measurements** (dedicated server, instrumented pour of 123 squares):

| Observation | Result |
|---|---|
| Floor present immediately after `addFloor` | 123 / 123 |
| Floor present at end of `placeGravelFloorOnSquare` (after `transmitFloor`) | 123 / 123 |
| Floor gone 2s later, `objects=0` | 42 / 123 |
| Floors that recovered by 20s | 0 |
| Destroyed squares with an `object is null` packet | 42 / 42 |
| Surviving squares with one | 3 / 81 |

So placement and `transmitFloor` succeed; destruction is asynchronous in a sub-2s window. Client scan of the damaged stretch: `nilSquare=0`, `blankFloor=0`, dozens of `NO_FLOOR` with `objects=0` — original terrain gone too (`addFloor` remove half ran; the replacement did not survive on the server).

**Root cause:** Clients called `transmitModData()` on floor objects they had placed locally. Object references are sent as a **position in the square’s object list**, not a stable id, so a client-placed floor often resolves to nothing on the server. `ObjectModDataPacket.parse` then logs and returns **without reading the modData payload**, leaving unread bytes on the wire; each `object is null` is paired with `INetworkPacket.logInconsistentPacket`. Only the server may transmit modData for world objects.

Only the server’s copy is damaged, which is why the road renders correctly until the client refetches the square, and why singleplayer is unaffected (no packets).

**Fix:** Guard all three `transmitModData()` calls with `isServer()` — in `placeGravelFloorOnSquare` (`DumpTruckGravel.lua`) and in `initializeOverlayMetadata` and `resetOverlayMetadata` (`DumpTruckOverlays.lua`). The server places and announces its own floor; the client keeps drawing its local copy for responsiveness.

**Verified:** 90-square pour after the fix, then leaving the area and returning.

| Metric | Before | After |
|---|---|---|
| `object is null` warnings | 91 | 0 |
| `not consistent` warnings | 91 | 0 |
| Floors lost by 2s | 42 / 123 | 0 / 90 |
| Floors lost by 20s | 41 / 123 | 0 / 90 |
| Blend skips from `notGravel` | 30 | 0 |

Road renders correctly after the chunks unload and reload. The packet was causal, not a symptom of an already-empty square — removing it removed the floor loss. `notGravel` skips falling to zero confirms the missing edge blends were downstream of the floor loss rather than a fault in the blend logic.

### MP: black voids on gap-filler squares (second mechanism)

**Problem:** Same empty-square symptom as above — `getFloor()` nil, `objects=0`, black on return — but only on gap-filler squares, and only after the overlay metadata ectomy removed the `transmitModData()` calls that caused the first mechanism.

**Root cause:** `IsoGridSquare.addFloor` is asymmetric across the network.

| Half of `addFloor` | Call | Fires on |
|---|---|---|
| Remove the existing floor | `transmitRemoveItemFromSquare(o)` | `GameClient.client` — sends `RemoveItemFromSquare` |
| Add the replacement | `obj.transmitCompleteItemToClients()` | `GameServer.server` — sends `AddItemToMap` |

A client calling `addFloor` therefore tells the server to delete that square's terrain floor and never sends a replacement. The server's copy is left with no floor at all.

Ordinary poured tiles hide this: the client's removal reaches the server, then `consumeGravel` makes the server run `placeGravelFloorOnSquare`, so the server ends up with its own gravel floor. Gap fillers were the one path where the server placed nothing, so the deletion stood.

**How we proved it:** Instrumented `checkForCornerPattern` and `placeGapFiller` on both sides and poured one road.

| Metric | Client | Server |
|---|---|---|
| Corner evaluations | 126 | 126 |
| `corner noMapping` | 2 | 2 |
| `corner HIT` | 42 | 0 |
| Gap fillers placed | 42 | 0 |

Identical evaluation counts confirm both sides ran the same pass over the same rows; 0 of 42 rules out a race. A tile-by-tile diff showed all 163 client-poured tiles present on the server, so gravel replication was never the problem.

**Fix:** `applySmoothRoad` in `DumpTruckGravel.lua`. An MP client sends the row to the server and runs nothing locally; SP and the dedicated server compute in place. Both halves of `addFloor` transmit correctly from the server, so its result reaches every client.

This also removes a quieter failure. Blends and gap fillers are derived from neighbour state, so running the pass on both sides computed them against two different worlds and drifted the copies apart even where no floor was destroyed.

### MP: edge blend cleanup never runs

**Problem:** Stale edge blends accumulate in multiplayer and are never removed. Singleplayer cleans up correctly.

**Root cause:** `hasBlendPointingAtGravel` returned false unless `floor:getModData().overlayType` was `EDGE_BLEND`. On a dedicated server that modData is absent, so the check never matched and no blend was ever removed. Across 363 blends placed in one instrumented session, cleanup ran 0 times. Singleplayer worked because the modData is present in the same process.

A second cause hit every width-2 road in SP and MP alike: `smoothRoad` ran cleanup over `for i = 2, #currentSquares - 1`, which is an empty range for a 2-square row. The default road width is the vehicle width, so the common case never cleaned up at all.

**Fix:** Overlay identity now comes from the sprites attached to the floor (`DumpTruckOverlayClassify` + `DumpTruckCore.classifySquare`), which the engine saves and syncs on its own, so the server recognises its own blends and roads poured before the mod tracked overlays classify correctly too. Cleanup runs on every square in the row including the ends — safe because a blend counts as stale only when its own direction faces gravel, which the unit tests lock down.

Shovelling hooks `ISShovelGround:complete` (shared), which the engine runs only on the world owner. The heal runs beside vanilla's restore on the same machine — no client command, matching how `complete` already owns the dig.

**Measured:** client and server scans agree exactly after a relog, with `stale=0` on both.

**Verify:** `docs/test-checklist-overlays.md`, MP section.

### MP: edge blends invisible until relog (third mechanism)

**Problem:** Poured roads looked correct, but their edge blends did not appear on the client until the player logged out and back in. The server's own scan reported the blends present the whole time.

**Root cause:** The client and the server each placed a gravel floor on the same square, leaving two stacked floors.

| Placer | Call site | Reaches the client as |
|---|---|---|
| Client | `DumpTruckPourEffect.schedulePlaceAndEffect` → `placeGravelFloorOnSquare` | placed directly in the local world |
| Server | `consumeGravel` handler → `placeGravelFloorOnSquare` | `AddItemToMap` |

`getFloor()` returns the first solid floor in the square's object list, so it resolved to the client's own copy. The coordinate-addressed `syncOverlay` handler attached the blend to that floor, while the server's floor sat later in the list and drew over it. The blend existed and was simply covered. Relogging discarded the local world and rebuilt the square from the server, which had one floor with the blend attached, so the blend appeared.

**How we proved it:** Logged the full object list on `syncOverlay` receipt. Every poured square carried two gravel floors ahead of the pour effect's own objects:

```
objects=[blends_street_01_55 blends_street_01_55 blends_natural_01_22 ?]
              client's            server's         fake floor      speckle
```

38 local placements across 38 unique coordinates ruled out the client placing twice, leaving the server's copy as the only source of the second floor.

**Fix:** An MP client no longer places the floor at all. `schedulePlaceAndEffect` gates `placeGravelFloorOnSquare` behind `not isClient()` and lets the server's `AddItemToMap` deliver the only floor, so `getFloor()` resolves to the copy that is actually drawn. The pour animation's fake terrain floor is skipped for the same reason: it stands in for terrain the local placement replaced, and with no local placement the real terrain is still there. SP and the host are unaffected, since the server-side handler already gates its own placement behind `isServer()`.

`DumpTruckPourEffect.isPending` covers the consequence. Without a local placement a poured square keeps reading as plain terrain until the server's copy arrives, and the overlapping rows the pour loop generates would pour it a second time and charge the truck twice. Squares stay pending for the length of the pour animation, comfortably longer than the round trip.

**Measured:** 60 sync events with zero duplicate floors, against every square before the fix. After a relog the two sides agreed exactly: `gravel=61 blends=40 gapFillers=10 stale=0 multiAttach=0 orphan=0 noFloor=0`.

### Pad seam of edge blends down a chunk border after reload

**Problem:** A gravel pad looked continuous while it was being laid. After leaving the area or reloading the save, a grass-coloured edge blend ran down the middle of the pad. The live tiles were stamped gravel on both sides of that line. The seam sat on x=17696, the west edge of a chunk (`17696 / 8 = 2212`). Outer pad edges kept their blends. Interior tiles away from the chunk border had none.

**Root cause:** The seam blends were saved on the floor attachments of the chunk-border tiles. Cleanup removes them once both sides of the border are loaded. Overlay neighbour checks had been asking `getW` / `getE` / `getN` / `getS`, which return the pathfinding pointer. The engine clears that pointer on a chunk border when the neighbouring chunk unloads, so a pass laid beside an older strip can miss the gravel across the border and leave the older strip's outward blends in place. Those attachments come back with the chunk.

**Fix:** Overlay neighbour checks read `getCell():getGridSquare` for the tile beside the square. `smoothRoad` cleans the column and the road squares touching it. On the world owner, `LoadGridsquare` runs the same stale-blend cleanup when a poured square loads. Multiplayer clients leave that load cleanup to the server.

**Verified:** Unit test covers a west blend facing gravel when `getW` returns nil. Live pad check follows the deploy.

### Dump sounds duck with zoom and Vehicle Engine Volume

**Problem:** Dump clips stayed at one loudness when the camera zoomed out, and ignored the Vehicle Engine Volume option. File clips are not FMOD events, so they never see `CameraZoom` or the `VehicleEngine` VCA.

**Fix:** Clip `volume` on all five dump sounds in `sounds_dumptruck.txt` (`1.0`). `DumpTruckSound.getGain` multiplies a zoom factor (same `t` as vanilla `ParameterCameraZoom`, `1 - 0.421*t + 0.111*t*t`, 1.0 zoomed in and 0.69 zoomed out) by `getOptionVehicleEngineVolume() / 10`. One-shots get `setVolume` at play; the loop is refreshed each pour tick while dumping is active.

### Gravel loop keeps playing after dumping stops

**Problem:** Reported in multiplayer: after using the truck to dump gravel, the dumping sound plays continuously with no way to stop it. The radial can even offer "Start Dumping Gravel" while the loop is still audible.

**Root cause:** Both halves of the dump session lived in vehicle modData, which syncs between client and server and is saved with the vehicle. `startDumping` stored the loop's play handle in `data.gravelLoopSoundID`, and `stopDumping` returned early unless `data.dumpingGravelActive` was still true, then stopped the loop by that handle. The handle is an emitter channel id meaningful only to the client that played the sound, so once a sync or race cleared either field the stop path could not reach the still-playing loop. A second Start then stacked another loop, and nothing stopped the sound on vehicle exit at all.

**A second bug shares the cause.** `dumpingGravelActive` persists in the saved vehicle, while pouring runs only on the driver's client (`onPlayerUpdateFunc` skips when `isServer()`). A driver who logs out mid-dump halts placement but leaves the flag set, so the next person to drive that truck poured gravel immediately with no dump sound — the same desync heard from the other side.

**Fix:** Dump switch, loop handle, and last-pour point live on this client (`DumpTruck.dumpingActive`, `DumpTruck.dumpLoopHandle`). Listeners keep `DumpTruck.remoteLoopByVehicleId`. Managed clips start with `vehicle:playSoundImpl` and stop with `emitter:stopSound` on the stored handle. `startDumping` stops first, so repeat Starts cannot stack. `HydraulicLiftDown` / `GravelDumpEnd` play only when a loop was actually playing, keeping an exit from an idle truck silent. MP listeners follow `pourSoundStart` / `pourSoundStop` and the bed sound commands.

For the armed truck, `tryPourGravelUnderTruck` retires a `dumpingGravelActive` it finds set with no local session, so an inherited flag clears on the next driver's first tick rather than pouring. `ISExitVehicle:perform` is overridden to end the session when the driver climbs out, reading the vehicle before calling the original: vanilla fires `OnExitVehicle` after `vehicle:exit()` and passes only the character, so the event itself is too late to identify the truck.

`onPlayerUpdateFunc` now also requires `vehicle:getDriver() == player`. A passenger's client shares the same vehicle and previously ran the pour path from a second machine; it would also retire a session it does not own.

### Diagonal roads come out as a notched staircase

**Problem:** Pouring at roughly 45° at ordinary driving speed stepped the road in one-tile jogs, changed its width, and left bare corners. Avoiding it meant crawling.

**Root cause:** The width row was built by `getBackSquares`, which snapped the perpendicular to whichever cardinal axis dominated and grew the row one-sided from the truck (`i = 0..width-1`). Four consequences stacked up. A row of `W` tiles laid on a cardinal axis spans only about `W × cos45°` across a diagonal, and the overhang became the steps. Near 45° the two perpendicular components are nearly equal, so steering wobble flipped which axis dominated and swung the one-sided row to the truck's other side. `UPDATE_INTERVAL` is 0.5s, so at any speed above a crawl every tick jumped several tiles and ran the Bresenham path, which stamped that same cardinal row at each interpolated point and reproduced the staircase. Finally `applySmoothRoad` treated the row's first and last entries as the road's edges, which on a diagonal are the cardinal ends of a staircase step.

**Fix:** A pour tick now rasterises the area swept between the previous and current pour points. `DumpTruckBandRaster.getColumns` covers a tile when its centre lies inside that swept rectangle, so the geometry does not care how the road lies on the grid, and the same sweep serves a crawl and a truck at speed. See design-notes "Road geometry — the swept band" for the half-open width test, the even-width bias, and the column ordering.

Sampling points along the perpendicular would not have worked: at 45° that line runs through tile corners, so its floored samples land on tiles that touch only at their corners, leaving holes between them. `tests/band_raster_test.lua` asserts a 45° sweep is reachable north/south/east/west from end to end, along with exact cardinal rows and the even-width bias.

Smoothing follows the same split. Gap fillers are checked on every square of a column, because a diagonal's outer hull is a staircase whose pockets sit beside middle squares as readily as end ones. Edge blends border the column's two end squares, facing outward along the column's own across vector, which the multiplayer server can read from the bare coordinates it receives.

### Edge blends missing along diagonal roads

**Problem:** Roads poured off the cardinal axes came out hard-edged against the grass. Blends landed correctly on straightaways but went missing in stretches, most visibly beside a gap filler.

**Root cause:** Two causes, both in `addEdgeBlends`. `smoothRoad` ran it only on columns whose squares shared an X or a Y, on the assumption that a diagonal's border is carried by its gap fillers — but gap fillers fill corner pockets, and the long flat face of a staircase step is not a pocket, so nothing bordered it. Steering wobble was enough to tip a column off its axis and skip its blends too, which is why the gaps also showed up on roads that looked straight. Underneath that, the function offered each end of a column exactly one outward direction, chosen by a shared-axis test. An end square on a staircase is exposed on two faces, and when the one direction on offer pointed at a gap filler that had since become gravel, it was spent on a neighbour needing no blend and the genuinely exposed face got nothing.

**Fix:** The outward direction now comes from the column's own shape — the vector from its first square to its last is the across direction — so a cardinal column yields the single direction it always did and a diagonal one yields two, dominant axis first. Each end takes the first of its directions that has terrain beside it, so a face abutting gravel falls through to the other. The straightaway gate is gone. `tests/edge_blend_test.lua` pins the four cardinal columns to their previous directions and covers the diagonal and fall-through cases.

### Opposite-facing gap filler beside solid road (grass notches)

**Problem:** A gap filler's triangle allows solid full road on its two road-arm sides; the other two cardinals are triangle faces and need the complementary (opposite-facing) gap filler. Solid on a triangle face left a grass notch in the road on diagonal staircase corners.

**Fix:** `healGapFillerTriangleFaces` runs after `fillGaps` in `smoothRoad` and converts solid road on a filler's triangle faces with `convertFullRoadToGapFiller`. The pour tick batches every column into one smooth pass and passes their union as `bandSet`, so squares under the band this tick stay solid (drive-over upgrades and the intentional spine). Full write-up: design-notes “Gap filler neighbour rule”.

### Dump loop stays at one map tile after Start Dumping (MP)

**Problem:** In multiplayer the gravel loop could keep playing at the tile where pouring started, after the truck drove away and after dumping stopped. Workshop reports described a loop stuck on one map tile. The same stuck loop showed up again on the dedicated server before this fix.

**Root cause:** `DumpTruckSound.play` started managed clips with `emitter:playSound`. A vehicle emitter has no `parent`, so on a multiplayer client `playSound` sends `PlayWorldSound` at the emitter’s tile at that moment. Listeners played that world copy on a free emitter. The pour relay then started a second, handle-owned copy on the truck. Handle stop silenced the truck copy and left the world copy on the start tile. `GravelDumpLoop` is a looping clip, so that world copy kept going.

**Fix:** Managed dump, hydraulic, and hopper-fill clips start with `vehicle:playSoundImpl(name, nil)`. Each client stores its own handle and stops that handle. The `pourSoundStart` / `pourSoundStop` relay stays, so listeners still start and stop with the pour. Vanilla reverse buzzer, door, and seatbelt clips stay on `playSound`.

**Verified:** Two-client dedicated-server pass. Pouring stayed one loop, and stop left the truck and the original tile quiet.

### Dump truck wheels sit in the arches and the hoist fits the cab (v1.11.1)

**Problem:** After the 1.11 truck update the rear duals sat forward of the rear arches, the front wheels sat short of the fenders, and the hoist struts stuck out past the chassis rails.

**Root cause:** The FE6 cab, chassis, tank, and leaf springs had been scaled up while the dump bed and the four wheel offsets in `vehicle_dumptruck.txt` stayed on the original axle spots. The hoist was built for that larger cab.

**Fix:** The cab, chassis, tank, and leaf springs use the original mesh size. Wheel offsets stay on those axle spots. The dump bed keeps the ribbed 1.11 mesh. Hoist struts sit inside the chassis rails, and the ram barrel pins to the hoist rear cross (`DumpTruckBed.lua` pivots match that mesh).

**Verified:** Local SP client with the bed raised: wheels sit in the arches on the white and heavy trucks, hoist struts sit on the rails, and the ram is visible under the bed.

## Known Limitations

- **Mechanics diagram** – Uses vanilla pickup overlay via `carMechanicsOverlay = Base.PickUpTruck` in `vehicle_dumptruck.txt` (functional, not FE6-accurate). Custom overlay art is optional follow-up.
- **Bed and hoist tilt** – The dump bed and hoist raise and lower on the local client (`DumpTruckBed.lua`). Other players receive a `bedPose` relay. Two-client visibility of that pose is still open (see Open Issues).
- **Erosion cannot be re-enabled** – Once gravel is placed we call `disableErosion()`. If the player removes gravel (e.g. shovels), the game has no API to re-enable erosion on that square. “Traffic maintains the road” is not feasible without a game change.
- **Tile-gap when skipping tiles between ticks** – **Resolved:** a pour tick rasterises the area swept since the last one, so tiles between two ticks are covered on any heading at any speed (see Resolved “Diagonal roads come out as a notched staircase”).
- **One blend per square** – **Resolved (stage 1 multi-overlay):** a floor carries one edge-blend sprite per exposed face. `placeEdgeBlend` keeps other faces; cleanup removes only stale directions; `classify` reports every blend direction; `addEdgeBlends` places every open outward face on a diagonal end square.
- **MP join fails on `DoLuaChecksum` (engine bug, any mod)** – A joining player is dropped with "File doesn't exist on the server" naming a mod Lua path that may not exist, e.g. `42.20/media/lua/client/DumpTruck/DumpTruckBed.lua` when the file lives under `shared/`. The server compares the client's Lua files **by list position** in groups of 20 (`NetChecksum.GroupOfFiles`), and `LuaManager.LoadDir` sorts only base-game files — mod files are appended in raw directory-traversal order, which differs between a Linux/Docker server and a Windows client. Different order, failed compare, and the reported path is whatever sat at the mismatched index. Affects any mod; reported since 42.13.2. Server-side workaround is `DoLuaChecksum=false` (costs the anti-cheat check, not mod behavior); a third-party Java patch that forces a case-insensitive sort before hashing exists but is only tested against 42.14.1.

## Open Issues

- **MP bed and hoist pose for other players** – Other players need to see the dump bed and hoist raise and lower. The driver owns the pose: `DumpTruck_part.SetBedRaised` sends `bedPose` (`vehicle`, `setId`, `angle`, `target`) when `DumpTruck.isLocalBedPoseOwner` is true. The server relays that command. The listener applies it with `DumpTruck_part.ApplyRemoteBedPose` and interpolates locally in `UpdateBedPose`. This path has no two-client dedicated-server check. Three gaps sit on that path:
  - Pose publishes on `SetBedRaised`, and again when a moving pose first takes a pool set. Interpolation frames stay on the driver.
  - A player who loads the truck after the raise has no catch-up pose.
  - `dumpSoundStart` runs `playRemoteBedUp`, which plays `HydraulicLiftRaised` on the listener. The bed raise itself comes from `bedPose`.
  Verify on two clients: driver raises and lowers; listener sees the bed and hoist move; a second player who walks up mid-dump sees the raised pose.
- **Junk tip-out sound** – Each item the bed drops plays one short clip from the truck as it leaves. Design-notes “Tipping out the rest of the bed”.
- **Straightaways: edge blends not filling in** – SP and MP verified for pour effect and edge blends (SP fix: server no longer re-places in same process; MP: dedicated server still places and syncs). If rare edge cases appear, investigate.
- **One unclean edge blend observed** – Server coords (16360, 702): tile is on the **edge next to a gap filler**; several other gap-filler edges are fine, this was the only one. **Note:** Something about this spot left a blend we didn't clean. The suspected cause — cleanup skipping row ends, which is where a gap-filler-adjacent square usually sits — no longer holds: `smoothRoad` runs `removeOppositeEdgeBlends` over every square in a column, ends included. Watch for it recurring.
- **Dump loop sounds low and rumbling** – Observed in play: the gravel loop reads as a low rumble, missing the high end where the pouring gravel lives. The loop plays `media/sound/new_gravel_loop.ogg` (66 KB) via `GravelDumpLoop` in `sounds_dumptruck.txt`, and the sound folder also carries an unused `gravel_loop_12s.ogg` (116 KB) and `gravel_dump_dry.ogg` — worth comparing the three by ear, since the shipped loop is the leanest of them. Nothing in the pour path touches audio: sound is start, loop and end only, with no per-square clip, and both the script and the ogg files are byte-identical to `42.13`.
- **Turn off debug before release** – `DumpTruckCore.debugMode` in `DumpTruckCore.lua` must be `false` before packaging/release (see design-notes “Debug”).
- **Shovel + overlays** – Separate follow-up: [`plan-shovel-overlays.md`](plan-shovel-overlays.md) (UC1 add beside road; UC2–UC6 remove edge/centre/gap filler/spur/last tile).
- **Snap Line UX** – Future ideas in design-notes: auto-regulator on engage, preview line on ground, pre-aim mode. No decision yet on priority.
- **Dumping on other vehicle models** – Players ask to use this dump/pour on more than the current dump-truck script (`VEHICLE_SCRIPT_NAME`). Follow-up; no work now.
- **Diagonal outer teeth / angle-dependent width** – Near-diagonal pours fill staircase L-pockets with gap fillers outside the band, so the road can look wider and toothier than on a cardinal; redriving can grow another row. Parked; tradeoff between stable one-time teeth and same-width-every-heading not chosen yet.
