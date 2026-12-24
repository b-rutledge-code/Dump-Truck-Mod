# Dump Truck Gravel Mod – design notes

Mod-specific design and future ideas (not general PZ modding knowledge).

---

## Debug

**Single debug flag:** `DumpTruckCore.debugMode` in `DumpTruckCore.lua`. When `true` you get both:

- **Console logging:** `DumpTruckCore.debugPrint()` runs. Minimal logs (gated by this flag only): `[DumpTruck] vehicle tile (tx, ty, z)`; `[DumpTruck] tile (x, y, z)` on each gravel placement; `[DumpTruck] edgeBlend (x, y, z) <sprite>`; `[DumpTruck] gapFiller (x, y, z)`; `[DumpTruck] cleanup (x, y, z)` when a blend is removed. All in DumpTruckGravel.lua and DumpTruckOverlays.lua.
- **Endless gravel:** `consumePourableFromTruckBed` returns without consuming, `getPourableUses` returns 100, and `peekNextPourable` always answers gravel. So the truck never runs out and you can test roads without loading sacks. `getJunkCount` returns 0, so debug runs pour without emptying the bed of anything else.

**Set to `false` before release.** See bugs.md open issue.

---

## Overlays are classified from sprites

An overlay is a sprite attached to the gravel floor with `AttachExistingAnim`, and that attachment is the only record of it. The engine serializes attached sprites in `IsoObject.save`/`load` and ships them inside the `UpdateItemSprite` packet, so both persistence and multiplayer sync come for free.

**Reading an overlay back:** `DumpTruckCore.classifySquare(square)` reads the floor sprite and the `pouredFloor` stamp first. Grass, interiors, and unmarked natural floors return nil here. Candidate road squares then collect attached sprite names and hand them to `DumpTruckOverlayClassify`, which returns `gravel`, `edgeBlend` (with the cardinal it faces) or `gapFiller` (with its triangle offset), each carrying the `material` it was poured from, or nil when the floor is not ours.

**The tileset math:** Blend and triangle sprites share the `blends_natural_01` sheet, 16 tiles per row, one row per terrain. Position within the row is what carries meaning:

| In-row offset | Meaning |
|---|---|
| 0, 5, 6, 7 | Whole terrain tile — a square we can blend against |
| 1-4 | Gap filler triangle |
| 8-15 | Edge blend, two variants per cardinal (N 8/12, W 9/13, E 10/14, S 11/15) |

Dividing by 16 normalizes any variant to its row start, which is how a blend for one terrain is derived from a neighbor's sprite.

**Cleanup rule:** A blend belongs on a gravel-to-terrain edge, so one whose direction faces a gravel neighbor is a stale seam and gets removed. Direction is what makes this safe at the end of a road row, where the blend faces outward at terrain while gravel continues behind it.

`DumpTruckOverlayClassify` is pure Lua — strings and tables, no game globals — so `scripts/run-overlay-tests.sh` runs it under plain `lua`. Keep it that way; live-square access belongs in `DumpTruckCore`.

---

## Multi-material pouring (IMPLEMENTED)

The truck pours gravel, sand or dirt. `DumpTruckConstants.POURABLES` holds the triple for each — bag, canonical floor sprite, `pouredFloor` type — matching vanilla: `ISInventoryBuildMenu` spills each bag onto that canonical sprite and `ISNaturalFloor` stamps that type. Gravel also carries `sprites`, the four tiles `ISShovelGroundCursor` treats as gravel; truck pours and new gap fillers pick uniformly among them. Sand and dirt stay on one sprite.

| Bag | Floor sprite(s) | `pouredFloor` |
|---|---|---|
| `Base.Gravelbag` | `blends_street_01_48` / `_53` / `_54` / `_55` (canonical bag spill `_55`) | `gravel` |
| `Base.Sandbag` | `blends_natural_01_5` | `sand` |
| `Base.Dirtbag` | `blends_natural_01_64` | `dirt` |

**A road is known by its stamp, not by its sprite.** Gravel variants are placement art; the stamp is what marks a finished pour. The sprite-only fast path stays the canonical bag-spill tile `_55` for legacy unstamped pours. Sand and dirt pour onto the tiles beaches and dirt fields are made of, and dirt in particular pours onto `blends_natural_01_64` — the same tile `ISShovelGround` leaves behind when ground is dug up. So `DumpTruckOverlayClassify.getPouredMaterial` reads `pouredFloor`, keeping that `_55` fast path for roads poured before the truck recorded anything.

Two mistakes this avoids, and they pull in opposite directions:

- Refusing to pour on ground that merely looks like the material. A beach is a valid place to lay a sand road, and a sprite check would skip it.
- Pouring a second time on a road we already laid. Sweeps between ticks overlap on purpose, so the same tile is offered repeatedly; without the stamp each pass would charge another bag.

`isSquareValidForPour` matches vanilla's `ISNaturalFloor:isValid`: it skips only when the square is already a finished pour of the **same** material. Overlapping band ticks therefore do not re-charge sand-on-sand (or gravel-on-gravel), while a later pass dumping dirt can bury a gravel road.

**Strict bed order.** `peekNextPourable` walks the bed container front to back and takes the first bag with uses left, so a striped road records how the truck was packed rather than any ranking of materials.

**Consume by type.** The driver's client picks the material for a tile and sends that bag type with the pour; the server spends *that* bag. Picking again on the server would let the floor and the charge disagree when a bag empties while the message is in flight.

**Gap fillers take the material of the road square that opened the pocket**, which `checkForCornerPattern` reports alongside the pocket. A column can straddle a stripe boundary, so there is no single material for a row.

**Blends need nothing new.** They are derived from the *neighbour's* terrain row, not from the road, so the same offset math serves all three materials.

---

## Tipping out the rest of the bed (IMPLEMENTED)

A poured tile also drops one non-pourable bed item when there is any. Junk is everything in the bed that is not a pourable bag, not `Base.EmptySandbag`, and not the included `Base.Shovel2` — empties stay for refill, the stock shovel stays with the truck, player stash tips out.

A run stays armed while the bed holds pours **or** junk, so a bed of loose items with no bags still empties itself along the sweep without laying any floor.

**The drop happens where the world is owned.** `IsoGridSquare.AddWorldInventoryItem` only transmits when the server makes the call, so a client doing it itself would create an item nobody else sees and that vanishes on reload. The client sends `ejectJunk`; the server removes from the bed and drops. Same split as the pour and as `applySmoothRoad`.

**Squares already tipped onto are remembered for the run** (`DumpTruck.junkedSquaresByVehicleId`, client-local beside the dump session and cleared with it). A pour does not need this because a finished road square is skipped on sight, but a bare square carries no such mark, and consecutive sweeps overlap by design — without it a truck inching forward would pile item after item onto one tile.

**Tip-out sound (todo).** Each item the bed drops plays one short clip from the truck as it leaves.

---

## Sandbox option: admin-only dump trucks (no world spawn)

**Desired behaviour:** A sandbox (or mod) option so dump trucks **do not** appear in normal vehicle spawn tables—i.e. they are only available to admins (spawn menu) or when explicitly added to the world. Useful for servers that want the truck as a tool without it spawning in the world.

**Implemented.** Sandbox option **DumpTruckGravelMod.AdminOnly** (boolean, default false). Design intent:

- When the option is **on**: do **not** register the dump truck with vehicle zone distribution / spawn tables; the truck only exists when an admin spawns it or it’s placed in the map.
- When **off** (default): dump truck can spawn in the world like other vehicles.

**MP option:** For multiplayer; set by the host so dump trucks don’t spawn in the world and only admins can spawn or place them. **Files:** `media/sandbox-options.txt` (option definition); `media/lua/shared/Translate/EN/Sandbox.json` (EN label/tooltip, 42.15 .json format); `VehicleZoneDistribution_DumpTruck.lua` gates on `getSandboxOptions():getOptionByName("DumpTruckGravelMod.AdminOnly"):getValue()`. See reference/general/pz-modding-knowledge.md § Sandbox options.

AdminOnly gates **truck** world spawns only. Crate bags stay on the room lists below.

---

## Gravel-bag crates

`DumpTruckDistributions.lua` (server) hooks `OnPreDistributionMerge` and appends vanilla `CrateGravelBags` when that name is missing. Per-container chance is `weightChance / sum of that list`. `max` is how many containers in one room can win the recipe.

| Room | Container | weightChance | Chance | max |
|---|---|---|---|---|
| `construction` | `other` | 115 | 115 / 575 = 20% | 4 |
| `loggingfactory` | `crate` | 40 | 40 / 200 = 20% | 4 |
| `loggingwarehouse` | `crate` | 40 | 40 / 200 = 20% | 4 |

Vanilla garage crates, garden-store misc, shed misc, and warehouse cardboard (`smallbox`) already roll the same recipe.

---

## Vehicle direction (gravel dumping)

We use **vehicle `getAngleZ()`** (converted to a unit vector) for dump direction, not the driver's `getForwardDirection()`.

**Why not driver direction:** The driver's forward is only updated when the vehicle runs `playCharacterAnim()` (e.g. driving pose). That runs when the anim is set or changed, not every frame, so `driver:getForwardDirection(vector)` can be stale when we read it each dump tick. **Prefer `vehicle:getAngleZ()`** and build (fx, fy) in Lua for the vehicle's actual facing.

---

## Future idea: traffic maintains the road

If the game ever exposes a way to re-enable erosion (e.g. `square:enableErosion()` or callable `ErosionData.Square.reset()`):

- **"Traffic maintains the road"** – Gravel could expire / erosion could turn back on only when the road is no longer driven on; driving on it would stave off decay.
- Would need per-tile "last driven" (or similar) and an API to re-enable erosion on that square.

Currently not possible: erosion can only be disabled from Lua, not re-enabled.

---

## Erosion and gravel (custom tiles, re-enable)

**When erosion runs:** Erosion is driven by `EveryTenMinutes()` → `mainTimer()`. `eTicks` advance once per in-game day (144 × 10 min). Each loaded square is processed at most once per eTick. So erosion runs every 10 in-game minutes at the world level; per-square update is once per in-game day.

**Which floors get erosion:** Erosion only runs on a subset of floor types. The engine uses **ErosionRegions** (e.g. `blends_natural_01`, `blends_street`) plus null regions with wall/exterior checks. If the floor's sprite doesn't match any region, the square is still "seen" by erosion once—and that's when the trap happens.

**Why a "custom non-erodable" sprite is a bad idea:** The idea was: use a custom gravel sprite that doesn't match any erosion region, so we never call `disableErosion()`. Then when the player shovels the gravel or swaps the floor, erosion could run again. **In practice:** When a chunk is first processed by erosion and the square has that custom floor, `validateSpawn()` finds no matching region and sets `doNothing = true`. That value is persisted. Nothing in the game resets erosion when the floor changes (digging or swapping doesn't call `ErosionData.Square.reset()`). So the square is permanently non-eroding even after the gravel is gone. This "first seen with custom floor" case happens whenever someone crosses into a chunk that was gravelled before that chunk was ever processed by erosion—e.g. every new chunk boundary—so the edge case is common, not rare.

**Vanilla tiles:** `blends_natural_01*` and `blends_street*` match a region, so those floors keep an erosion category from this path. Carpentry and other non-matching floors can receive `doNothing` on first `validateSpawn`. Player-built B42 floors also call `disableErosion()` in `BuildRecipeCode.floor.OnCreate`.

**"Hitching a ride" on an existing region:** We could use a vanilla sprite that *does* match a region so `doNothing` is never set. Then the square would remain "erodable" after we swap or dig. But then that region's erosion category (cracks, vegetation, etc.) runs on that square. We'd need a vanilla tile that matches a region but is effectively a no-op for that category, or we'd have to accept some erosion (e.g. cracks or grass) on gravelled squares. Not explored further for this mod.

**Conclusion for this mod:** We call `disableErosion()` after placing gravel so the tile stays clear. Re-enabling erosion (e.g. "traffic maintains the road") is not possible without a game API; avoiding `disableErosion()` via a custom non-matching sprite does not work because the engine sets `doNothing` on first encounter anyway.

### Erosion on vanilla game roads

Vanilla in-game roads use `blends_street` tiles that match the **street** erosion region. Street erosion paints cracks and, on some squares, crack grass. Trees and bushes belong to the nature region (`blends_natural_01*`).

Truck gravel uses the same `blends_street` family (`_48` / `_53` / `_54` / `_55`). Erosion classifies a square once, from the floor present at first `LoadGridsquare`. A grass square already classified as nature keeps those nature categories after `addFloor` swaps the sprite, so trees and grass can still appear on the road. `disableErosion()` stops that leftover nature update. Map streets that were classified as street keep street cracks unless `doNothing` is set. Shared write-up: `reference/general/gravel-floors-and-erosion.md`.

### Idea: wipe foliage but allow cracks

Let erosion run but periodically remove foliage objects (trees, bushes) from gravelled squares. This would let cracks appear (cosmetically appropriate) while preventing trees. Concern: polling all gravel squares for foliage objects could be expensive for large road networks.

---

## Gravel dump visual / animation

**Transparency / fade-out is not viable:**

- `IsoObject.setAlpha()` is used by the game for per-player **wall cutaway** (see-through walls), not for blending or fading floor sprites. There is no Lua API for sprite alpha blending on floors.
- Even if we could fade the gravel sprite, there is **no subfloor layer** to reveal underneath—the gravel is the floor. So a "fade to show road underneath" idea doesn't apply.

See also **Post-Release → Not Feasible**: "Gravel dumping animation" (no Lua API for sprite alpha blending).

**Particle system is not open to Lua modding:**

- The engine's particle systems (`ParticlesFire`, weather particles) are Java-only and **not exposed** to Lua. There is no API from Lua to spawn or configure custom particle effects (position, velocity, texture, etc.).
- **IsoFireManager** and **IsoFire** are exposed to Lua, so you can start a fire on a square and get the built-in fire/smoke look via attached anims—but that uses the game's fire logic and "Fire"/"Smoke" sprites, not a generic "spawn particles here" API. Not suitable for custom gravel-dust.
- **Conclusion:** Custom "gravel dust" or other dump visuals via particles would require a game change that exposes a particle API; from Lua alone there is no supported way.

**Short-lived custom sprites — IMPLEMENTED (v1.2.0):**

### Architecture: synchronous floor + stacked overlays

The pour effect places gravel immediately but hides it behind temporary overlays that animate the "pouring" visual. This ensures `smoothRoad` edge blends work correctly (they need the real gravel floor to already exist).

**On each square when gravel is placed (`DumpTruckPourEffect.schedulePlaceAndEffect`):**

1. Save the name of the existing floor sprite (e.g. `blends_natural_01_0`).
2. Call `placeRoadFloorOnSquare()` immediately — the real road floor is now the floor.
3. Call `consumePourableFromTruckBed()` with the bag the tile was scheduled with — deduct from inventory.
4. Create **IsoObject #1 ("fakeFloor")** using the saved old floor sprite → `square:AddTileObject(fakeFloor)`. This visually hides the gravel underneath.
5. Create **IsoObject #2 ("overlay")** using `POUR_SPRITES[1]` (sparse speckles on transparent background) → `square:AddTileObject(overlay)`. This sits on top of the fake floor.
6. Store `{ fakeFloor, overlay, square, stage=1, nextSwapAt=now+POUR_STAGE_MS }` in a `pending` table.

**Animation progression (`onTick`):**

- Each tick, check `pending` entries against `getTimestampMs()`.
- If `now >= nextSwapAt` and not on the final stage: swap the overlay's sprite to the next `POUR_SPRITES` entry (more gravel speckles), call `overlay:DirtySlice()`, advance stage.
- When the final stage expires: remove both fakeFloor and overlay from the square, call `sq:RecalcProperties()` and `sq:DirtySlice()`. The real gravel floor is revealed.

### Sprite stages

Three stages, progressing from sparse to dense gravel speckles on a transparent background:

| Stage | Sprite | Density |
|-------|--------|---------|
| 1 | `dumptruck_pour_00` | ~6% (sparse) |
| 2 | `dumptruck_pour_005` | ~13% (mid) |
| 3 | `dumptruck_pour_01` | ~20% (medium) |

After stage 3 completes, overlays are removed and the full gravel tile is visible.

### Timing

`POUR_STAGE_MS = 120` — each stage lasts 120ms, total animation ~360ms. This was tuned through in-game testing; shorter felt too abrupt, longer was noticeable as a delay.

**Future idea: speed-scaled duration.** The stage duration could scale with vehicle speed (`vehicle:getCurrentSpeedKmHour()`) so the effect completes faster when the truck is moving quickly and lingers when crawling. Not yet implemented.

### Assets

Sprites are 128×256 transparent PNGs with grey gravel speckles at increasing density. Generated via a Python script using `struct`/`zlib` (no PIL dependency). Source PNGs and TOMLs live in `media/texturepacks_src/pour/`. Compiled into `media/texturepacks/DumpTruckGravelMod.pack`.

### Key learnings

- **Stacked IsoObjects work.** You can `AddTileObject()` multiple IsoObjects on a square and they render in order. `RemoveTileObject()` removes a specific one without affecting others or the floor.
- **`DirtySlice()` is the correct method** to force a re-render after changing a sprite on an existing IsoObject. `setDirty()` does not exist on IsoObject.
- **Sprite transparency works** — the game renders alpha channels from PNGs in texture packs. Transparent areas show whatever is underneath. Runtime alpha (`setAlpha()`) is still wall-cutaway only.
- **`smoothRoad` needs real gravel floors** — it checks adjacent squares for gravel sprites to decide edge blends. If gravel is deferred (placed later by `onTick`), `smoothRoad` won't see it. The synchronous placement + overlay approach solves this.
- **Edge blends are hidden by the pour effect** — they attach via `AttachExistingAnim` to the gravel floor, which is behind the fake floor + speckle overlay. They only become visible when the overlays are removed. No timing issue.
- **Gap fillers appear before pour finishes (known issue, fixed)** — gap fillers call `placeGapFiller` on a *separate neighbor square* with no pour effect. The gravel + triangle overlay appears instantly while adjacent road tiles are still mid-animation. Fix: delay gap filler placement by the same duration as the pour effect (~360ms) using the `pending` system. The gap filler square gets a fake floor overlay that hides it until the timer expires, then removes the fake floor to reveal the gravel + triangle underneath. No per-terrain pour sprites needed.

### setMaxSpeed is not a speed cap (removed in v1.2.0)

`vehicle:setMaxSpeed()` does not hard-cap speed. The engine tapers force over a 20 km/h window above the set value (formula: `engineForce * ((maxSpeed + 20 - speed) / 20)`). Setting it to 5.0 means force starts reducing at 5 but doesn't reach zero until 25 km/h. It also wrecks gear ratios (`speedPerGear = maxSpeed / gearCount`) and steering sensitivity (`1.0 - speed / maxSpeed` clamps to 0.1 at "top speed"). Removed entirely — dump speed is uncapped.

### Vehicle mechanics diagram (carMechanicsOverlay)

The mechanics UI (open hood → E) draws the left-hand diagram from `ISCarMechanicsOverlay.CarList` using vanilla PNGs under `media/ui/vehicles/mechanic overlay/`. The vehicle script sets **`carMechanicsOverlay = Base.PickUpTruck`** so the dump truck reuses the pickup **`truck_`** overlay (cab + bed layout, closer than `Base.Van` for a truck). Not pixel-accurate for the FE6 model; a custom `imgPrefix` and art set can replace it later (see vanilla `ISCarMechanicsOverlay.lua`).

### How to add sprites (for pour effect or any custom sprite)

1. **Create the image(s)**  
   PNG format, **lowercase** filenames (e.g. `dumptruck_pour_01.png`). Use alpha for transparent areas. Typical tile sprite size is up to 128×256; match your use case (e.g. one tile-sized PNG per frame).

2. **Create a texture pack**  
   PZ loads sprites from `.pack` files (texture atlases). Two options:
   - **TileZed:** Tools → .pack files → Create .pack File. Choose the folder containing your PNG(s). Save as e.g. `media/texturepacks/DumpTruckGravelMod.pack` in the mod. TileZed will trim and pack the images and generate entry names from filenames.
   - **pz-pack tool** (see `reference/pz-pack/README.md`): Put each PNG in a folder with a matching TOML file. **Critical: the TOML filename stem must match the PNG filename stem** (e.g. `dumptruck_pour_01.png` needs `dumptruck_pour_01.toml`). A single TOML for multiple PNGs won't work — the tool pairs by name. Each TOML specifies `pos` and `size`. Run `pz-pack-tool pack ./InputDir ./OutputFile.pack`.

3. **Place the pack in the mod**  
   e.g. `Contents/mods/DumpTruckGravelMod/42.20/media/texturepacks/DumpTruckGravelMod.pack`.

4. **Register the pack in mod.info**  
   Add a line: `pack=DumpTruckGravelMod` (name without `.pack`). The game loads this pack with the mod.

5. **Use in Lua**  
   Sprite name in code is the **PNG filename stem** (e.g. `dumptruck_pour_01`). Use `getSprite("dumptruck_pour_01")` to get the sprite object, then `IsoObject.new(getCell(), square, getSprite("dumptruck_pour_01"))`.

**References:** PZwiki [Adding new tiles](https://pzwiki.net/wiki/Adding_new_tiles); `reference/pz-pack/README.md` (TOML format, transparent padding).

---

## Bed tilt animation (what it would take)

To animate the back of the truck tilting when dumping (bed up/down):

1. **If the model already has a tilt animation**  
   The Volvo FE6 dump mesh (`fhqFE6Dump`) may already include a bed-raise anim. You'd need to: (a) confirm with the model author or by inspecting the mesh/anim list, (b) find the anim ID for the TruckBed part, (c) from Lua call the part's animation when `dumpingGravelActive` turns true/false. No 3D or animation skill needed—only hooking existing anims.

2. **If the model has no tilt animation**  
   You'd need either:
   - A **second mesh** (bed in raised position) and a second **model** block in the vehicle script (e.g. `model Raised` with that mesh), then switch the part's model state from Lua when dumping starts/stops; or  
   - A **new animation** (bed rotating from down to up) authored in a 3D tool (e.g. Blender), exported for PZ, and wired in the vehicle script.  
   Both require someone who can edit the 3D model or create animations.

3. **No "set rotation" API**  
   There is no known Lua API to just set a part's rotation (e.g. "tilt bed by 45 degrees"). Tilt is done via pre-made meshes or animations, not script-driven angles.

**Summary:** Easiest path is if the existing model already has a bed tilt; then it's Lua-only. Otherwise you need a 3D/animation asset (second mesh or new anim) and possibly an animator or the original model author.

**Reference:** Skizot's Dump Truck (Workshop 2964155927, mod ID FiliDumper) uses **two static meshes** (bed down / bed tilted) and swaps them in Lua with `part:setModelVisible("ModelName", true/false)` when the trunk is locked—no animator, no timeline. Same pattern we'd use with a Blender-tilted mesh.

### Creating a tilted bed mesh in Blender

If you have permission to use or change the model, adding a tilted-bed pose is straightforward:

1. **Import the model**  
   Bring the vehicle (or just the bed submesh) into Blender. PZ often uses FBX; check what the mod ships (e.g. under `media/models/` or similar).

2. **Isolate the bed**  
   Select only the bed mesh. You may match by name to what the vehicle script uses (e.g. the part that has the trunk/bed mesh).

3. **Tilt the bed**  
   - Define a **pivot** where the bed hinges (usually at the front of the bed, against the cab).  
   - Rotate the bed around that axis (often X) by ~30-45 degrees.  
   - No animation needed—just a single posed mesh.

4. **Export a second mesh**  
   - Duplicate the bed in Blender: one at 0 degrees, one tilted.  
   - Export so the game has two meshes (e.g. `Trunk` and `TrunkDump`), then in the vehicle script add a second **model** block for the tilted mesh and switch visibility from Lua (same pattern as FiliDumper).

**Difficulty:** Conceptually simple (one rotation, then export). The fiddly parts are matching PZ's export scale/axes so the tilted bed lines up in-game, and choosing the right pivot so the tilt looks hinged at the cab. If the mod does not ship source, you may need to extract or convert the mesh first.

---

## Cardinal Lock – steering the vehicle from Lua (DEAD END)

**Goal:** When dumping gravel, lock the truck's heading to a cardinal direction (N/E/S/W) so roads come out straight.

### State machine (works)

In `DumpTruckCardinalLock.lua`, when dumping is active we check if the vehicle heading is within `DETECTION_THRESHOLD` (10 degrees) of a cardinal direction for `DELAY` (3 s). Once the timer expires and heading is within `LOCK_THRESHOLD` (10 degrees), the lock engages. It releases on braking or deliberate steering input. This part works correctly.

### Steering correction (NOTHING WORKS)

Every approach to actually steer the vehicle toward the locked heading from Lua has failed:

| Approach | What happened |
|----------|---------------|
| `setCurrentSteering(correction)` | **Overwritten by CarController.** `OnPlayerUpdate` fires at IsoPlayer:2302, then `updatePhysics()` fires at 4762 which calls `CarController.update()` → `setCurrentSteering(vehicleSteering)` → `Bullet.controlVehicle(...)`. Our value never reaches the physics step. Truck stays ~4 degrees off, drifts one tile every few seconds. |
| `controller.clientControls.steering` | **CarController is not exposed to Lua.** `BaseVehicle` is in `LuaManager.Exposer.setExposed()` (line 2313 of LuaManager.java) but `CarController` is not. `vehicle:getController()` returns an opaque Java object; `ctrl.clientControls` is always nil from Lua. Complete dead end. |
| `vehicle:setAngles(x, y, z)` | **Flips the vehicle.** Sets the Bullet rigid body's world transform directly. Heading correction was perfect in logs (error converged to 0.00 in 5 frames, held exactly). But overriding the transform conflicts with Bullet physics internal state (velocities, wheel contacts, suspension forces). Vehicle **rolls sideways and flips** within seconds. Tried forcing X=0, Y=0 with a 0.5-degree dead zone; still flipped. Unsafe on a moving vehicle. |
| `OnTick` post-correction | Runs after `updateControls()` but before next frame's `updatePhysics()`. Setting `setCurrentSteering` here doesn't help because `CarController.update()` reads its own internal `vehicleSteering`, not the vehicle's `currentSteering` field. And `clientControls` isn't accessible (see above). |

### Why `setCurrentSteering` gets overwritten (decompiled proof)

**Frame execution order** (from `IsoPlayer.java`):

1. **Line 2302:** `LuaEventManager.triggerEvent("OnPlayerUpdate", this)` — our Lua runs here
2. **Line 4762:** `vehicle.updatePhysics()` → calls `CarController.update()`
3. Inside `CarController.update()`:
   - Line 295: `vehicleSteering` blended toward `-clientControls.steering`
   - Line 326: `vehicleObject.setCurrentSteering(this.vehicleSteering)` — **overwrites our value**
   - Line 330: `Bullet.controlVehicle(...)` — sends to physics engine
4. **Line 4775:** `vehicle.updateControls()` → reads keyboard into `clientControls` for **next** frame

So anything we set on `currentSteering` in step 1 is replaced in step 3 before the physics engine sees it.

### Why `setAngles` flips the truck

`setAngles(x, y, z)` calls through to `Bullet.setVehicleTransform(...)` which directly sets the rigid body's world rotation matrix. But Bullet maintains internal state: angular velocity, suspension forces, tire contact normals. When we set the rotation, these internal values become inconsistent with the new orientation—the engine "sees" forces that should not exist at the new angle and overcorrects, causing a feedback loop that rolls and flips the vehicle within seconds.

**First attempt:** `setAngles(getAngleX(), getAngleY(), correctedZ)` — read back X/Y and only change Z. Amplified small pitch/roll errors over time (X/Y drifted from noise). Flipped within ~10 seconds.

**Second attempt:** `setAngles(0, 0, correctedZ)` with 0.5-degree dead zone — force X=0, Y=0 to prevent pitch/roll accumulation. Still flipped. Even with flat pitch/roll, the yaw change alone creates enough inconsistency with Bullet's internal angular momentum.

### Conclusion

**There is no safe way to control vehicle heading from Lua in PZ Build 42.** The steering controller is not exposed to Lua, steering values get overwritten, and direct transform manipulation breaks physics.

---

## Snap Line — gravel snap (IMPLEMENTED)

Instead of steering the truck (which is impossible from Lua — see "steering the vehicle from Lua" above), **snap gravel placement to a grid line** so the road is straight even if the truck wobbles.

### How it works

1. Player opens radial menu and selects **"Enable Snap Line (N)"** (label shows predicted direction). The mod checks if the truck is within 25 degrees of a cardinal heading (`SNAP_LINE_ENGAGE_THRESHOLD`). If not, engage is refused with a buzzer sound.
2. On engage: capture the actual forward vector from `DumpTruckCore.getVectorFromPlayer()` — the same function the normal dump path uses — and snap it to the nearest cardinal axis. Store the snapped `fx, fy`, the cross-axis coordinate, and heading label on this client (`DumpTruckSnapLine.fx`, `fy`, `axis`, `value`, `heading`). This guarantees the locked vector uses the exact same sign convention as the working dump logic.
3. In `tryPourGravelUnderTruck()`, when Snap Line is active:
   - **Brake check:** if `vehicle:isBraking()`, auto-disengage lock + stop dumping + warning sound.
   - **Drift check:** if the truck has drifted more than `SNAP_LINE_DRIFT_MAX` (3) tiles off the locked line, auto-disengage lock + stop dumping + warning sound.
   - **Position snap:** override `cx` or `cy` with the locked value before the pour point is taken, so both ends of the swept band sit on the locked line.
   - **Forward vector override:** use the stored cardinal `fx, fy` instead of the driver's actual direction, so the band runs along the lock.
4. **Lock release:** stop dumping, leaving the truck, facing a different cardinal than the lock, the radial toggle, brake, and drift all disengage Snap Line. Brake and drift also stop dumping. A heading change keeps dumping and pours along the truck's new heading. The player re-engages Snap Line from the radial menu.
5. The truck can wobble within the locked cardinal — the road still lands on a perfectly straight line of tiles.

### Key design decision: trust the existing forward vector

Early iterations used a hardcoded lookup table mapping `getAngleZ()` cardinal centers to pre-computed `fx, fy` values. This produced a sign convention mismatch with the existing dump logic (which uses `getVectorFromPlayer`), causing gravel to dump from the front or drift off-axis. The fix: capture the real player forward vector at engage time and snap it, so the locked vector is guaranteed to match.

### Files

- `DumpTruckSnapLine.lua` (shared) — `engage()`, `disengage()`, `isActive()`, `getSnappedPosition()`, `getLockedForwardVector()`, `checkDrift()`, `getNearestHeading()`, `maintain()`
- `DumpTruckGravel.lua` — brake + drift check + position/vector override in `tryPourGravelUnderTruck`; `stopDumping()` releases the lock; `onPlayerUpdateFunc` runs `maintain()`
- `ISExitVehicleDumpTruck.lua` — driver exit stops dumping and releases the lock
- `ISVehicleMenuDumpTruck.lua` — radial menu slices: "Enable Snap Line (N)" / "Disable Snap Line (N)" (action-oriented labels with direction)
- `DumpTruckConstants.lua` — `SNAP_LINE_DRIFT_MAX = 3`, `SNAP_LINE_ENGAGE_THRESHOLD = 25`

### Audio feedback

- **Engage:** `VehicleSeatBelt`
- **Disengage (manual or heading change):** `VehicleDoorCloseWindow`
- **Disengage (drift or braking):** `VehicleReverseBuzzer`
- **Engage refused (not facing cardinal):** `VehicleReverseBuzzer`

### UX: action-oriented radial menu labels

Early labeling showed state ("Axis Lock: OFF" / "Axis Lock: N"), which led to accidental engages — users clicked the "OFF" label thinking it would keep it off, but it toggled it on. Changed to action-oriented labels: **"Enable Snap Line (N)"** / **"Disable Snap Line (N)"**. Both show the direction (predicted or current) so the player knows what they're locking to before clicking.

### Previous approach: steering the vehicle (DEAD END)

See "Cardinal Lock — steering the vehicle from Lua" above. Direct steering manipulation failed because `setCurrentSteering` is overwritten by `CarController`, `clientControls` is not Lua-exposed, and `setAngles` flips the vehicle. The gravel snap approach sidesteps all of this.

### Future ideas

- **Auto-regulator (cruise control):** `vehicle:setRegulator(true)` + `vehicle:setRegulatorSpeed(5)` on lock engage so the player doesn't need to hold the gas.
- **Preview line on ground:** Show a visual line at the snap position before dumping starts.
- **Pre-aim mode:** Player aims to set a start marker, then dumps along that line.

---

## Sound — dump session ownership

**Dump switch, loop handle, and last-pour point live on this client.** `DumpTruck.dumpingActive` is the Start/Stop switch (radial label and pour). `DumpTruck.dumpLoopHandle` is the one `playSoundImpl("GravelDumpLoop")` channel on this client. Listeners keep `DumpTruck.remoteLoopByVehicleId[vehicleId]` for the same loop on their copy of the truck. `DumpTruck.dumpLastTileX/Y` and `dumpLastCentreX/Y` are this run’s last pour point. One driver, one truck. Vehicle modData is not used for these: it syncs and is saved. Start/Stop nil leftover `modData.dumpingGravelActive` and `dumpLast*` so old saves drop those keys.

**Stop is by handle on this truck.** Pour stop calls `emitter:stopSound` on the stored handle (`BaseVehicle.stopSound` / `BaseSoundEmitter.stopSound`). End clips play only when a loop was in fact playing. Start stops before it starts and stores the new handle. Radial Start/Stop looks up `playerObj:getVehicle()` at click time; the slice follows `DumpTruck.dumpingActive` at menu open.

**Pour follows the same switch.** `tryPourGravelUnderTruck` runs only when `DumpTruck.dumpingActive` is true. `onPlayerUpdateFunc` runs for the driver only, so a passenger neither pours nor stops someone else's dump.

**Exit is hooked at `ISExitVehicle:perform`,** capturing the vehicle before calling the original. Vanilla triggers `OnExitVehicle` after `vehicle:exit()` and passes only the character, so the event cannot tell which vehicle was left.

---

## Sound — dump mix (zoom and engine volume)

Dump sounds are **file clips** on the vehicle emitter (`sounds_dumptruck.txt`). Loudness is **script `volume` × Lua `setVolume` gain**.

**Script base volumes**

| Sound | `volume` |
|-------|----------|
| `GravelDumpLoop` | `1.0` |
| `GravelDumpStart` / `GravelDumpEnd` | `1.0` |
| `HydraulicLiftRaised` / `HydraulicLiftDown` | `1.0` |

Script `volume` sets the zoomed-in level.

**Gain** (`DumpTruckSound.getGain`): zoom factor × (`getCore():getOptionVehicleEngineVolume() / 10`). Zoom uses the same `t` as vanilla `ParameterCameraZoom`: `(zoom - minZoom) / (maxZoom - minZoom)`, clamped 0–1. `t = 0` is closest. The zoom factor follows the step-van engine `CameraZoom` level: `1 - 0.421*t + 0.111*t*t` (1.0 zoomed in, 0.69 zoomed out). With no local player the zoom factor stays 1.

Managed dump clips start through `DumpTruckSound.play`, which calls `vehicle:playSoundImpl(name, nil)` and applies gain on the returned handle. While a loop handle is stored, `onPlayerUpdateFunc` refreshes loop gain each pour tick. Snap Line and reverse-buzzer vanilla clips stay on `playSound`.

**MP:** Each client starts its own managed clips with `playSoundImpl` and stops the stored handle. The driver sends `dumpSoundStart` / `dumpSoundStop` and `pourSoundStart` / `pourSoundStop` to the server with the vehicle id. The server relays those commands to every other player. Those clients play the same clips on their copy of that vehicle, with their own zoom and engine-volume gain. A truck that loses its driver while the server still has a dump-sound session gets a stop relay so the loop does not stick. Hopper fill uses the same `DumpTruckSound.play` path on the filling player’s client.

---

## FE6 cab size, wheels, and hoist

The Volvo FE6 cab, chassis, fuel tank, and leaf springs use the original mesh size. The four wheel offsets in `vehicle_dumptruck.txt` sit on those axle spots, so the tires fill the arches. The dump bed keeps the ribbed mesh from the 1.11 truck. Hoist struts sit inside the chassis rails. The ram barrel pins to the hoist rear cross; `DumpTruckBed.lua` `BASE_Y` / `LOWER_Y` / `ROD_MIN` / `ROD_MAX` match that mesh.

---

## Bed pose — local tilt and MP relay

The dump bed and hoist tilt on each client from a local pose (`angle`, `target`, pool `setId`). `SetBedRaised` sets the target. `UpdateBedPose` is the client frame walk over loaded dump trucks in `poseByVehicle`. A truck whose square is gone, or whose `isRemovedFromWorld()` is true, leaves that table and releases any pool set it still holds. Init puts a truck back after unload. A moving or held-up bed interpolates and writes model angles, including the hoist. A parked bed skips that pose work and recounts bags every 500 ms for the rest gravel photo. Closing the bed shows the rest models first, then hides the pool set, so the load stays in the box through the swap.

**MP:** The driver publishes `bedPose` when the pose changes at start/stop, and when a moving pose first takes a pool set. The server relays that command. Listeners apply `setId`, `angle`, and `target`, then interpolate on their own client. `dumpSoundStart` / `dumpSoundStop` carry the hydraulic clips for listeners.

Open MP gaps, and the two-client check still to run: `docs/bugs.md` “MP bed and hoist pose for other players”.

---

## Cardinal Lock – UX of starting a straight road

Getting the truck pointed exactly cardinal and beginning to dump at the exact right spot is awkward. Several ideas discussed:

**Problem:** The player wants to start dumping from a precise spot (e.g. the edge of a road for a T-intersection) and go dead straight. But the lock takes 3 seconds to engage, during which gravel is being placed at the truck's actual (non-straight) heading.

**Ideas considered:**

- **Shorter delay:** Risky—could lock on the wrong heading if the player is still turning.
- **Require dead-straight before dumping:** Too restrictive; hard to get exactly 0/90/180/270 before pressing dump.
- **Buffer gravel:** Don't place gravel until the lock engages, then retroactively place it on the locked line. Adds complexity and delay, might feel laggy.
- **Pre-aim mode:** Before dumping, show a preview line on the ground at the nearest cardinal. Player confirms, then dumping starts already locked. Best UX but most implementation work.

**No decision made yet.** The gravel snap approach partially solves this because once the lock engages the line is straight; only the first 3 seconds of gravel (before lock) would be off-line.

---

## Road geometry — the swept band (IMPLEMENTED)

A pour tick lays the road the truck drove since the last one. `DumpTruckBandRaster.getColumns` takes the previous and current pour points and returns the tiles a road of the chosen width covers between them, so the tick rate decides how often the road is measured, not what shape it takes: a truck at speed builds the same road as one at a crawl.

**Coverage is measured per tile, against the swept area.** A tile joins the road when its centre lies inside the rectangle swept between the two pour points. Sampling points along the road's perpendicular instead would break on a 45 degree heading, where that perpendicular runs through tile corners: the tiles its samples land on touch only at their corners and leave holes between them. `tests/band_raster_test.lua` holds the line on this, asserting that a 45 degree sweep is reachable north/south/east/west from end to end.

**Across the road the test is half open** (`-width/2 <= across < width/2`), so a cardinal row is exactly `width` tiles wherever the truck sits inside its own tile. **Along the road it reaches half a tile past each end**, so a crawling truck still lays a row when one tick's pour point lands in the same tile as the last, and consecutive ticks overlap rather than leaving a seam. Re-covering a poured tile of the same material costs nothing: `isSquareValidForPour` passes over it. A different material overwrites.

**An even width has no middle tile,** so the band shifts half a tile across and rides the truck's right rather than straddling it. The across vector is held on the heading's side, which keeps that same side when reversing.

**Tiles come back grouped into columns,** ordered along the road and each column ordered across it. A column is the row shape the smoothing pass has always consumed: its two ends are the road's edges.

### Smoothing a column

`smoothRoad` runs per column. **Gap fillers are checked on every square in it**, because a diagonal road's outer hull is a staircase and its corner pockets sit beside squares in the middle of a column as readily as beside the ends.

**Neighbours come from the cell grid** (`getGridSquare` of the tile beside this one). Cleanup then walks the column and the ring of road squares touching it, so a strip poured beside an older one drops the shared-edge blends, including where that edge sits on a chunk border. `LoadGridsquare` repeats that cleanup on the world owner when a poured square loads, so a seam that was saved with the chunk is gone when the square comes back. Classify reads the floor sprite and stamp first, so grass and interiors skip the attachment walk.

**A gap filler never counts as gravel during corner detection,** neither as a seed nor in a pocket's neighbour count. Every filler a corner check can see is a corner the next tick can build on, so the road grows a fresh row of teeth down its side on every pass. Tried and reverted: an offline simulation of a single run showed the growth converging after two to four tiles, but in the game the same edge squares seed the check tick after tick and it does not.

### Gap filler neighbour rule

A gap filler is a **full road floor** plus a **natural-terrain triangle** over one corner of that square (`ADJACENT_TO_BLEND_MAPPING` offsets 1–4). The triangle marks the open half of an L-pocket: exactly two full-road neighbours on adjacent cardinals.

Those two **road arms** are the faces where a solid full-road neighbour belongs. The other two cardinals are **triangle faces**, running along the triangle half of the tile, and they carry the **opposite-facing** gap filler, whose complementary triangle meets this one across the shared edge. A solid square on a triangle face puts full gravel against a half-grass edge and reads as a grass notch biting into the road.

| Triangle offset | Road arms (solid) | Triangle faces (opposite filler) | Opposite offset |
|---|---|---|---|
| 1 | EAST, SOUTH | WEST, NORTH | 2 |
| 2 | WEST, NORTH | EAST, SOUTH | 1 |
| 3 | NORTH, EAST | SOUTH, WEST | 4 |
| 4 | WEST, SOUTH | NORTH, EAST | 3 |

Opposite pairs are complementary halves of the same square: 1 ↔ 2 and 3 ↔ 4. A filler's triangle faces are its opposite's road arms, which is the same fact read from the other side. `GAP_FILLER_OPPOSITE_OFFSET`, `GAP_FILLER_ROAD_ARMS` and `GAP_FILLER_TRIANGLE_FACES` in `DumpTruckConstants` carry it, the last two derived from `ADJACENT_TO_BLEND_MAPPING` so the arms a filler is placed for and the faces it heals stay one fact.

**`healGapFillerTriangleFaces` settles the road against the fillers a column touches**, running right after `fillGaps` in `smoothRoad` and so on the server alone in multiplayer. It gathers the fillers beside the column, then converts solid road on their triangle faces to the complementary filler with `convertFullRoadToGapFiller`. Gathering first means a square that becomes a filler during the pass is judged on the next one, when the road around it has settled. Open ground on a triangle face is already the terrain the triangle shows, and an open L-pocket there is `fillGaps`' own work.

**Squares under this pour tick's band stay solid.** The smooth pass runs once per tick over every column swept that tick (one MP `smoothRoad` command carrying all columns). The heal receives their union as `bandSet` and skips any triangle-face square whose key is in it, so a filler the truck has driven over and upgraded stays upgraded even when its complementary partner sits outside the column currently being smoothed. A conversion candidate always sits on a filler's triangle face, so one of its four neighbours is already a filler — a square enclosed by road on all four sides is never a candidate, and chains advance at most one square per pass.

**The triangle is cut from the terrain the square was poured over,** read from the `shovelledSprites` stamp the pour leaves behind, since the square's own sprite is road by then. Road laid over pavement, or laid before that stamp existed, keeps its solid floor. Placement follows `placeGapFiller`: a fresh floor carries the road sprite and its stamps, then the triangle attaches, and the whole-object replacement takes any previous edge blend with it.

**Edge blends border the column's two end squares,** facing outward from the road. The outward direction comes from the column's own shape: the vector from its first square to its last is the across direction, so the first square faces its negation and the last faces it. Reading it from the squares is what lets the multiplayer server agree, since it smooths a column it receives as bare coordinates and never learns which way the truck was pointing. On a cardinal column that vector lies on an axis and yields one direction.

**A diagonal column yields two directions per end,** dominant axis first, and an end square on a staircase genuinely is exposed on both faces. Each face that has terrain beside it takes its own edge blend; a face abutting poured road (including a gap filler) is skipped so the other face still receives its blend.

### Shovelling a road square (IMPLEMENTED)

Vanilla's shovel restores the ground under one square and clears that square's own attached sprites, on the server too. It knows nothing about the road around it, so the hole is left with road faces staring into open terrain and, sometimes, a triangle next door describing a corner that no longer exists. `DumpTruckOverlays.healAfterShovel` works on the hole and its four cardinals only.

**The hole stays open ground.** It never gets a new filler or road from this path — digging a filler out must not put the triangle straight back. Open L-pockets among the four neighbours can still receive a triangle; nothing further out is seeded.

**A filler is judged by the arms that earned it.** Its triangle covers the half of the tile away from the two road arms of the pocket (`GAP_FILLER_ROAD_ARMS`). Dig one of those arms out and the triangle describes a corner that is gone, so the square goes back to the ground in its `shovelledSprites` stamp: stamp sprite as the floor, the rest attached to it, floor replaced whole the way the pour places one.

**No pour-style triangle-face conversion.** Digging does not run `healGapFillerTriangleFaces`; that pass belongs to `smoothRoad` and would eat solid road inward with nothing to protect it.

**Blends into the hole** use `blendFaceTowards` on full-road cardinal neighbours, after stale-blend cleanup on those same squares.

**Stamps carry the ground's own attachments.** `DumpTruckCore.getRestoreSpriteNames` records the floor sprite plus what was attached to it, the order `ISNaturalFloor.getFloorSpriteNames` writes and `ISShovelGround` reads back, so ground that came with a grass tuft gets the tuft back. Our own blends and triangles are filtered out: they belong to the road, not to the ground beneath it. A filler converted from full road carries the whole stamp across rather than just its terrain sprite.

**The heal runs beside the restore on the world owner.** It hooks `ISShovelGround:complete`, which the engine runs only when `!GameClient.client` — so a multiplayer client's dig heals on the server next to vanilla's restore, with no command to route and no race against floor packets.

### Where the pieces live

- `DumpTruckBandRaster.lua` (shared) — `offsetBehind()`, `getColumns()`. Pure math on tile coordinates, no game objects, so `tests/band_raster_test.lua` runs it outside the game.
- `DumpTruckGravel.lua` — `getPourCentre()` puts the pour point half a truck length behind the cab; `getBandColumns()` resolves tiles to squares; `tryPourGravelUnderTruck()` sweeps once per tick and remembers the pour point in `DumpTruck.dumpLastCentreX/Y`.
- `DumpTruckOverlays.lua` — `smoothRoad()` per column, with the tick's band set for heal exemptions; `healAfterShovel()` outward from a dug square, with `blendFaceTowards()` and `restoreGapFillerToTerrain()`.
- `ISShovelGroundDumpTruck.lua` (shared) — hooks `complete` after vanilla restore, then `healAfterShovel`.
- `tests/shovel_heal_test.lua` — the heal over a fake world with real floor modData.

## Preset tower sites — placement record (map coordinates, z 0)

World-owner inject (SP and dedicated): when a player walks within 60 squares of a site in `DumpTruck.PresetTowerSites`, shared `PresetTowers.lua` calls `DumpTruck.placePresetSite` once per world (ModData key `DumpTruckPresetTowers`). MP clients never place. Shared `LoadingHopper2dCells.lua` sets `Hopper2dAnchorSprite` so fill recognizes the flood anchor on the dedicated server. Placement waits until ground squares for the hopper/drive footprint already exist (`getGridSquare`), then marks the flooded key only on success.

| Anchor | Layout |
|--------|--------|
| (11605, 10009) | Road site: hopper + mow + gravel drive + junction + sides |
| (2114, 6655) | Road site: hopper + mow + gravel drive + junction + sides |

### Road site sequence (in order)

1. **Hopper.** Flood from the anchor. Places 243 `hopper_2d_*` tiles (and clears prior hopper/proof sprites in a 20-square radius).
2. **Mow drive.** On the gravel footprint, remove objects (and attached overlays) whose sprites have `IsoFlagType.canBeRemoved` or `canBeCut` — same flags as vanilla `ISRemoveGrass` / `ISRemoveBush` — plus grassy `blends_natural_*` floor so gravel can replace it.
3. **Gravel drive.** 48 squares of `blends_street_01_48` via `addFloor` at x 11603–11606 and y 10001–10012 (4 × 12, z 0); each square gets `disableErosion` (and `disableErosionAt` on dedicated).
4. **Junction removal.** 4 attached overlays on the road edge at y 10000, then `transmitUpdatedSpriteToClients` on dedicated:
   - `blends_natural_01_59` at (11603, 10000) and (11605, 10000)
   - `blends_natural_01_63` at (11604, 10000) and (11606, 10000)
5. **Side edge blends.** 24 squares down the full gravel drive via `transmitAddObjectToSquare`:
   - `blends_natural_01_57` at x 11603, y 10001–10012
   - `blends_natural_01_58` at x 11606, y 10001–10012

Relative to anchor `(ax, ay)`: gravel x `ax-2`..`ax+1`, y `ay-8`..`ay+3`; junction at y `ay-9` with the same x span.

### How each step is applied

- Optional `clear` entries remove named sprites at `anchor + (dx, dy)` before flood.
- Hopper flood uses `DumpTruck.floodAt` in `DumpTruckPresetSite.lua` (floor kind via `addFloor`; objects via `transmitAddObjectToSquare`; edge cells ensure a square below).
- Sites with `drive = false` stop after flood.
- Mow uses `transmitRemoveItemFromSquare` for objects; attached overlay edits sync with `transmitUpdatedSpriteToClients` on dedicated.
- Place steps skip a square that already carries the target sprite (idempotent retries).
- Implementation: `shared/DumpTruck/DumpTruckPresetSite.lua`, `shared/DumpTruck/PresetTowers.lua`, `shared/DumpTruck/LoadingHopper2dCells.lua`.

### Verified

- Manual new-world placement (dev hook) matched the Muldraugh road layout; the user confirmed the 4 × 12 drive and full-length side blends on screen.
- Attached overlays do not show in `world_query`; junction removal is checked by remove counts.
