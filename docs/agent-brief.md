# Dump Truck Gravel Mod – Agent Brief

## What It Does

Adds a dump truck (Volvo FE6) that places gravel, sand or dirt on the ground to build roads. The player loads bags into the bed, raises the bed, and drives slowly while dumping; a bag use is consumed from the bed and the floor placed under the truck with a short pour animation. A mixed bed is spent in bed order, and any non-pourable items back there are tipped out one per tile as the truck goes. Roads blend at edges with terrain, and corners get gap fillers. **Snap Line** (v1.3.0) lets the player lock gravel placement to a cardinal grid line (N/S/E/W) via the radial menu so roads stay straight even if the truck wobbles. Erosion is disabled on placed gravel so grass and trees don’t grow through the road. All behavior is Lua-only; no steering control from Lua (see design-notes for why).

## Build Support

- **42.20:** `Contents/mods/DumpTruckGravelMod/42.20/` – Active development and the Workshop branch to keep. Lua, media, and vehicle script live here.
- **42.13:** Still in the tree as a frozen v1.3.1 branch. **Next release:** delete `Contents/mods/DumpTruckGravelMod/42.13/` so Road Builder ships a single build folder (repo policy: at most two game-build folders; this mod goes to one until a newer PZ branch is needed).

## Key Flow

1. **Radial menu (V)** – Hooks `ISVehicleMenu.showRadialMenu`. For the dump truck script: adds slices Start/Stop Dumping, Road Width (2/3 tiles), Enable/Disable Snap Line (with direction label). Icons from `media/ui/vehicles/` (8-bit PNG, white stroke).
2. **Start dumping** – Sets `DumpTruck.dumpingActive`, starts the gravel loop with `playSoundImpl` and stores `DumpTruck.dumpLoopHandle`, begin bed-up state. Stop clears the switch, stops the handle, bed down.
3. **Gravel tick** – While dumping, shared logic runs each tick: get vehicle position and direction (`DumpTruckCore.getVectorFromPlayer` or Snap Line locked vector), brake/drift check if Snap Line active, sweep the band since the last pour, and on each square place the next bed material (and gap fillers) with pour effect, then tip out one junk item. Consume from bed inventory. Stops when the bed holds neither pours nor junk.
4. **Pour effect** – Client-only: when gravel is placed, add fake floor + overlay objects; over ~360ms swap overlay sprites then remove overlays to reveal gravel. Same delay for gap filler square so it doesn’t pop in early.
5. **Snap Line** – On engage: require ~25° of cardinal, capture and snap forward vector and cross-axis from `getVectorFromPlayer`, store on this client (`DumpTruckSnapLine`). In dump path: if active, use locked position and vector. The lock releases on stop dumping, leaving the truck, a different cardinal heading, radial disable, brake, or drift &gt;3 tiles. Brake and drift also stop dumping.

## Key Code & APIs

- **Namespace / modules:** `DumpTruck` (shared, gravel placement), `DumpTruckCore` (shared, vector/position), `DumpTruckSnapLine` (shared, engage/disengage/snap), `DumpTruckConstants` (shared), `DumpTruckPourEffect` (client), `DumpTruckBed` (shared), `DumpTruckOverlays` (shared). Menu: `ISVehicleMenuDumpTruck.lua` (client, hooks radial). Loot: `DumpTruckDistributions.lua` (server, `OnPreDistributionMerge` adds `CrateGravelBags` to construction and McCoy logging rooms).
- **Config:** `DumpTruckConstants`: vehicle script name, `POURABLES` (bag → floor sprite → `pouredFloor` type for gravel/sand/dirt), drift/engage thresholds for Snap Line, pour stage ms, road width extents, bed-up speed limit, etc. Client Lua: `DumpTruck.dumpingActive`, `DumpTruck.dumpLoopHandle`, last-pour coords, `DumpTruckSnapLine` lock. Vehicle modData: `wideRoadMode` (`nil`/`true` = 3-tile pour, `false` = 2-tile), `initialized`. Floor modData: `pouredFloor` (vanilla's own key) is what marks a square as a road of ours.
- **Events:** Radial menu is hooked by overriding `ISVehicleMenu.showRadialMenu`. Pour effect and gravel tick are driven from existing game update paths (client/server as appropriate). Dump and pour start/stop send `dumpSoundStart` / `dumpSoundStop` and `pourSoundStart` / `pourSoundStop` so other MP clients start and stop the same local clips on that truck. The driver also sends `bedPose` so other clients can raise and lower the bed and hoist. MP visibility of that pose is an open check in `docs/bugs.md`.
- **Audio:** Managed dump, hydraulic, and hopper-fill clips start with `vehicle:playSoundImpl(name, nil)` through `DumpTruckSound.play`. Each client stores its own handle and stops that handle. Gain is zoom × Vehicle Engine Volume.
- **APIs used:** `vehicle:getAngleZ()`, `getScript()`, `getModData()`, `getEmitter()`, `playSoundImpl`, `isBraking()`; `getCell()`, square methods, `AddTileObject`/`RemoveTileObject`, `getSprite()`, `DirtySlice()`, `RecalcProperties()`; `disableErosion()`; texture pack and sprite names from mod media. **Not used:** steering (CarController not exposed), `setAngles` (flips truck), re-enable erosion (no API).

## References

- **Design notes (source of truth):** `docs/design-notes.md` – vehicle direction, erosion, pour effect, Snap Line, Sound/zoom, Tile-gap TODO, dead ends (steering).
- **Loading hopper:** `docs/loading-hopper.md` – per-tile FBX slice, draw transform, collision, stamp, rebuild/install.
